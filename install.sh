#!/usr/bin/env bash
# ==============================================================================
# Jasoncopyit — Hysteria 2 个人精简版安装脚本
#
# 单用户 / 单协议 / 单端口：没有 Web 门户、没有多用户计费、没有 REST API、
# 没有多协议备用通道。只做一件事：把官方 Hysteria2 服务端装好并跑起来。
#
# 基于 yys9253462-gif/hysteria2-installer (MIT) 精简改写，原版权归原作者所有。
# 仓库: https://github.com/scccwin/Jasoncopyit
# 许可: MIT
# ==============================================================================
set -Eeuo pipefail
umask 077

HY2_DIR="/etc/hysteria"
HY2_CONFIG="${HY2_DIR}/config.yaml"
HY2_META="${HY2_DIR}/meta.env"
HY2_CERT_DIR="${HY2_DIR}/cert"
HY2_ACME_DIR="${HY2_DIR}/acme"
HY2_BIN="/usr/local/bin/hysteria"
HY2_UNIT="/etc/systemd/system/hysteria-server.service"
HY2_SVC="hysteria-server"
HY2_USER="hysteria"
HY2_DEFAULT_MASQUERADE="https://www.bing.com/"

if [[ -t 1 ]]; then
  C_G=$'\033[1;32m'; C_Y=$'\033[1;33m'; C_R=$'\033[1;31m'; C_0=$'\033[0m'
else
  C_G=""; C_Y=""; C_R=""; C_0=""
fi
log()  { printf '%s[+]%s %s\n' "$C_G" "$C_0" "$*"; }
warn() { printf '%s[!]%s %s\n' "$C_Y" "$C_0" "$*" >&2; }
die()  { printf '%s[x]%s %s\n' "$C_R" "$C_0" "$*" >&2; exit 1; }
has()  { command -v "$1" >/dev/null 2>&1; }
need_root() { [[ ${EUID:-$(id -u)} -eq 0 ]] || die "请用 root 运行：sudo bash $0 $*"; }

usage() {
  cat <<'EOF'
用法: sudo bash install.sh <命令>

命令:
  install     安装或重装 Hysteria2（交互式；也可用 HY2_* 环境变量免交互）
  info        显示节点信息与 hysteria2:// 链接（加 --qr 显示二维码，需要 qrencode）
  status      查看服务与端口状态
  logs        查看最近日志（logs -f 持续跟踪）
  update      更新 Hysteria 核心到最新版（SHA256 校验）
  uninstall   卸载（uninstall --yes 跳过确认）
  help        显示本帮助

install 可用环境变量:
  HY2_DOMAIN=example.com      用域名 + Let's Encrypt(HTTP-01) 证书；留空 = 自签证书
  HY2_EMAIL=you@example.com   ACME 邮箱（有域名时必填）
  HY2_PORT=443                UDP 监听端口（默认 443；单端口，无端口跳跃）
  HY2_PASSWORD=...            登录密码（默认随机生成）
  HY2_OBFS=1                  开启 Salamander 混淆（默认关）
  HY2_OBFS_PASSWORD=...       混淆密码（默认随机）
  HY2_CERT_MODE=auto|acme|selfsigned|custom   （默认 auto：有域名走 acme，否则自签）
  HY2_CERT_FILE / HY2_KEY_FILE                自定义证书（CERT_MODE=custom 时必填）
  HY2_CUSTOM_INSECURE=0|1     自定义证书是否按自签处理（默认 1）
  HY2_SNI=...                 SNI/证书名（默认 = 域名；自签时默认 = 公网 IP）
  HY2_ACME_HTTP_PORT=80       ACME HTTP-01 端口（80 被占时可改，需自行转发到该端口）
  HY2_MASQUERADE_URL=https://...  伪装站点（默认 https://www.bing.com/）
  HY2_HOST=1.2.3.4            生成链接时使用的地址（默认自动探测公网 IP）
  HY2_NAME=hy2                链接里的节点名
  HY2_NONINTERACTIVE=1        不进入交互提问，全用环境变量/默认值

示例:
  # 自签证书（最快，适合先跑通）
  sudo bash install.sh install

  # 域名 + Let's Encrypt，免交互
  sudo env HY2_NONINTERACTIVE=1 HY2_DOMAIN=hy2.example.com HY2_EMAIL=me@example.com \
    bash install.sh install

  # 关闭交互并指定端口/密码/混淆
  sudo env HY2_NONINTERACTIVE=1 HY2_PORT=8443 HY2_PASSWORD='xxxx' HY2_OBFS=1 \
    bash install.sh install
EOF
}

# ---------------------------------------------------------------- 小工具 ----

randhex() { openssl rand -hex "${1:-16}"; }

# YAML 双引号字符串转义
yaml_dq() {
  local s="$1"
  s="${s//\\/\\\\}"
  s="${s//\"/\\\"}"
  printf '"%s"' "$s"
}

# 对字符串做 percent-encode（用于 URI 的密码/混淆密码/节点名）
urlenc() {
  local LC_ALL=C s="$1" out="" c i
  for ((i = 0; i < ${#s}; i++)); do
    c="${s:i:1}"
    case "$c" in
      [a-zA-Z0-9._~-]) out+="$c" ;;
      *) printf -v c '%%%02X' "'$c"; out+="$c" ;;
    esac
  done
  printf '%s' "$out"
}

valid_port() {
  [[ "$1" =~ ^[0-9]{1,5}$ ]] || return 1
  local n=$((10#$1))
  ((n >= 1 && n <= 65535))
}

valid_domain() {
  ( export LC_ALL=C
    [[ "$1" =~ ^[A-Za-z0-9]([A-Za-z0-9-]{0,61}[A-Za-z0-9])?(\.[A-Za-z0-9]([A-Za-z0-9-]{0,61}[A-Za-z0-9])?)+$ ]]
  )
}

detect_public_ip() {
  local ip="" u
  for u in https://api.ipify.org https://api4.ipify.org https://icanhazip.com https://ipinfo.io/ip; do
    ip="$(curl -4 -fsS --max-time 8 "$u" 2>/dev/null | tr -d '[:space:]' || true)"
    if [[ "$ip" =~ ^[0-9]+(\.[0-9]+){3}$ ]]; then printf '%s' "$ip"; return 0; fi
  done
  return 1
}

# ------------------------------------------------------- Hysteria 二进制 ----

detect_asset() {
  case "$(uname -m)" in
    x86_64|amd64)   echo "hysteria-linux-amd64" ;;
    aarch64|arm64)  echo "hysteria-linux-arm64" ;;
    armv7l|armv7)   echo "hysteria-linux-arm" ;;
    i386|i686)      echo "hysteria-linux-386" ;;
    *) die "不支持的架构: $(uname -m)" ;;
  esac
}

resolve_latest_tag() {
  local api tag="" loc
  api="$(curl -fsSL --max-time 20 -H 'Accept: application/vnd.github+json' \
        https://api.github.com/repos/HyNetworks/hysteria/releases/latest 2>/dev/null || true)"
  tag="$(printf '%s' "$api" | sed -n 's/.*"tag_name"[[:space:]]*:[[:space:]]*"\([^"]*\)".*/\1/p' | head -n1)"
  if [[ -z "$tag" ]]; then
    # API 限流/不通时：看 releases/latest 的 302 Location（tag 形如 app/v2.14.1）
    loc="$(curl -fsSI --max-time 20 https://github.com/HyNetworks/hysteria/releases/latest 2>/dev/null \
          | tr -d '\r' | awk 'tolower($1)=="location:"{print $2}' | tail -n1 || true)"
    loc="${loc//%2F//}"; loc="${loc//%2f//}"
    if [[ "$loc" =~ /releases/tag/((app/)?v[0-9][^/?#]*) ]]; then tag="${BASH_REMATCH[1]}"; fi
  fi
  [[ -n "$tag" ]] || die "无法获取 Hysteria 最新版本号（GitHub 限流或网络不通）"
  if [[ "$tag" == *".."* ]] || ! ( export LC_ALL=C; [[ "$tag" =~ ^(app/)?v[0-9][0-9A-Za-z._-]{0,40}$ ]] ); then
    die "获取到异常的版本号: $tag"
  fi
  printf '%s\n' "$tag"
}

# 下载官方二进制，用同版本官方 hashes.txt 校验 SHA256 后再替换
download_verified() {
  local tag="$1" asset tmpdir expected got
  asset="$(detect_asset)"
  tmpdir="$(mktemp -d)"

  curl -fsSL --proto '=https' --proto-redir '=https' --max-time 60 \
    "https://github.com/HyNetworks/hysteria/releases/download/${tag}/hashes.txt" \
    -o "${tmpdir}/hashes.txt" || { rm -rf "$tmpdir"; die "下载 hashes.txt 失败"; }

  expected="$(awk -v a="$asset" '{n=$2; sub(/^.*\//,"",n); sub(/^\*/,"",n); if (n==a) print tolower($1)}' \
    "${tmpdir}/hashes.txt" | sort -u)"
  if ! [[ "$expected" =~ ^[0-9a-f]{64}$ ]]; then
    rm -rf "$tmpdir"
    die "hashes.txt 中没有 ${asset} 的唯一摘要"
  fi

  log "下载 ${asset} (${tag}) ..."
  curl -fL --proto '=https' --proto-redir '=https' --max-time 300 \
    "https://github.com/HyNetworks/hysteria/releases/download/${tag}/${asset}" \
    -o "${tmpdir}/${asset}" || { rm -rf "$tmpdir"; die "下载 ${asset} 失败"; }

  got="$(sha256sum "${tmpdir}/${asset}" | awk '{print $1}')"
  if [[ "$got" != "$expected" ]]; then
    rm -rf "$tmpdir"
    die "SHA256 校验失败: 期望 ${expected}，实际 ${got}"
  fi

  chmod +x "${tmpdir}/${asset}"
  "${tmpdir}/${asset}" version >/dev/null 2>&1 || { rm -rf "$tmpdir"; die "二进制无法运行（架构不匹配？）"; }

  install -m 0755 "${tmpdir}/${asset}" "${HY2_BIN}.new"
  if [[ -f "$HY2_BIN" ]]; then cp -f "$HY2_BIN" "${HY2_BIN}.prev"; fi
  mv -f "${HY2_BIN}.new" "$HY2_BIN"
  rm -rf "$tmpdir"
  log "Hysteria ${tag} 已安装到 ${HY2_BIN}"
}

# ------------------------------------------------------------------ 配置 ----

gen_selfsigned() {  # $1 = sni（域名或 IP）
  local sni="$1" san
  mkdir -p "$HY2_CERT_DIR"
  if [[ "$sni" =~ ^[0-9.]+$ || "$sni" == *:* ]]; then san="IP:${sni}"; else san="DNS:${sni}"; fi
  openssl req -x509 -newkey ec -pkeyopt ec_paramgen_curve:prime256v1 -nodes \
    -keyout "${HY2_CERT_DIR}/key.pem" -out "${HY2_CERT_DIR}/cert.pem" -days 3650 \
    -subj "/CN=${sni}" -addext "subjectAltName=${san}" >/dev/null 2>&1 \
    || die "生成自签证书失败"
  chmod 600 "${HY2_CERT_DIR}/key.pem"
  chmod 644 "${HY2_CERT_DIR}/cert.pem"
  chown -R "${HY2_USER}:${HY2_USER}" "$HY2_CERT_DIR"
}

cert_pin_sha256() {  # $1 = cert.pem → 证书 DER 的 SHA-256（hex）
  openssl x509 -in "$1" -outform DER 2>/dev/null \
    | openssl dgst -sha256 2>/dev/null | awk '{print $NF}' | tr 'A-F' 'a-f' || true
}

write_config() {
  local tmp
  tmp="$(mktemp "${HY2_CONFIG}.XXXXXX")"
  {
    echo "# Hysteria 2 server config (generated by Jasoncopyit installer)"
    echo "listen: :${HY2_PORT}"
    echo
    if [[ "$HY2_CERT_MODE" == "acme" ]]; then
      echo "acme:"
      echo "  domains:"
      echo "    - $(yaml_dq "$HY2_DOMAIN")"
      echo "  email: $(yaml_dq "$HY2_EMAIL")"
      echo "  type: http"
      if [[ "${HY2_ACME_HTTP_PORT:-80}" != "80" ]]; then
        echo "  http:"
        echo "    altPort: ${HY2_ACME_HTTP_PORT}"
      fi
      echo "  dir: ${HY2_ACME_DIR}"
    else
      echo "tls:"
      echo "  cert: ${HY2_CERT_FILE}"
      echo "  key: ${HY2_KEY_FILE}"
    fi
    echo
    echo "auth:"
    echo "  type: password"
    echo "  password: $(yaml_dq "$HY2_PASSWORD")"
    if [[ -n "${HY2_OBFS_PASSWORD:-}" ]]; then
      echo
      echo "obfs:"
      echo "  type: salamander"
      echo "  salamander:"
      echo "    password: $(yaml_dq "$HY2_OBFS_PASSWORD")"
    fi
    echo
    echo "masquerade:"
    echo "  type: proxy"
    echo "  proxy:"
    echo "    url: $(yaml_dq "$HY2_MASQUERADE_URL")"
    echo "    rewriteHost: true"
    echo
    echo "quic:"
    echo "  initStreamReceiveWindow: 8388608"
    echo "  maxStreamReceiveWindow: 8388608"
    echo "  initConnReceiveWindow: 20971520"
    echo "  maxConnReceiveWindow: 20971520"
    echo
    echo "# 防止代理流量访问本机 / 内网 / 云元数据地址"
    echo "acl:"
    echo "  inline:"
    echo "    - reject(127.0.0.0/8)"
    echo "    - reject(10.0.0.0/8)"
    echo "    - reject(172.16.0.0/12)"
    echo "    - reject(192.168.0.0/16)"
    echo "    - reject(169.254.0.0/16)"
    echo "    - reject(100.64.0.0/10)"
    echo "    - reject(169.254.169.254/32)"
    echo "    - reject(::1/128)"
    echo "    - reject(fc00::/7)"
    echo "    - reject(fe80::/10)"
  } > "$tmp"
  chown "${HY2_USER}:${HY2_USER}" "$tmp"
  chmod 600 "$tmp"
  mv -f "$tmp" "$HY2_CONFIG"
}

write_meta() {
  {
    printf 'HY2_HOST=%q\n' "$HY2_HOST"
    printf 'HY2_PORT=%q\n' "$HY2_PORT"
    printf 'HY2_PASSWORD=%q\n' "$HY2_PASSWORD"
    printf 'HY2_SNI=%q\n' "$HY2_SNI"
    printf 'HY2_INSECURE=%q\n' "$HY2_INSECURE"
    printf 'HY2_PIN_SHA256=%q\n' "${HY2_PIN_SHA256:-}"
    printf 'HY2_OBFS_PASSWORD=%q\n' "${HY2_OBFS_PASSWORD:-}"
    printf 'HY2_CERT_MODE=%q\n' "$HY2_CERT_MODE"
    printf 'HY2_DOMAIN=%q\n' "${HY2_DOMAIN:-}"
    printf 'HY2_NAME=%q\n' "${HY2_NAME:-hy2}"
  } > "$HY2_META"
  chmod 600 "$HY2_META"
  chown root:root "$HY2_META"
}

write_unit() {
  cat > "$HY2_UNIT" <<EOF
[Unit]
Description=Hysteria 2 Server (Jasoncopyit single-user)
Documentation=https://v2.hysteria.network/
After=network-online.target
Wants=network-online.target

[Service]
Type=simple
User=${HY2_USER}
Group=${HY2_USER}
Environment=HOME=${HY2_DIR}
Environment=HYSTERIA_LOG_LEVEL=warn
ExecStart=${HY2_BIN} server -c ${HY2_CONFIG}
Restart=on-failure
RestartSec=5
LimitNOFILE=1048576
AmbientCapabilities=CAP_NET_BIND_SERVICE
CapabilityBoundingSet=CAP_NET_BIND_SERVICE
NoNewPrivileges=true
PrivateTmp=true
ProtectSystem=strict
ProtectHome=true
ReadWritePaths=${HY2_DIR}

[Install]
WantedBy=multi-user.target
EOF
  chmod 644 "$HY2_UNIT"
  systemctl daemon-reload
}

build_uri() {
  # 依赖已 source 的 meta.env 变量
  local params="sni=$(urlenc "${HY2_SNI:-}")"
  if [[ "${HY2_INSECURE:-0}" == "1" ]]; then
    params="${params}&insecure=1"
    if [[ -n "${HY2_PIN_SHA256:-}" ]]; then
      params="${params}&pinSHA256=${HY2_PIN_SHA256}"
    fi
  fi
  if [[ -n "${HY2_OBFS_PASSWORD:-}" ]]; then
    params="${params}&obfs=salamander&obfs-password=$(urlenc "$HY2_OBFS_PASSWORD")"
  fi
  printf 'hysteria2://%s@%s:%s/?%s#%s' \
    "$(urlenc "$HY2_PASSWORD")" "$HY2_HOST" "$HY2_PORT" "$params" "$(urlenc "${HY2_NAME:-hy2}")"
}

print_summary() {
  # 依赖已 source 的 meta.env 变量
  local uri; uri="$(build_uri)"
  local obfs_txt="关闭"
  if [[ -n "${HY2_OBFS_PASSWORD:-}" ]]; then obfs_txt="salamander（密码 ${HY2_OBFS_PASSWORD}）"; fi
  local cert_txt="${HY2_CERT_MODE:-}"
  if [[ "${HY2_INSECURE:-0}" == "1" ]]; then cert_txt="${cert_txt}（自签，链接带 insecure=1）"; fi
  cat <<EOF
==================== 节点信息 ====================
地址 (Host) : ${HY2_HOST}
端口 (Port) : ${HY2_PORT} / UDP
密码        : ${HY2_PASSWORD}
SNI         : ${HY2_SNI}
证书模式    : ${cert_txt}
混淆        : ${obfs_txt}
--------------------------------------------------
hysteria2:// 链接：
${uri}
==================================================
EOF
}

# ------------------------------------------------------------------ 命令 ----

cmd_install() {
  need_root install
  local c
  for c in curl sha256sum openssl systemctl useradd; do
    has "$c" || die "缺少命令: $c"
  done
  [[ -d /run/systemd/system ]] || die "需要 systemd 环境"

  HY2_PORT="${HY2_PORT:-443}"
  HY2_PASSWORD="${HY2_PASSWORD:-}"
  HY2_OBFS="${HY2_OBFS:-0}"
  HY2_OBFS_PASSWORD="${HY2_OBFS_PASSWORD:-}"
  HY2_DOMAIN="${HY2_DOMAIN:-}"
  HY2_EMAIL="${HY2_EMAIL:-}"
  HY2_CERT_MODE="${HY2_CERT_MODE:-auto}"
  HY2_SNI="${HY2_SNI:-}"
  HY2_ACME_HTTP_PORT="${HY2_ACME_HTTP_PORT:-80}"
  HY2_MASQUERADE_URL="${HY2_MASQUERADE_URL:-$HY2_DEFAULT_MASQUERADE}"
  HY2_HOST="${HY2_HOST:-}"
  HY2_NAME="${HY2_NAME:-hy2}"

  if [[ -t 0 && -z "${HY2_NONINTERACTIVE:-}" ]]; then
    echo "--- Hysteria 2 个人精简版 · 安装 ---"
    local ans
    read -r -p "域名（直接回车 = 自签证书，用 IP 连接）: " ans || true
    [[ -n "$ans" ]] && HY2_DOMAIN="$ans"
    if [[ -n "$HY2_DOMAIN" ]]; then
      read -r -p "ACME 邮箱: " ans || true
      [[ -n "$ans" ]] && HY2_EMAIL="$ans"
    fi
    read -r -p "UDP 监听端口 [${HY2_PORT}]: " ans || true
    [[ -n "$ans" ]] && HY2_PORT="$ans"
    read -r -p "登录密码（回车 = 随机生成）: " ans || true
    [[ -n "$ans" ]] && HY2_PASSWORD="$ans"
    read -r -p "开启 Salamander 混淆? [y/N]: " ans || true
    case "${ans:-}" in [yY]*) HY2_OBFS=1 ;; esac
  fi

  valid_port "$HY2_PORT" || die "端口无效: $HY2_PORT"
  if [[ -n "$HY2_DOMAIN" ]] && ! valid_domain "$HY2_DOMAIN"; then
    die "域名无效: $HY2_DOMAIN"
  fi

  case "$HY2_CERT_MODE" in
    auto)
      if [[ -n "$HY2_DOMAIN" ]]; then HY2_CERT_MODE="acme"; else HY2_CERT_MODE="selfsigned"; fi
      ;;
    acme|selfsigned|custom) ;;
    *) die "HY2_CERT_MODE 只能是 auto|acme|selfsigned|custom" ;;
  esac

  if [[ "$HY2_CERT_MODE" == "acme" ]]; then
    [[ -n "$HY2_DOMAIN" ]] || die "acme 模式需要 HY2_DOMAIN"
    [[ -n "$HY2_EMAIL" ]] || die "acme 模式需要 HY2_EMAIL"
    valid_port "$HY2_ACME_HTTP_PORT" || die "HY2_ACME_HTTP_PORT 无效"
  fi

  if [[ -z "$HY2_PASSWORD" ]]; then HY2_PASSWORD="$(randhex 16)"; fi
  case "$HY2_OBFS" in
    1|true|yes|on) [[ -n "$HY2_OBFS_PASSWORD" ]] || HY2_OBFS_PASSWORD="$(randhex 16)" ;;
    *) HY2_OBFS_PASSWORD="" ;;
  esac

  if [[ -z "$HY2_HOST" ]]; then
    HY2_HOST="$(detect_public_ip || true)"
    if [[ -z "$HY2_HOST" ]]; then
      warn "无法自动探测公网 IP，链接里先用 <SERVER_IP> 占位（可用 HY2_HOST=... 指定）"
      HY2_HOST="<SERVER_IP>"
    fi
  fi

  # ---- 用户与目录 ----
  if ! id -u "$HY2_USER" >/dev/null 2>&1; then
    useradd --system --no-create-home --shell /usr/sbin/nologin "$HY2_USER" 2>/dev/null \
      || useradd --system --no-create-home --shell /bin/false "$HY2_USER"
  fi
  mkdir -p "$HY2_DIR" "$HY2_CERT_DIR" "$HY2_ACME_DIR"
  chown "root:${HY2_USER}" "$HY2_DIR"; chmod 750 "$HY2_DIR"
  chown -R "${HY2_USER}:${HY2_USER}" "$HY2_CERT_DIR" "$HY2_ACME_DIR"
  chmod 700 "$HY2_CERT_DIR" "$HY2_ACME_DIR"

  # ---- 二进制 ----
  if [[ -x "$HY2_BIN" && "${HY2_FORCE_DOWNLOAD:-0}" != "1" ]]; then
    log "使用已安装的二进制: $("$HY2_BIN" version 2>/dev/null | head -n1 || echo "$HY2_BIN")"
  else
    local tag; tag="$(resolve_latest_tag)"
    download_verified "$tag"
  fi

  # ---- 证书 ----
  local env_cert_file="${HY2_CERT_FILE:-}" env_key_file="${HY2_KEY_FILE:-}"
  HY2_INSECURE=0
  HY2_PIN_SHA256=""
  HY2_CERT_FILE=""
  HY2_KEY_FILE=""
  case "$HY2_CERT_MODE" in
    acme)
      if [[ "$HY2_ACME_HTTP_PORT" == "80" ]] && has ss \
        && ss -ltnH 2>/dev/null | awk '{print $4}' | grep -qE '(:|\])80$'; then
        die "TCP 80 已被占用，HTTP-01 无法签发。可先停掉占用程序，或设置 HY2_ACME_HTTP_PORT 并自行转发到该端口"
      fi
      HY2_SNI="$HY2_DOMAIN"
      local resolved
      resolved="$(getent ahostsv4 "$HY2_DOMAIN" 2>/dev/null | awk 'NR==1{print $1}' || true)"
      if [[ -n "$resolved" && "$HY2_HOST" != "<SERVER_IP>" && "$resolved" != "$HY2_HOST" ]]; then
        warn "域名 ${HY2_DOMAIN} 解析到 ${resolved}，与本机公网 IP ${HY2_HOST} 不一致，ACME 可能失败"
      fi
      ;;
    selfsigned)
      if [[ -z "$HY2_SNI" ]]; then
        [[ "$HY2_HOST" != "<SERVER_IP>" ]] || die "探测不到公网 IP，请用 HY2_SNI 或 HY2_HOST 指定"
        HY2_SNI="$HY2_HOST"
      fi
      if ! valid_domain "$HY2_SNI" && [[ ! "$HY2_SNI" =~ ^[0-9.]+$ ]]; then
        die "自签证书的 SNI 无效: $HY2_SNI（需为域名或 IPv4）"
      fi
      log "生成自签证书（SNI=${HY2_SNI}）..."
      gen_selfsigned "$HY2_SNI"
      HY2_CERT_FILE="${HY2_CERT_DIR}/cert.pem"
      HY2_KEY_FILE="${HY2_CERT_DIR}/key.pem"
      HY2_INSECURE=1
      ;;
    custom)
      local src_cert="$env_cert_file" src_key="$env_key_file"
      [[ -n "$src_cert" && -n "$src_key" ]] || die "CERT_MODE=custom 需要 HY2_CERT_FILE 和 HY2_KEY_FILE"
      [[ -r "$src_cert" && -r "$src_key" ]] || die "证书文件不可读: $src_cert / $src_key"
      [[ -n "$HY2_SNI" ]] || die "CERT_MODE=custom 需要 HY2_SNI"
      install -m 644 "$src_cert" "${HY2_CERT_DIR}/cert.pem"
      install -m 600 "$src_key" "${HY2_CERT_DIR}/key.pem"
      chown "${HY2_USER}:${HY2_USER}" "${HY2_CERT_DIR}/cert.pem" "${HY2_CERT_DIR}/key.pem"
      HY2_CERT_FILE="${HY2_CERT_DIR}/cert.pem"
      HY2_KEY_FILE="${HY2_CERT_DIR}/key.pem"
      HY2_INSECURE="${HY2_CUSTOM_INSECURE:-1}"
      ;;
  esac
  if [[ "$HY2_CERT_MODE" != "acme" ]]; then
    HY2_PIN_SHA256="$(cert_pin_sha256 "$HY2_CERT_FILE" || true)"
    if [[ ! "$HY2_PIN_SHA256" =~ ^[0-9a-f]{64}$ ]]; then HY2_PIN_SHA256=""; fi
  fi

  # ---- 写配置 / 元数据 / systemd ----
  write_config
  write_meta
  write_unit

  systemctl enable "$HY2_SVC" >/dev/null 2>&1 || true
  systemctl restart "$HY2_SVC"
  sleep 2
  if ! systemctl is-active --quiet "$HY2_SVC"; then
    journalctl -u "$HY2_SVC" -n 30 --no-pager || true
    die "服务未能启动，日志见上"
  fi
  log "服务已启动: systemctl status ${HY2_SVC}"
  echo
  print_summary
  echo
  local fw="UDP ${HY2_PORT}"
  [[ "$HY2_CERT_MODE" == "acme" ]] && fw="${fw} 和 TCP ${HY2_ACME_HTTP_PORT}"
  warn "别忘了在云安全组 / 本机防火墙放行: ${fw}"
}

cmd_info() {
  [[ -f "$HY2_META" ]] || die "尚未安装（找不到 ${HY2_META}）"
  # shellcheck disable=SC1090
  source "$HY2_META"
  print_summary
  echo "提示: 走 Azure 等中转时，把链接里的地址换成中转机 IP，sni 保持不变。"
  if [[ "${1:-}" == "--qr" ]]; then
    if has qrencode; then
      echo
      qrencode -t ANSIUTF8 "$(build_uri)"
    else
      warn "未安装 qrencode，跳过二维码"
    fi
  fi
}

cmd_status() {
  if has systemctl; then
    systemctl status "$HY2_SVC" --no-pager -l 2>&1 | sed -n '1,15p' || true
  fi
  echo
  if has ss; then
    ss -lunp 2>/dev/null | grep -i hysteria || warn "未看到 hysteria 的 UDP 监听"
  else
    warn "未找到 ss 命令，无法列出监听端口"
  fi
}

cmd_logs() {
  if [[ "${1:-}" == "-f" ]]; then
    journalctl -u "$HY2_SVC" -f
  else
    journalctl -u "$HY2_SVC" -n 100 --no-pager
  fi
}

cmd_update() {
  need_root update
  has curl || die "缺少 curl"
  [[ -x "$HY2_BIN" ]] || die "尚未安装，先运行 install"
  local tag; tag="$(resolve_latest_tag)"
  download_verified "$tag"
  systemctl restart "$HY2_SVC"
  sleep 1
  systemctl is-active --quiet "$HY2_SVC" || die "重启失败，查看: journalctl -u ${HY2_SVC} -n 50"
  log "已更新并重启: $("$HY2_BIN" version 2>/dev/null | head -n1 || true)"
}

cmd_uninstall() {
  need_root uninstall
  if [[ "${1:-}" != "--yes" && -t 0 ]]; then
    local a
    read -r -p "确定卸载 Hysteria2 并删除 ${HY2_DIR} 吗？[y/N] " a || true
    [[ "${a:-}" == [yY]* ]] || { echo "已取消"; return 0; }
  fi
  systemctl disable --now "$HY2_SVC" >/dev/null 2>&1 || true
  rm -f "$HY2_UNIT"
  systemctl daemon-reload >/dev/null 2>&1 || true
  rm -rf "$HY2_DIR"
  rm -f "$HY2_BIN" "${HY2_BIN}.prev" "${HY2_BIN}.new"
  if id -u "$HY2_USER" >/dev/null 2>&1; then userdel "$HY2_USER" >/dev/null 2>&1 || true; fi
  log "已卸载"
}

main() {
  local cmd="${1:-help}"
  shift || true
  case "$cmd" in
    install)   cmd_install "$@" ;;
    info)      cmd_info "$@" ;;
    status)    cmd_status "$@" ;;
    logs)      cmd_logs "$@" ;;
    update)    cmd_update "$@" ;;
    uninstall) cmd_uninstall "$@" ;;
    help|-h|--help) usage ;;
    *) echo "未知命令: $cmd"; echo; usage; exit 1 ;;
  esac
}

if [[ "${BASH_SOURCE[0]}" == "$0" ]]; then
  main "$@"
fi
