#!/usr/bin/env bash

# 合并一键脚本：
# - Shadowsocks-Rust 管理：安装 / 更新 / 卸载 / 服务控制 / 生成客户端链接
# - Xray REALITY 一键：安装 + 开启 BBR + 生成 VLESS REALITY + Clash Meta 节点配置

VERSION="1.23.5"

# ---------------- Global paths for ss-rust ----------------
SSRUST_INSTALL_DIR="/opt/ss-rust"
SSRUST_CONFIG_FILE="$SSRUST_INSTALL_DIR/config.json"

# ---------------- Global paths for Xray REALITY ----------------
XRAY_CONFIG_FILE="/usr/local/etc/xray/config.json"
XRAY_INFO_FILE="/usr/local/etc/xray/reality-info.txt"
XRAY_VLESS_LINK_FILE="/usr/local/etc/xray/vless-link.txt"
XRAY_CLASHMETA_FILE="/usr/local/etc/xray/client-clashmeta.yaml"

RED="\e[31m"
GREEN="\e[32m"
YELLOW="\e[33m"
BLUE="\e[34m"
RESET="\e[0m"

get_service_manager() {
    if command -v systemctl >/dev/null 2>&1; then
        echo "systemd"
    elif command -v rc-service >/dev/null 2>&1; then
        echo "openrc"
    else
        echo "unknown"
    fi
}

SERVICE_MANAGER=$(get_service_manager)

check_root() {
    if [ "$(id -u)" -ne 0 ]; then
        echo -e "${RED}请用 root 身份运行（sudo -i 或 sudo bash）。${RESET}"
        exit 1
    fi
}

is_alpine() {
    [ -f /etc/alpine-release ]
}

is_port_in_use() {
    netstat -tuln 2>/dev/null | grep -q ":$1[[:space:]]"
}

# -------------------- Package manager helpers (for ss-rust) --------------------

detect_pkg_manager() {
    if command -v apk >/dev/null 2>&1; then
        PKG_MANAGER="apk"
        pkg_check() { apk info -e "$1" >/dev/null 2>&1; }
        pkg_install() { apk add --no-cache "$@" >/dev/null 2>&1; }
    elif command -v apt >/dev/null 2>&1; then
        PKG_MANAGER="apt"
        pkg_check() { dpkg -l "$1" 2>/dev/null | grep -q "^ii"; }
        pkg_install() {
            apt update >/dev/null 2>&1
            apt install -y "$@" >/dev/null 2>&1
        }
    elif command -v dnf >/dev/null 2>&1; then
        PKG_MANAGER="dnf"
        pkg_check() { rpm -q "$1" >/dev/null 2>&1; }
        pkg_install() { dnf install -y "$@" >/dev/null 2>&1; }
    elif command -v yum >/dev/null 2>&1; then
        PKG_MANAGER="yum"
        pkg_check() { rpm -q "$1" >/dev/null 2>&1; }
        pkg_install() { yum install -y "$@" >/dev/null 2>&1; }
    else
        echo -e "${RED}Error: No supported package manager found (apk/apt/dnf/yum)${RESET}"
        exit 1
    fi
}

ensure_ssrust_deps() {
    detect_pkg_manager

    if [ "$PKG_MANAGER" = "apk" ] || [ "$PKG_MANAGER" = "yum" ] || [ "$PKG_MANAGER" = "dnf" ]; then
        required_packages=(wget tar openssl curl net-tools xz)
    else
        required_packages=(wget tar openssl curl net-tools xz-utils)
    fi

    missing_packages=()
    for package in "${required_packages[@]}"; do
        if ! pkg_check "$package"; then
            missing_packages+=("$package")
        fi
    done

    if [ ${#missing_packages[@]} -ne 0 ]; then
        echo -e "${BLUE}[*] 安装 ss-rust 所需依赖: ${missing_packages[*]}${RESET}"
        if ! pkg_install "${missing_packages[@]}"; then
            echo -e "${RED}Error: Failed to install required packages${RESET}"
            exit 1
        fi
    fi
}

# -------------------- Shadowsocks-Rust section --------------------

ssrust_uninstall() {
    if [ -d "$SSRUST_INSTALL_DIR" ] || [ -f "/etc/systemd/system/ss-rust.service" ] || [ -f "/etc/init.d/ss-rust" ]; then
        echo -e "${YELLOW}[*] Removing existing Shadowsocks Rust installation...${RESET}"
        if [ "$SERVICE_MANAGER" = "systemd" ]; then
            systemctl stop ss-rust 2>/dev/null || true
            systemctl disable ss-rust 2>/dev/null || true
            rm -f /etc/systemd/system/ss-rust.service
            systemctl daemon-reload
        elif [ "$SERVICE_MANAGER" = "openrc" ]; then
            rc-service ss-rust stop 2>/dev/null || true
            rc-update del ss-rust default 2>/dev/null || true
            rm -f /etc/init.d/ss-rust
        fi
        rm -rf "$SSRUST_INSTALL_DIR"
    fi
}

ssrust_update() {
    if [ ! -d "$SSRUST_INSTALL_DIR" ]; then
        echo -e "${RED}Error: Shadowsocks Rust is not installed${RESET}"
        exit 1
    fi

    ensure_ssrust_deps

    echo -e "${BLUE}[*] Updating Shadowsocks Rust to version $VERSION...${RESET}"
    cd "$SSRUST_INSTALL_DIR" || exit 1

    arch=$(uname -m)
    if is_alpine; then
        case $arch in
            x86_64) package="shadowsocks-v$VERSION.x86_64-unknown-linux-musl.tar.xz" ;;
            aarch64) package="shadowsocks-v$VERSION.aarch64-unknown-linux-musl.tar.xz" ;;
            *) echo -e "${RED}Unsupported system architecture: $arch${RESET}"; exit 1 ;;
        esac
    else
        case $arch in
            x86_64) package="shadowsocks-v$VERSION.x86_64-unknown-linux-gnu.tar.xz" ;;
            aarch64) package="shadowsocks-v$VERSION.aarch64-unknown-linux-gnu.tar.xz" ;;
            *) echo -e "${RED}Unsupported system architecture: $arch${RESET}"; exit 1 ;;
        esac
    fi

    rm -f ssserver
    wget -q "https://github.com/shadowsocks/shadowsocks-rust/releases/download/v$VERSION/$package"
    tar -xf "$package"
    rm -f "$package" sslocal ssmanager ssservice ssurl

    if [ "$SERVICE_MANAGER" = "systemd" ]; then
        systemctl restart ss-rust
    else
        rc-service ss-rust restart
    fi

    echo -e "${GREEN}[✓] ss-rust updated and service restarted.${RESET}"
}

ssrust_read_config() {
    if [ ! -f "$SSRUST_CONFIG_FILE" ]; then
        echo -e "${RED}Error: $SSRUST_CONFIG_FILE not found, is ss-rust installed?${RESET}"
        exit 1
    fi

    SS_PORT=$(grep '"server_port"' "$SSRUST_CONFIG_FILE" | grep -oE '[0-9]+')
    SS_PASSWORD=$(grep '"password"' "$SSRUST_CONFIG_FILE" | sed 's/.*"password"[[:space:]]*:[[:space:]]*"\(.*\)".*//')
    SS_METHOD=$(grep '"method"' "$SSRUST_CONFIG_FILE" | sed 's/.*"method"[[:space:]]*:[[:space:]]*"\(.*\)".*//')
}

ssrust_print_links() {
    local server_ip="$1"
    local port="$2"
    local method="$3"
    local password="$4"

    local userinfo
    userinfo=$(printf '%s:%s' "$method" "$password" | base64 | tr -d '\n')

    echo
    echo "========= Shadowsocks-Rust Client Links ========="
    echo "标准 ss:// 链接："
    echo "ss://${userinfo}@${server_ip}:${port}"
    echo
    echo "Surge 格式："
    echo "$(hostname) = ss, ${server_ip}, ${port}, encrypt-method=${method}, password=${password}, udp-relay=true"
    echo "================================================"
}

ssrust_link() {
    ssrust_read_config
    server_ip=$(curl -s http://ipv4.icanhazip.com)
    [ -z "$server_ip" ] && server_ip="YOUR_SERVER_IP"
    ssrust_print_links "$server_ip" "$SS_PORT" "$SS_METHOD" "$SS_PASSWORD"
}

ssrust_service_status() {
    if [ "$SERVICE_MANAGER" = "systemd" ]; then
        systemctl status ss-rust
    else
        rc-service ss-rust status
    fi
}

ssrust_service_start() {
    if [ "$SERVICE_MANAGER" = "systemd" ]; then
        systemctl start ss-rust
    else
        rc-service ss-rust start
    fi
}

ssrust_service_stop() {
    if [ "$SERVICE_MANAGER" = "systemd" ]; then
        systemctl stop ss-rust
    else
        rc-service ss-rust stop
    fi
}

ssrust_service_restart() {
    if [ "$SERVICE_MANAGER" = "systemd" ]; then
        systemctl restart ss-rust
    else
        rc-service ss-rust restart
    fi
}

ssrust_install() {
    ensure_ssrust_deps

    ssrust_uninstall

    mkdir -p "$SSRUST_INSTALL_DIR"
    cd "$SSRUST_INSTALL_DIR" || exit 1

    arch=$(uname -m)
    if is_alpine; then
        case $arch in
            x86_64) package="shadowsocks-v$VERSION.x86_64-unknown-linux-musl.tar.xz" ;;
            aarch64) package="shadowsocks-v$VERSION.aarch64-unknown-linux-musl.tar.xz" ;;
            *) echo -e "${RED}Unsupported system architecture: $arch${RESET}"; exit 1 ;;
        esac
    else
        case $arch in
            x86_64) package="shadowsocks-v$VERSION.x86_64-unknown-linux-gnu.tar.xz" ;;
            aarch64) package="shadowsocks-v$VERSION.aarch64-unknown-linux-gnu.tar.xz" ;;
            *) echo -e "${RED}Unsupported system architecture: $arch${RESET}"; exit 1 ;;
        esac
    fi

    echo -e "${BLUE}[*] Downloading Shadowsocks Rust $VERSION...${RESET}"
    wget -q "https://github.com/shadowsocks/shadowsocks-rust/releases/download/v$VERSION/$package"
    tar -xf "$package"
    rm -f "$package" sslocal ssmanager ssservice ssurl

    local port="" password="" METHOD=""
    while [ "$#" -gt 0 ]; do
        case "$1" in
            -p)
                shift
                if [[ "$1" =~ ^[0-9]+$ ]] && [ "$1" -ge 1 ] && [ "$1" -le 65535 ]; then
                    if ! is_port_in_use "$1"; then
                        port="$1"
                    else
                        echo -e "${RED}Error: Port $1 is already in use${RESET}"
                        exit 1
                    fi
                else
                    echo -e "${RED}Error: Invalid port number${RESET}"
                    exit 1
                fi
                ;;
            -passwd)
                shift
                password="$1"
                ;;
            -method)
                shift
                METHOD="$1"
                ;;
            *)
                echo "Usage: $0 ss-install [-p port] [-passwd password] [-method cipher]"
                exit 1
                ;;
        esac
        shift
    done

    if [ -z "$port" ]; then
        while true; do
            read -rp "请输入 ss-rust 端口号 [1-65535，直接回车随机生成]: " input_port
            if [ -z "$input_port" ]; then
                while true; do
                    port=$(shuf -i 1000-65535 -n 1)
                    if ! is_port_in_use "$port"; then
                        echo "已随机选择未占用端口：$port"
                        break
                    fi
                done
                break
            fi

            if [[ "$input_port" =~ ^[0-9]+$ ]] && [ "$input_port" -ge 1 ] && [ "$input_port" -le 65535 ]; then
                if ! is_port_in_use "$input_port"; then
                    port="$input_port"
                    break
                else
                    echo "端口 $input_port 已被占用，请重新输入。"
                fi
            else
                echo "端口无效，请输入 1-65535 之间的数字。"
            fi
        done
    fi

    if [ -z "$password" ]; then
        echo "未指定密码，将自动生成随机密码。"
        password=$(openssl rand -base64 16)
    fi

    if [ -z "$METHOD" ]; then
        read -rp "请输入加密方式 [默认 2022-blake3-aes-128-gcm]: " input_method
        if [ -z "$input_method" ]; then
            METHOD="2022-blake3-aes-128-gcm"
        else
            METHOD="$input_method"
        fi
    fi

    cat >"$SSRUST_CONFIG_FILE" <<EOF
{
    "server": "::",
    "server_port": $port,
    "password": "$password",
    "method": "$METHOD",
    "mode": "tcp_and_udp"
}
EOF

    if [ "$SERVICE_MANAGER" = "systemd" ]; then
        cat >/etc/systemd/system/ss-rust.service <<EOF
[Unit]
Description=Shadowsocks Rust Server
After=network.target

[Service]
Type=simple
User=root
ExecStart=$SSRUST_INSTALL_DIR/ssserver -c $SSRUST_CONFIG_FILE
Restart=on-failure

[Install]
WantedBy=multi-user.target
EOF
        systemctl daemon-reload
        systemctl enable ss-rust
        systemctl restart ss-rust
    else
        cat >/etc/init.d/ss-rust <<EOF
#!/sbin/openrc-run

name="Shadowsocks Rust Server"
description="Shadowsocks Rust Server"
command="$SSRUST_INSTALL_DIR/ssserver"
command_args="-c $SSRUST_CONFIG_FILE"
command_background="yes"
pidfile="/run/ss-rust.pid"
output_log="/var/log/ss-rust.log"
error_log="/var/log/ss-rust-error.log"

depend() {
    need net
    after network
}
EOF
        chmod +x /etc/init.d/ss-rust
        rc-update add ss-rust default
        rc-service ss-rust restart
    fi

    server_ip=$(curl -s http://ipv4.icanhazip.com)
    [ -z "$server_ip" ] && server_ip="YOUR_SERVER_IP"

    echo
    echo "================ Shadowsocks-Rust 安装完成 ================"
    echo "监听端口: $port"
    echo "密码    : $password"
    echo "加密方式: $METHOD"
    echo "配置文件: $SSRUST_CONFIG_FILE"
    echo "服务管理: 使用 systemctl/rc-service 或本脚本 ss-status/ss-start/ss-stop/ss-restart"
    echo "=========================================================="

    ssrust_print_links "$server_ip" "$port" "$METHOD" "$password"
}

# -------------------- Xray REALITY section --------------------

xray_system_check() {
    echo -e "${BLUE}[*] 检查系统环境...${RESET}"

    if ! grep -qi "debian" /etc/os-release; then
        echo -e "${YELLOW}[!] 当前系统不是 Debian，可能存在兼容问题。${RESET}"
        read -rp "仍然继续？(y/N): " cont
        cont=${cont:-N}
        [[ "$cont" =~ ^[yY]$ ]] || exit 1
    fi

    IPV4=$(hostname -I 2>/dev/null | awk '{print $1}')
    if [ -z "$IPV4" ]; then
        echo -e "${RED}[x] 未检测到 IPv4 地址，请先检查网络。${RESET}"
        exit 1
    else
        echo -e "${GREEN}[✓] 本机 IPv4 地址: ${IPV4}${RESET}"
    fi

    echo -e "${BLUE}[*] 安装必要依赖: curl wget unzip openssl...${RESET}"
    if command -v apt >/dev/null 2>&1; then
        apt update -y >/dev/null 2>&1
        apt install -y curl wget unzip openssl >/dev/null 2>&1
    else
        echo -e "${YELLOW}[!] 未检测到 apt，跳过依赖自动安装，请确保已安装 curl/wget/unzip/openssl。${RESET}"
    fi

    systemctl daemon-reload 2>/dev/null || true
}

xray_install_bin() {
    if command -v xray >/dev/null 2>&1; then
        echo -e "${GREEN}[✓] 已检测到 xray，跳过安装。${RESET}"
        return 0
    fi

    echo -e "${BLUE}[*] 安装 Xray ...${RESET}"
    bash <(curl -L https://github.com/XTLS/Xray-install/raw/main/install-release.sh) install
    if [ $? -ne 0 ]; then
        echo -e "${RED}[x] Xray 安装失败，请检查网络后重试。${RESET}"
        exit 1
    fi
    systemctl enable xray --now
    echo -e "${GREEN}[✓] Xray 安装完成。${RESET}"
}

xray_enable_bbr() {
    echo -e "${BLUE}[*] 开启 BBR 拥塞控制...${RESET}"

    grep -q "net.core.default_qdisc=fq" /etc/sysctl.conf || echo "net.core.default_qdisc=fq" >> /etc/sysctl.conf
    grep -q "net.ipv4.tcp_congestion_control=bbr" /etc/sysctl.conf || echo "net.ipv4.tcp_congestion_control=bbr" >> /etc/sysctl.conf

    sysctl -p >/dev/null 2>&1
    algo=$(sysctl net.ipv4.tcp_congestion_control | awk '{print $3}')
    echo -e "${GREEN}[✓] 当前拥塞控制算法: ${algo}${RESET}"
}

xray_gen_short_id() {
    if command -v openssl >/dev/null 2>&1; then
        openssl rand -hex 8
    else
        tr -dc 'a-f0-9' </dev/urandom | head -c 16
    fi
}

xray_gen_reality_keys() {
    local out priv pub

    echo -e "${BLUE}[*] 生成 REALITY 密钥对...${RESET}"

    out=$(xray x25519 2>/dev/null)

    priv=$(printf "%s\n" "$out" | sed -n 's/^PrivateKey:[[:space:]]*//p;s/^[Pp]rivate[[:space:]]\+key[[:space:]]*:[[:space:]]*//p' | head -n1)
    pub=$(printf "%s\n" "$out" | sed -n 's/^Password:[[:space:]]*//p;s/^[Pp]ublic[[:space:]]\+key[[:space:]]*:[[:space:]]*//p' | head -n1)

    if [ -z "$priv" ]; then
        echo -e "${RED}[x] 无法从 xray x25519 输出中解析 PrivateKey。${RESET}"
        echo -e "${YELLOW}请手动执行: xray x25519 查看输出格式。${RESET}"
        return 1
    fi

    XRAY_PRIV_KEY="$priv"
    XRAY_PUB_KEY="$pub"

    echo -e "  PrivateKey: ${GREEN}${XRAY_PRIV_KEY}${RESET}"
    if [ -n "$XRAY_PUB_KEY" ]; then
        echo -e "  PublicKey(pbk): ${GREEN}${XRAY_PUB_KEY}${RESET}"
    else
        echo -e "${YELLOW}[!] 未能解析到 PublicKey/Password，生成的 vless 链接中将不包含 pbk（大部分客户端会连接失败）。${RESET}"
    fi

    return 0
}

xray_generate_config() {
    echo -e "${BLUE}[*] 配置 VLESS REALITY...${RESET}"

    read -rp "监听端口（默认 51443）: " PORT
    PORT=${PORT:-51443}

    read -rp "伪装域名 SNI（默认 www.apple.com）: " SNI
    SNI=${SNI:-www.apple.com}

    echo -e "${BLUE}[*] 生成 UUID...${RESET}"
    if xray uuid >/dev/null 2>&1; then
        UUID=$(xray uuid)
    else
        UUID=$(cat /proc/sys/kernel/random/uuid)
    fi
    echo -e "  UUID: ${GREEN}${UUID}${RESET}"

    if ! xray_gen_reality_keys; then
        echo -e "${RED}[x] 生成 REALITY 密钥失败，终止。${RESET}"
        exit 1
    fi
    PRIVATE_KEY="$XRAY_PRIV_KEY"
    PUBLIC_KEY="$XRAY_PUB_KEY"

    SHORT_ID=$(xray_gen_short_id)
    echo -e "  ShortID: ${GREEN}${SHORT_ID}${RESET}"

    mkdir -p /usr/local/etc/xray

    cat > "$XRAY_CONFIG_FILE" <<EOF
{
  "inbounds": [
    {
      "tag": "vless-reality-1",
      "listen": "0.0.0.0",
      "port": ${PORT},
      "protocol": "vless",
      "settings": {
        "clients": [
          {
            "id": "${UUID}",
            "flow": "xtls-rprx-vision"
          }
        ],
        "decryption": "none"
      },
      "streamSettings": {
        "network": "tcp",
        "security": "reality",
        "realitySettings": {
          "show": false,
          "dest": "${SNI}:443",
          "xver": 0,
          "serverNames": [
            "${SNI}"
          ],
          "privateKey": "${PRIVATE_KEY}",
          "shortIds": [
            "${SHORT_ID}"
          ]
        }
      }
    }
  ],
  "outbounds": [
    {
      "protocol": "freedom"
    }
  ]
}
EOF

    echo -e "${GREEN}[✓] 已写入配置到: ${XRAY_CONFIG_FILE}${RESET}"

    echo -e "${BLUE}[*] 测试配置文件...${RESET}"
    if ! xray run -test -c "$XRAY_CONFIG_FILE"; then
        echo -e "${RED}[x] 配置测试失败，请检查 ${XRAY_CONFIG_FILE}。${RESET}"
        exit 1
    fi

    systemctl restart xray
    sleep 1
    systemctl status xray --no-pager | sed -n '1,8p'

    SERVER_IP=$(
        curl -4s https://api64.ipify.org 2>/dev/null ||
        curl -4s https://ipv4.icanhazip.com 2>/dev/null ||
        curl -4s https://ifconfig.me 2>/dev/null ||
        hostname -I | awk '{print $1}'
    )

    local link="vless://${UUID}@${SERVER_IP}:${PORT}?security=reality&encryption=none&flow=xtls-rprx-vision&sni=${SNI}&fp=chrome"
    if [ -n "$PUBLIC_KEY" ]; then
        link="${link}&pbk=${PUBLIC_KEY}"
    fi
    link="${link}&sid=${SHORT_ID}&type=tcp#Xray-REALITY-${PORT}"

    mkdir -p "$(dirname "$XRAY_INFO_FILE")"

    echo "${link}" > "$XRAY_VLESS_LINK_FILE"

    cat > "$XRAY_CLASHMETA_FILE" <<EOF
proxies:
  - name: "reality_${SERVER_IP}_${PORT}"
    type: vless
    server: ${SERVER_IP}
    port: ${PORT}
    uuid: "${UUID}"
    flow: xtls-rprx-vision
    udp: true
    network: tcp
    reality-opts:
      public-key: "${PUBLIC_KEY}"
      short-id: "${SHORT_ID}"
    servername: "${SNI}"
    client-fingerprint: "chrome"
    tls: true
EOF

    {
        echo "=== Xray REALITY 节点信息 ==="
        echo "时间: $(date)"
        echo "服务器 IP: ${SERVER_IP}"
        echo
        echo "端口: ${PORT}"
        echo "UUID : ${UUID}"
        echo "SNI  : ${SNI}"
        echo "PrivateKey: ${PRIVATE_KEY}"
        echo "PublicKey : ${PUBLIC_KEY}"
        echo "ShortID   : ${SHORT_ID}"
        echo
        echo "VLESS 链接 (v2rayN / v2rayNG)："
        echo "${link}"
        echo
        echo "vless 链接已保存到: ${XRAY_VLESS_LINK_FILE}"
        echo "Clash Meta 节点配置: ${XRAY_CLASHMETA_FILE}"
    } > "$XRAY_INFO_FILE"

    echo
    echo -e "${GREEN}[✓] 已生成并保存所有 Xray REALITY 配置文件：${RESET}"
    echo "  - 节点信息:        ${XRAY_INFO_FILE}"
    echo "  - vless 链接:      ${XRAY_VLESS_LINK_FILE}"
    echo "  - Clash Meta 配置: ${XRAY_CLASHMETA_FILE}"
    echo
    echo -e "${YELLOW}下面是你的 VLESS REALITY 链接（可直接用于客户端导入 / 二维码）：${RESET}"
    echo
    echo "${link}"
    echo
}

xray_uninstall() {
    echo -e "${RED}[!] 即将卸载 Xray 并清理相关文件。${RESET}"
    read -rp "确认继续？(y/N): " ans
    ans=${ans:-N}
    [[ "$ans" =~ ^[yY]$ ]] || { echo "已取消。"; exit 0; }

    systemctl stop xray 2>/dev/null
    systemctl disable xray 2>/dev/null

    bash <(curl -L https://github.com/XTLS/Xray-install/raw/main/install-release.sh) remove

    rm -f /usr/local/bin/xray
    rm -rf /usr/local/etc/xray
    rm -rf /usr/local/share/xray
    rm -f /etc/systemd/system/xray.service
    rm -f /etc/systemd/system/xray@.service
    rm -rf /etc/systemd/system/xray.service.d
    rm -rf /etc/systemd/system/xray@.service.d

    systemctl daemon-reload
    systemctl reset-failed

    echo -e "${GREEN}[✓] Xray 及相关配置已删除。${RESET}"
}

xray_install_flow() {
    xray_system_check
    xray_install_bin
    xray_enable_bbr
    xray_generate_config

    echo -e "${GREEN}全部完成，可以用上面的链接在客户端导入/生成二维码。${RESET}"
}

show_help() {
    cat <<EOF
用法：
  $(basename "$0") ss-install [ -p 端口 ] [ -passwd 密码 ] [ -method 加密方式 ]
      安装 / 重装 Shadowsocks-Rust

  $(basename "$0") ss-update
      更新 Shadowsocks-Rust 到版本 $VERSION

  $(basename "$0") ss-uninstall
      卸载 Shadowsocks-Rust

  $(basename "$0") ss-status | ss-start | ss-stop | ss-restart | ss-link
      管理或查看 Shadowsocks-Rust 状态 / 客户端链接

  $(basename "$0") xray-install
      一键安装 Xray REALITY 节点（含 BBR）

  $(basename "$0") xray-uninstall
      卸载 Xray 并清理配置

  $(basename "$0")
      进入交互菜单
EOF
}

interactive_menu() {
    while true; do
        echo
        echo "========= 合并管理脚本 ========="
        echo "1) 安装 / 重装 Shadowsocks-Rust"
        echo "2) 更新 Shadowsocks-Rust"
        echo "3) 卸载 Shadowsocks-Rust"
        echo "4) 查看 Shadowsocks-Rust 状态"
        echo "5) 启动 / 停止 / 重启 Shadowsocks-Rust"
        echo "6) 显示 Shadowsocks-Rust 客户端链接"
        echo "7) 安装 / 重置 Xray REALITY 节点"
        echo "8) 卸载 Xray REALITY"
        echo "0) 退出"
        read -rp "请选择 [0-8]: " choice
        case "$choice" in
            1) ssrust_install ;;
            2) ssrust_update ;;
            3) ssrust_uninstall ;;
            4) ssrust_service_status ;;
            5)
                echo "  a) 启动 ss-rust"
                echo "  b) 停止 ss-rust"
                echo "  c) 重启 ss-rust"
                read -rp "  请选择 [a/b/c]: " sopt
                case "$sopt" in
                    a|A) ssrust_service_start ;;
                    b|B) ssrust_service_stop ;;
                    c|C) ssrust_service_restart ;;
                esac
                ;;
            6) ssrust_link ;;
            7) xray_install_flow ;;
            8) xray_uninstall ;;
            0) break ;;
            *) echo "无效选项。" ;;
        esac
    done
}

main() {
    check_root

    case "$1" in
        ss-install)
            shift
            ssrust_install "$@"
            ;;
        ss-update)
            ssrust_update
            ;;
        ss-uninstall)
            ssrust_uninstall
            echo -e "${GREEN}Shadowsocks-Rust has been uninstalled.${RESET}"
            ;;
        ss-status)
            ssrust_service_status
            ;;
        ss-start)
            ssrust_service_start
            ;;
        ss-stop)
            ssrust_service_stop
            ;;
        ss-restart)
            ssrust_service_restart
            ;;
        ss-link)
            ssrust_link
            ;;
        xray-install)
            xray_install_flow
            ;;
        xray-uninstall)
            xray_uninstall
            ;;
        "" )
            interactive_menu
            ;;
        * )
            show_help
            ;;
    esac
}

main "$@"
