# ss-rust + Xray REALITY 合并一键脚本

本仓库包含一个 Bash 脚本，用于在一台服务器上同时管理：

- **Shadowsocks-Rust**（ss-rust）
  - 一键安装 / 更新 / 卸载
  - 管理 systemd / OpenRC 服务（start / stop / restart / status）
  - 自动生成 `ss://` 链接和 Surge 节点配置
- **Xray REALITY**
  - 一键安装 Xray
  - 开启 BBR 拥塞控制
  - 生成单个 VLESS REALITY 节点
  - 输出 vless 链接和 Clash Meta 节点配置

> 说明：脚本偏向 Debian 12 环境开发，其他系统（如 Ubuntu / CentOS / Alpine）理论上也可用，但 Xray 部分只对 Debian 做了依赖自动安装判断。

---

## 一、文件说明

- `ss_xray_merged.sh`：主脚本（可执行）
- `README.md`：使用说明

上传到服务器后建议放到家目录，例如 `/root/ss_xray_merged.sh`。

---

## 二、准备条件

- 一台 Linux VPS，推荐 **Debian 12 x86_64**
- 必须使用 **root** 运行（或者 `sudo -i` 切到 root 再执行）
- 服务器外网网络正常（需要访问 GitHub 和公共 IP 查询接口）
- 对于 Xray REALITY：
  - 需要 `systemd`（脚本使用 `systemctl` 管理 Xray 服务）

---

## 三、给脚本加执行权限

```bash
chmod +x ss_xray_merged.sh
```

---

## 四、交互菜单模式（推荐）

不带参数运行脚本，会进入一个中文菜单：

```bash
./ss_xray_merged.sh
```

菜单功能大致如下：

1. 安装 / 重装 Shadowsocks-Rust  
2. 更新 Shadowsocks-Rust  
3. 卸载 Shadowsocks-Rust  
4. 查看 Shadowsocks-Rust 状态  
5. 启动 / 停止 / 重启 Shadowsocks-Rust  
6. 显示 Shadowsocks-Rust 客户端链接（`ss://` + Surge 格式）  
7. 安装 / 重置 Xray REALITY 节点（含 BBR）  
8. 卸载 Xray REALITY  

根据提示输入数字即可。

---

## 五、Shadowsocks-Rust 用法

### 1. 交互式安装

```bash
./ss_xray_merged.sh ss-install
```

脚本会：

1. 自动安装依赖（`wget tar openssl curl net-tools xz/xz-utils`）  
2. 下载并解压 shadowsocks-rust 到 `/opt/ss-rust`  
3. 询问：
   - 监听端口（可回车随机）
   - 密码（未指定则随机生成）
   - 加密方式（回车默认 `2022-blake3-aes-128-gcm`）  
4. 写入配置文件：`/opt/ss-rust/config.json`  
5. 创建并启动服务：
   - systemd：`/etc/systemd/system/ss-rust.service`
   - OpenRC：`/etc/init.d/ss-rust`

安装完成后会显示：

- 端口 / 密码 / 加密方式
- 一条标准 `ss://` 链接
- 一行 Surge 节点配置

### 2. 非交互安装（适合写脚本批量部署）

```bash
./ss_xray_merged.sh ss-install -p 40000 -passwd "MyPass123" -method "2022-blake3-aes-128-gcm"
```

参数说明：

- `-p`：端口  
- `-passwd`：密码  
- `-method`：加密方式（如 `aes-128-gcm`、`chacha20-ietf-poly1305`、`2022-blake3-aes-128-gcm` 等）

### 3. 更新 / 卸载 / 管理服务

```bash
# 更新到脚本内指定版本（当前 VERSION=1.23.5）
./ss_xray_merged.sh ss-update

# 卸载 ss-rust（删除服务和 /opt/ss-rust）
./ss_xray_merged.sh ss-uninstall

# 查看状态
./ss_xray_merged.sh ss-status

# 启动 / 停止 / 重启
./ss_xray_merged.sh ss-start
./ss_xray_merged.sh ss-stop
./ss_xray_merged.sh ss-restart
```

### 4. 重新显示客户端链接

```bash
./ss_xray_merged.sh ss-link
```

脚本会读取 `/opt/ss-rust/config.json`，重新生成当前节点的：

- `ss://` 链接  
- Surge 节点配置行  

---

## 六、Xray REALITY 用法（单节点版）

> 默认主要针对 **Debian 12 + systemd**。

### 1. 一键安装 + 配置 VLESS REALITY

```bash
./ss_xray_merged.sh xray-install
```

流程：

1. 检查系统 & IPv4  
2. 安装依赖（Debian 使用 `apt` 安装 `curl wget unzip openssl`）  
3. 使用官方脚本安装 Xray 并启动 `xray` 服务  
4. 开启 BBR：
   - 写入 `/etc/sysctl.conf`：
     - `net.core.default_qdisc=fq`
     - `net.ipv4.tcp_congestion_control=bbr`
   - `sysctl -p` 生效  
5. 交互输入：
   - 监听端口（默认 `51443`）  
   - 伪装域名 SNI（默认 `www.apple.com`）  
6. 自动生成：
   - UUID  
   - REALITY 私钥 / 公钥（pbk）  
   - ShortID（16 位 hex）  
7. 写入配置：`/usr/local/etc/xray/config.json`  
8. 测试配置并重启 xray  
9. 生成以下文件：
   - 节点信息：`/usr/local/etc/xray/reality-info.txt`  
   - vless 链接：`/usr/local/etc/xray/vless-link.txt`  
   - Clash Meta 节点：`/usr/local/etc/xray/client-clashmeta.yaml`

脚本会在最后打印 VLESS 链接，方便你复制或生成二维码。

### 2. 卸载 Xray REALITY

```bash
./ss_xray_merged.sh xray-uninstall
```

会提示确认，然后：

- 使用官方脚本卸载 Xray
- 删除相关配置和 systemd 服务文件

---

## 七、注意事项

1. **脚本需要 root 权限**  
2. **ss-rust 默认监听 `::`（IPv4 + IPv6）**  
3. 如果服务器上已经有其他服务占用了端口，脚本会提示你重新输入或随机选择端口。  
4. Xray REALITY 部分默认只生成一个入站，适合个人或少量设备使用；如需多用户 / 多入站，可在生成的 `config.json` 基础上自己扩展。  

---

## 八、快速开始（最简流程示例）

```bash
# 1. 上传脚本并加权限
chmod +x ss_xray_merged.sh

# 2. 安装 ss-rust（交互输入端口 / 加密算法）
./ss_xray_merged.sh ss-install

# 3. 查看 ss-rust 客户端链接
./ss_xray_merged.sh ss-link

# 4. 安装 Xray REALITY（交互输入端口 / SNI）
./ss_xray_merged.sh xray-install
```

建议先在测试 VPS 上尝试，确认节点可用后再用在正式环境。