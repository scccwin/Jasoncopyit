# Jasoncopyit · Hysteria 2 个人精简版

一个给**单人自用**的 Hysteria 2 一键安装脚本：单用户、单协议、单端口，没有 Web 门户、没有多用户计费、没有 REST API、没有多协议备用通道。

> 基于 [yys9253462-gif/hysteria2-installer](https://github.com/yys9253462-gif/hysteria2-installer)（MIT，© 2026 Yanshan）精简改写。
> 原项目是面向"机场/商城"的全功能系统（门户、计费、多协议、控制台对接）；本仓库只保留个人自用需要的最小集合。

## 与原项目的区别

**删掉的**

- Python Web 门户（`portal.py` / 资产 / 订阅页）与全部多用户逻辑（到期、流量额度、在线 IP 限制）
- REST API、API Key、Agent/商城模式、Teyir 控制台/发卡商城对接
- 备用协议：VLESS-Reality、VMess-WS-TLS、VLESS Encryption、AnyTLS、TUIC v5
- GOST 入站代理、Cloudflare WARP 分流、AmneziaWG
- 默认端口跳跃（UDP 20000–40000）——改成**单个固定端口**
- apt 源修复矩阵、Alpine/CentOS 支持、系统重装脚本、16 项交互菜单
- 基于 journal 日志的流量/在线 IP 统计

**保留/新增的**

- Hysteria 2 官方二进制（`HyNetworks/hysteria`，原 `apernet/hysteria`），下载后按同版本官方 `hashes.txt` 校验 SHA256
- 证书：自签 / 域名 Let's Encrypt（Hysteria 内置 ACME，HTTP-01）/ 已有证书
- 可选的 Salamander 混淆（默认关）
- 单用户静态密码鉴权（Hysteria 内置 `auth.type: password`）
- systemd 服务，非 root 用户运行（`hysteria` 用户 + `CAP_NET_BIND_SERVICE`）
- ACL 拒绝访问本机/内网/云元数据地址
- 本地生成 `hysteria2://` 链接（自签证书自动带 `insecure=1` + `pinSHA256`）
- 子命令：`install / info / status / logs / update / uninstall`

## 环境要求

- Linux + systemd（推荐 Debian 12 / Ubuntu 22.04+）
- root 权限
- `curl`、`openssl`、`sha256sum`、`systemctl`、`useradd`
- 云安全组/防火墙放行：**UDP 监听端口**（默认 443）；用域名 + ACME 时还要放行 **TCP 80**（或自行转发 `HY2_ACME_HTTP_PORT`）

## 快速开始

```bash
# 下载脚本
curl -fsSLO https://raw.githubusercontent.com/scccwin/Jasoncopyit/main/install.sh
# 或
git clone https://github.com/scccwin/Jasoncopyit.git && cd Jasoncopyit

# 交互式安装（推荐先这样）
sudo bash install.sh install
```

交互会问：域名（留空 = 自签证书用 IP）、ACME 邮箱（有域名时）、端口（默认 443）、密码（留空随机）、是否开启 Salamander 混淆。

### 免交互安装

```bash
# 自签证书，全默认（端口 443、随机密码、无混淆）
sudo env HY2_NONINTERACTIVE=1 bash install.sh install

# 域名 + Let's Encrypt（HTTP-01）
sudo env HY2_NONINTERACTIVE=1 HY2_DOMAIN=hy2.example.com HY2_EMAIL=me@example.com \
  bash install.sh install

# 指定端口 / 密码 / 开启混淆
sudo env HY2_NONINTERACTIVE=1 HY2_PORT=8443 HY2_PASSWORD='my-pass' HY2_OBFS=1 \
  bash install.sh install
```

### 环境变量

| 变量 | 说明 |
| --- | --- |
| `HY2_DOMAIN` | 域名（SNI）。有值 → 默认走 ACME；留空 → 自签证书 |
| `HY2_EMAIL` | ACME 邮箱（有域名时必填） |
| `HY2_PORT` | UDP 监听端口，默认 `443`（单端口，无端口跳跃） |
| `HY2_PASSWORD` | 登录密码，留空自动生成 32 位 hex |
| `HY2_OBFS` | `1` 开启 Salamander 混淆，默认关 |
| `HY2_OBFS_PASSWORD` | 混淆密码，留空自动生成 |
| `HY2_CERT_MODE` | `auto`（默认）/ `acme` / `selfsigned` / `custom` |
| `HY2_CERT_FILE` / `HY2_KEY_FILE` | 自定义证书路径（`custom` 模式） |
| `HY2_CUSTOM_INSECURE` | 自定义证书按自签处理（默认 `1`） |
| `HY2_SNI` | 证书 / SNI 名。默认 = 域名；自签时默认 = 公网 IP |
| `HY2_ACME_HTTP_PORT` | ACME HTTP-01 端口，默认 80；改了需要自行把 80 转发到该端口 |
| `HY2_MASQUERADE_URL` | 伪装站点，默认 `https://www.bing.com/` |
| `HY2_HOST` | 生成链接用的地址，默认自动探测公网 IPv4 |
| `HY2_NAME` | 链接里的节点名，默认 `hy2` |
| `HY2_NONINTERACTIVE` | `1` 不进入交互提问 |
| `HY2_FORCE_DOWNLOAD` | `1` 安装时强制重新下载最新二进制（默认已有就复用） |

## 管理命令

```bash
sudo bash install.sh info [--qr]   # 查看节点信息与 hysteria2:// 链接（--qr 需要 qrencode）
sudo bash install.sh status        # 服务状态 + 监听端口
sudo bash install.sh logs [-f]     # 最近日志 / 持续跟踪
sudo bash install.sh update        # 更新 Hysteria 核心（SHA256 校验）
sudo bash install.sh uninstall     # 卸载（--yes 跳过确认）
```

## 生成的文件

| 路径 | 说明 |
| --- | --- |
| `/etc/hysteria/config.yaml` | Hysteria 2 服务端配置（0600，属主 hysteria） |
| `/etc/hysteria/meta.env` | 节点元数据（地址/端口/密码/SNI/混淆等，root 0600，供 `info` 使用） |
| `/etc/hysteria/cert/` | 自签或复制进来的证书 |
| `/etc/hysteria/acme/` | ACME 账户与证书缓存 |
| `/usr/local/bin/hysteria` | 官方二进制 |
| `/etc/systemd/system/hysteria-server.service` | systemd 单元 |

## 客户端连接

`info` 会输出 `hysteria2://` 链接，可直接导入 v2rayN / NekoBox / Shadowrocket / Clash.Meta / sing-box 等。

- 自签证书：链接里带 `insecure=1` 和 `pinSHA256=<证书 SHA-256>`（只认 `insecure` 的客户端也能连，支持 pin 的客户端会校验证书）
- 开启混淆时：链接带 `obfs=salamander&obfs-password=...`
- **走中转（如 Azure 入口 → 本机出口）时**：把链接里的地址换成中转机 IP，`sni` 保持不变；中转机只需要转发这一个 UDP 端口（本脚本默认不做端口跳跃）

## 安全说明

- 没有 Web 门户、没有 REST API、没有任何额外监听端口，常驻进程只有 `hysteria`
- 服务以系统用户 `hysteria` 运行，`NoNewPrivileges` + `ProtectSystem=strict` + 仅 `CAP_NET_BIND_SERVICE`
- 配置里带 ACL：拒绝代理流量访问 `127.0.0.0/8`、`10.0.0.0/8`、`172.16.0.0/12`、`192.168.0.0/16`、`169.254.0.0/16`、`100.64.0.0/10`、`169.254.169.254/32` 及 IPv6 本地地址
- 二进制下载做 SHA256 校验；`hashes.txt` 与二进制来自同一 GitHub 发布，能防镜像/中间人篡改，不能防上游账号本身被攻破

## 卸载

```bash
sudo bash install.sh uninstall        # 交互确认
sudo bash install.sh uninstall --yes  # 直接卸载
```

会停止并删除服务、`/etc/hysteria`、二进制和 `hysteria` 用户。

## 许可与致谢

- MIT License，见 [LICENSE](LICENSE)
- 原项目：[yys9253462-gif/hysteria2-installer](https://github.com/yys9253462-gif/hysteria2-installer)，© 2026 Yanshan
- Hysteria 2：[HyNetworks/hysteria](https://github.com/HyNetworks/hysteria)（原 apernet/hysteria）
