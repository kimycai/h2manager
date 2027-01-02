#!/usr/bin/env bash
# Minimal one-shot Hysteria 2 server deployment for Ubuntu 22.04/24.04.
# Installs Hysteria with the official installer and prints one client URI.
set -Eeuo pipefail
IFS=$'\n\t'
umask 077

readonly INSTALL_URL='https://get.hy2.sh/'
readonly BINARY='/usr/local/bin/hysteria'
readonly CONFIG_DIR='/etc/hysteria'
readonly CONFIG_FILE="$CONFIG_DIR/config.yaml"
readonly CERT_FILE="$CONFIG_DIR/server.crt"
readonly KEY_FILE="$CONFIG_DIR/server.key"
readonly SERVICE='hysteria-server.service'

log() { printf '[%s] %s\n' "$1" "$2"; }
die() { log '错误' "$*" >&2; exit 1; }

cleanup() {
    [[ -z "${INSTALLER_FILE:-}" ]] || rm -f -- "$INSTALLER_FILE"
    [[ -z "${STAGE_DIR:-}" ]] || rm -rf -- "$STAGE_DIR"
}
trap cleanup EXIT
trap 'rc=$?; log "失败" "部署中断（退出码 $rc）。可查看：journalctl -u hysteria-server.service -n 50 --no-pager" >&2; exit "$rc"' ERR

[[ "$EUID" -eq 0 ]] || die '请使用 root 运行：sudo bash hysteria-deploy.sh'
[[ -r /etc/os-release ]] || die '无法识别操作系统。'
# shellcheck disable=SC1091
source /etc/os-release
[[ "${ID:-}" == ubuntu && ("${VERSION_ID:-}" == 22.04 || "${VERSION_ID:-}" == 24.04) ]] \
    || die '仅支持 Ubuntu 22.04 LTS / 24.04 LTS。'

for cmd in bash curl openssl systemctl install mktemp chmod chown getent id grep sed cp date mv rmdir ss; do
    command -v "$cmd" >/dev/null 2>&1 || die "缺少系统命令：$cmd"
done

[[ ! -e "$BINARY" && ! -L "$BINARY" ]] || die '检测到已有 Hysteria 二进制；为避免覆盖现有服务，本脚本只处理全新安装。'
if systemctl list-unit-files "$SERVICE" --no-legend 2>/dev/null | grep -q .; then
    die '检测到已有 Hysteria systemd 服务；为避免覆盖现有服务，本脚本只处理全新安装。'
fi

PORT="${PORT:-443}"
[[ "$PORT" =~ ^[0-9]{1,5}$ ]] && (( 10#$PORT >= 1 && 10#$PORT <= 65535 )) || die 'PORT 必须是 1–65535 的端口号。'

if ss -H -lun "sport = :$PORT" 2>/dev/null | grep -q .; then
    die "UDP $PORT 端口已被占用，请设置其他端口，例如：PORT=8443。"
fi

SERVER_HOST="${SERVER_HOST:-}"
if [[ -z "$SERVER_HOST" ]]; then
    SERVER_HOST="$(curl -4fsS --connect-timeout 8 https://api.ipify.org || true)"
fi
if [[ -z "$SERVER_HOST" ]]; then
    if [[ -t 0 ]]; then
        read -r -p '无法自动获取公网 IPv4，请输入服务器公网 IP 或域名：' SERVER_HOST
    else
        die '无法自动获取公网 IPv4。请设置环境变量 SERVER_HOST 后重试。'
    fi
fi
if [[ "$SERVER_HOST" == *:* ]]; then
    [[ "$SERVER_HOST" =~ ^[0-9A-Fa-f:]+$ ]] || die '服务器 IPv6 地址格式无效。'
    URI_HOST="[$SERVER_HOST]"
else
    [[ "$SERVER_HOST" =~ ^[A-Za-z0-9.-]+$ && "$SERVER_HOST" != .* && "$SERVER_HOST" != *. ]] || die '服务器 IP/域名格式无效。'
    URI_HOST="$SERVER_HOST"
fi

SNI="${SNI:-bing.com}"
if [[ -t 0 ]]; then
    read -r -p "请输入 TLS SNI（默认：bing.com）：" INPUT_SNI
    SNI="${INPUT_SNI:-$SNI}"
fi
[[ "$SNI" =~ ^[A-Za-z0-9.-]+$ && "$SNI" != .* && "$SNI" != *. ]] || die 'SNI 格式无效，请输入域名。'

# Back up any pre-existing configuration before the official installer
# has a chance to create or replace its example config.
if [[ -e "$CONFIG_DIR" || -L "$CONFIG_DIR" ]]; then
    [[ -d "$CONFIG_DIR" && ! -L "$CONFIG_DIR" ]] || die "$CONFIG_DIR 不是普通目录，拒绝覆盖。"
    BACKUP_DIR="${CONFIG_DIR}.backup.$(date +%Y%m%d-%H%M%S)"
    cp -a -- "$CONFIG_DIR" "$BACKUP_DIR"
    log '信息' "原配置已备份至 $BACKUP_DIR"
fi

log '信息' '下载并检查 Hysteria 官方安装器……'
INSTALLER_FILE="$(mktemp)"
curl -fsSL --connect-timeout 15 --retry 2 "$INSTALL_URL" -o "$INSTALLER_FILE"
[[ -s "$INSTALLER_FILE" ]] || die '官方安装器下载结果为空。'
bash -n "$INSTALLER_FILE"
log '信息' '调用官方安装器安装 Hysteria 2……'
HYSTERIA_USER=hysteria bash "$INSTALLER_FILE"
[[ -x "$BINARY" ]] || die '官方安装器执行后未找到可执行的 Hysteria 二进制。'
"$BINARY" version >/dev/null

SERVICE_USER="$(systemctl show "$SERVICE" --property=User --value 2>/dev/null || true)"
SERVICE_GROUP="$(systemctl show "$SERVICE" --property=Group --value 2>/dev/null || true)"
[[ -n "$SERVICE_USER" ]] || SERVICE_USER=root
id "$SERVICE_USER" >/dev/null 2>&1 || die "服务用户不存在：$SERVICE_USER"
if [[ -z "$SERVICE_GROUP" ]]; then
    SERVICE_GROUP="$(id -gn "$SERVICE_USER")"
fi
getent group "$SERVICE_GROUP" >/dev/null 2>&1 || die "服务组不存在：$SERVICE_GROUP"

install -d -o root -g "$SERVICE_GROUP" -m 750 "$CONFIG_DIR"
STAGE_DIR="$(mktemp -d "$CONFIG_DIR/.deploy.XXXXXX")"
PASSWORD="$(openssl rand -hex 16)"

log '信息' '生成自签 TLS 证书并写入服务配置……'
openssl req -x509 -newkey rsa:2048 -sha256 -nodes -days 3650 \
    -keyout "$STAGE_DIR/server.key" \
    -out "$STAGE_DIR/server.crt" \
    -subj "/CN=$SNI" \
    -addext "subjectAltName=DNS:$SNI" >/dev/null 2>&1
openssl x509 -in "$STAGE_DIR/server.crt" -noout -checkend 0 >/dev/null
openssl verify -CAfile "$STAGE_DIR/server.crt" "$STAGE_DIR/server.crt" >/dev/null 2>&1

cat > "$STAGE_DIR/config.yaml" <<CONFIG
listen: :$PORT
tls:
  cert: $CERT_FILE
  key: $KEY_FILE
  sniGuard: dns-san
auth:
  type: password
  password: '$PASSWORD'
CONFIG

chown root:"$SERVICE_GROUP" "$STAGE_DIR/server.crt" "$STAGE_DIR/server.key" "$STAGE_DIR/config.yaml"
chmod 644 "$STAGE_DIR/server.crt"
chmod 640 "$STAGE_DIR/server.key" "$STAGE_DIR/config.yaml"
mv -f -- "$STAGE_DIR/server.crt" "$CERT_FILE"
mv -f -- "$STAGE_DIR/server.key" "$KEY_FILE"
mv -f -- "$STAGE_DIR/config.yaml" "$CONFIG_FILE"
rmdir "$STAGE_DIR"
STAGE_DIR=''

log '信息' '启用并重启 Hysteria 服务以加载新配置……'
# The official installer may already have started the service with its sample
# config. "enable --now" would leave an active service untouched, so restart
# explicitly after installing our generated config and certificate.
systemctl enable "$SERVICE"
systemctl restart "$SERVICE"
systemctl is-active --quiet "$SERVICE" || die 'Hysteria 服务未能进入 active 状态。'

# Open UDP only after the service has started successfully. If UFW rejects the
# rule, still print the client link and tell the user to add the rule manually.
if command -v ufw >/dev/null 2>&1 && ufw status 2>/dev/null | grep -q '^Status: active'; then
    if ufw allow "$PORT/udp" comment 'Hysteria 2' >/dev/null; then
        log '信息' "UFW 已允许 UDP $PORT 入站。"
    else
        log '警告' "UFW 自动放行失败，请手动执行：ufw allow $PORT/udp"
    fi
fi

FINGERPRINT="$(openssl x509 -in "$CERT_FILE" -noout -fingerprint -sha256 | sed 's/^[^=]*=//')"
[[ "$FINGERPRINT" =~ ^([A-Fa-f0-9]{2}:){31}[A-Fa-f0-9]{2}$ ]] || die '无法读取证书 SHA-256 指纹。'
ENCODED_FINGERPRINT="${FINGERPRINT//:/%3A}"

printf '\n'
log '成功' 'Hysteria 2 已安装并启动。'
log '提示' "请确认云服务器安全组/Oracle Cloud VCN 或 NSG 已允许 UDP $PORT 入站。"
NODE_NAME="Hysteria2-$(date +%F)"
printf '%s\n' "hysteria2://${PASSWORD}@${URI_HOST}:${PORT}?sni=${SNI}&insecure=0&allowInsecure=0&pinSHA256=${ENCODED_FINGERPRINT}#${NODE_NAME}"
