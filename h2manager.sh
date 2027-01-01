#!/usr/bin/env bash
# Hysteria 2 Manager - single-file edition
set -Eeuo pipefail

readonly H2M_VERSION="2.0.0-rebuild"
readonly H2M_REPO="kimycai/h2manager"
readonly H2M_BRANCH="rebuild-v2"
readonly H2M_INSTALL_PATH="/usr/local/bin/h2manager"
readonly H2M_RAW_URL="https://raw.githubusercontent.com/${H2M_REPO}/${H2M_BRANCH}/h2manager.sh"

check_ubuntu_support() {
    [[ -r /etc/os-release ]] || { error "无法读取系统版本信息"; return 1; }
    source /etc/os-release
    [[ "${ID:-}" == ubuntu ]] || { error "首要支持系统为 Ubuntu 22.04/24.04 LTS"; return 1; }
    case "${VERSION_ID:-}" in
        22.04|24.04) info "系统检查通过：${PRETTY_NAME:-Ubuntu}" ;;
        *) error "暂不支持 Ubuntu ${VERSION_ID:-未知版本}，请使用 Ubuntu 22.04/24.04 LTS"; return 1 ;;
    esac
}

manager_install_or_update() {
    local src="${BASH_SOURCE[0]}" tmp backup
    install -d -m 755 "$(dirname "$H2M_INSTALL_PATH")"
    tmp="$(mktemp "${H2M_INSTALL_PATH}.tmp.XXXXXX")" || return 1
    [[ -f "$src" && -r "$src" ]] || { rm -f "$tmp"; error "请先下载完整的 h2manager.sh 文件再运行"; return 1; }
    cp -- "$src" "$tmp" || { rm -f "$tmp"; return 1; }
    bash -n "$tmp" || { rm -f "$tmp"; error "语法检查失败，未安装"; return 1; }
    if [[ -f "$H2M_INSTALL_PATH" ]]; then
        install -d -m 700 "$H2M_BACKUP_DIR"
        backup="$(mktemp "$H2M_BACKUP_DIR/h2manager-$(date +%Y%m%d-%H%M%S).XXXXXX.sh")" || { rm -f "$tmp"; error "无法创建旧版本备份文件"; return 1; }
        cp -p "$H2M_INSTALL_PATH" "$backup" || { rm -f "$backup" "$tmp"; error "旧版本备份失败"; return 1; }
        chmod 600 "$backup"
    fi
    chmod 700 "$tmp"; chown root:root "$tmp"
    mv -f "$tmp" "$H2M_INSTALL_PATH" || { rm -f "$tmp"; return 1; }
    success "管理器已安装/更新：$H2M_INSTALL_PATH"
}
manager_upgrade_from_github() {
    require_command curl || return 1
    local tmp backup
    install -d -m 755 "$(dirname "$H2M_INSTALL_PATH")"
    tmp="$(mktemp "${H2M_INSTALL_PATH}.tmp.XXXXXX")" || return 1
    curl -fL --connect-timeout 15 --retry 2 "$H2M_RAW_URL" -o "$tmp" || { rm -f "$tmp"; error "下载失败，当前版本未改变"; return 1; }
    [[ -s "$tmp" ]] || { rm -f "$tmp"; error "下载文件为空，当前版本未改变"; return 1; }
    [[ "$(head -n 1 "$tmp")" == '#!/usr/bin/env bash' ]] || { rm -f "$tmp"; error "下载文件不是预期的 Bash 脚本"; return 1; }
    bash -n "$tmp" || { rm -f "$tmp"; error "新脚本语法检查失败"; return 1; }
    install -d -m 700 "$H2M_BACKUP_DIR"
    if [[ -f "$H2M_INSTALL_PATH" ]]; then
        backup="$(mktemp "$H2M_BACKUP_DIR/h2manager-$(date +%Y%m%d-%H%M%S).XXXXXX.sh")" || { rm -f "$tmp"; error "无法创建升级备份文件"; return 1; }
        cp -p "$H2M_INSTALL_PATH" "$backup" || { rm -f "$backup" "$tmp"; error "升级前备份失败"; return 1; }
        chmod 600 "$backup"
    fi
    chmod 700 "$tmp"; chown root:root "$tmp"
    mv -f "$tmp" "$H2M_INSTALL_PATH" || { rm -f "$tmp"; error "替换失败"; return 1; }
    success "管理器更新完成，新版本下次启动生效"
}
manager_uninstall() {
    [[ -f "$H2M_INSTALL_PATH" ]] || { warn "管理器尚未安装"; return 0; }
    printf '%s\n' "只删除管理器脚本，不会卸载 Hysteria 2，也不会删除配置和证书。"
    confirm "确定卸载管理器吗？" || return 0
    rm -f -- "$H2M_INSTALL_PATH" && success "管理器已卸载"
}

readonly HY2_INSTALL_URL="https://get.hy2.sh/"
readonly HY2_BINARY="/usr/local/bin/hysteria"
readonly HY2_CONFIG_DIR="/etc/hysteria"
readonly HY2_CONFIG_FILE="/etc/hysteria/config.yaml"
readonly HY2_SERVICE="hysteria-server.service"
readonly H2M_BACKUP_DIR="/var/backups/h2manager"

info()    { printf '[信息] %s\n' "$*"; }
success() { printf '[成功] %s\n' "$*"; }
warn()    { printf '[警告] %s\n' "$*" >&2; }
error()   { printf '[错误] %s\n' "$*" >&2; }

require_root() {
    if [[ "${EUID:-$(id -u)}" -ne 0 ]]; then
        error '请使用 root 用户运行此管理器。'
        exit 1
    fi
}

require_command() {
    command -v "$1" >/dev/null 2>&1 || {
        error "缺少必要命令：$1"
        return 1
    }
}

confirm() {
    local prompt="$1" answer
    printf '%s [y/N]: ' "$prompt"
    read -r answer || return 1
    [[ "$answer" == "y" || "$answer" == "Y" ]]
}

pause() {
    printf '\n按回车键返回菜单...'
    read -r _ || true
}

backup_hysteria_config() {
    if [[ ! -d "$HY2_CONFIG_DIR" ]]; then
        info '未发现 Hysteria 配置目录，无需备份。'
        return 0
    fi

    local timestamp archive
    timestamp="$(date +%Y%m%d-%H%M%S)"
    install -d -m 700 "$H2M_BACKUP_DIR"
    archive="$(mktemp "$H2M_BACKUP_DIR/hysteria-config-$timestamp.XXXXXX.tar.gz")" || {
        error '无法创建配置备份文件。'
        return 1
    }

    if tar -czf "$archive" -C /etc hysteria; then
        chmod 600 "$archive"
        success "配置备份已保存：$archive"
    else
        rm -f -- "$archive"
        error '配置备份失败，已中止后续操作。'
        return 1
    fi
}

check_hysteria_installed() {
    [[ -x "$HY2_BINARY" ]]
}

check_hysteria_config() {
    [[ -s "$HY2_CONFIG_FILE" ]]
}
install_or_upgrade_hysteria() {
    require_command curl || return 1
    require_command bash || return 1
    require_command tar || return 1

    local action='首次安装'
    if check_hysteria_installed; then
        action='升级 / 修复安装'
        info "检测到现有版本：$("$HY2_BINARY" version 2>&1 | head -n 1 || true)"
        if ! backup_hysteria_config; then
            return 1
        fi
    fi

    printf '即将调用 Hysteria 官方安装器执行%s。\n' "$action"
    printf '%s\n' '说明：官方安装器负责二进制、运行用户和 systemd 服务文件。'
    printf '%s\n' '升级时官方安装器可能自动重启正在运行的服务。'
    if ! confirm '继续执行吗？'; then
        info '已取消。'
        return 0
    fi

    local installer
    installer="$(mktemp)"
    info '正在下载官方安装脚本……'
    if ! curl -fsSL "$HY2_INSTALL_URL" -o "$installer"; then
        rm -f "$installer"
        error '下载官方安装脚本失败。'
        return 1
    fi
    if [[ ! -s "$installer" ]]; then
        rm -f "$installer"
        error '官方安装脚本为空，已中止执行。'
        return 1
    fi

    info '正在执行官方安装器……'
    if ! bash "$installer"; then
        rm -f "$installer"
        error '官方安装器执行失败，请检查上方输出。'
        return 1
    fi
    rm -f "$installer"

    if ! check_hysteria_installed; then
        error "安装器执行结束，但未找到可执行文件：$HY2_BINARY"
        return 1
    fi

    success "Hysteria 已安装：$("$HY2_BINARY" version 2>&1 | head -n 1 || echo '版本信息不可用')"
    if check_hysteria_config; then
        info '检测到现有配置。请在服务状态菜单确认服务是否正常。'
    else
        warn "尚无实际配置文件（$HY2_CONFIG_FILE）。首次安装不会自动启动服务，请先完成配置。"
    fi
}

uninstall_hysteria() {
    require_command curl || return 1
    require_command bash || return 1

    printf '%s\n' '官方卸载器将移除 Hysteria 二进制和官方 systemd 服务文件。'
    printf '%s\n' '官方默认保留 /etc/hysteria 配置目录；本管理器也不会主动删除它。'
    if ! confirm '确定卸载 Hysteria 2 吗？'; then
        info '已取消卸载。'
        return 0
    fi

    if ! backup_hysteria_config; then
        return 1
    fi

    local installer
    installer="$(mktemp)"
    info '正在下载官方卸载脚本……'
    if ! curl -fsSL "$HY2_INSTALL_URL" -o "$installer"; then
        rm -f "$installer"
        error '下载官方卸载脚本失败。'
        return 1
    fi
    if [[ ! -s "$installer" ]]; then
        rm -f "$installer"
        error '官方卸载脚本为空，已中止执行。'
        return 1
    fi

    if ! bash "$installer" --remove; then
        rm -f "$installer"
        error '官方卸载器执行失败，请检查上方输出。'
        return 1
    fi
    rm -f "$installer"

    if check_hysteria_installed; then
        error '卸载器执行结束，但 Hysteria 二进制仍然存在，请检查系统。'
        return 1
    fi

    success 'Hysteria 二进制及官方服务文件已按官方卸载流程处理。'
    info '配置目录未删除；如需清理，请在确认备份后手动处理。'
}
ensure_service_prerequisites() {
    if ! check_hysteria_installed; then
        error '尚未安装 Hysteria 2，请先执行安装。'
        return 1
    fi
    if ! check_hysteria_config; then
        error "配置文件不存在或为空：$HY2_CONFIG_FILE"
        return 1
    fi
    if ! systemctl cat "$HY2_SERVICE" >/dev/null 2>&1; then
        error "未找到官方 systemd 服务：$HY2_SERVICE"
        error '请先通过官方安装器安装 Hysteria 2。'
        return 1
    fi
}

start_hysteria_service() {
    ensure_service_prerequisites || return 1
    if systemctl start "$HY2_SERVICE" && systemctl is-active --quiet "$HY2_SERVICE"; then
        success 'Hysteria 服务已启动并处于 active 状态。'
    else
        error '启动失败或服务未进入 active 状态。'
        systemctl status "$HY2_SERVICE" --no-pager || true
        return 1
    fi
}

stop_hysteria_service() {
    if ! systemctl cat "$HY2_SERVICE" >/dev/null 2>&1; then
        error "未找到服务：$HY2_SERVICE"
        return 1
    fi
    if systemctl stop "$HY2_SERVICE"; then
        local active_state
        active_state="$(systemctl show "$HY2_SERVICE" --property=ActiveState --value 2>/dev/null || true)"
        if [[ "$active_state" == "inactive" ]]; then
            success 'Hysteria 服务已停止。开机自启动设置未改变。'
            return 0
        fi
        error "停止命令已执行，但服务状态为：${active_state:-未知}"
    else
        error '停止服务失败，请检查 systemd 状态。'
        systemctl status "$HY2_SERVICE" --no-pager || true
        return 1
    fi
}

restart_hysteria_service() {
    ensure_service_prerequisites || return 1
    if systemctl restart "$HY2_SERVICE" && systemctl is-active --quiet "$HY2_SERVICE"; then
        success 'Hysteria 服务已重启并处于 active 状态。'
    else
        error '重启失败或服务未进入 active 状态。'
        systemctl status "$HY2_SERVICE" --no-pager || true
        return 1
    fi
}

show_hysteria_status() {
    if ! systemctl cat "$HY2_SERVICE" >/dev/null 2>&1; then
        warn "未找到官方服务单元：$HY2_SERVICE"
        return 1
    fi
    systemctl status "$HY2_SERVICE" --no-pager || true
    printf '\n'
    printf '开机自启动：'
    systemctl is-enabled "$HY2_SERVICE" 2>/dev/null || true
    printf '配置文件：'
    if check_hysteria_config; then
        printf '存在（%s）\n' "$HY2_CONFIG_FILE"
    else
        printf '缺失或为空（%s）\n' "$HY2_CONFIG_FILE"
    fi
}

show_hysteria_logs() {
    if ! systemctl cat "$HY2_SERVICE" >/dev/null 2>&1; then
        error "未找到服务：$HY2_SERVICE"
        return 1
    fi
    journalctl -u "$HY2_SERVICE" -n 100 --no-pager
}


ensure_yaml_dependency() {
    require_command python3 || return 1
    python3 -c 'import yaml' >/dev/null 2>&1 && return 0
    info '正在安装配置解析依赖 python3-yaml……'
    apt-get update && apt-get install -y python3-yaml || { error '安装 PyYAML 失败。'; return 1; }
    python3 -c 'import yaml' >/dev/null 2>&1
}
config_validate_file() {
    python3 - "$1" "$HY2_SERVICE" <<'PY'
import os, re, sys, shutil, subprocess, yaml

path, service = sys.argv[1:3]
errors, warnings = [], []
def run(args, input_text=None):
    return subprocess.run(args, input=input_text, text=True, stdout=subprocess.PIPE,
                          stderr=subprocess.PIPE, check=False)
def fail(message): errors.append(message)
def warn(message): warnings.append(message)

try:
    with open(path, encoding="utf-8") as stream:
        cfg = yaml.safe_load(stream)
except Exception as exc:
    sys.exit("[错误] YAML 解析失败: " + str(exc))
if not isinstance(cfg, dict):
    sys.exit("[错误] 配置顶层必须是 mapping。")

# Authentication selector and required fields.
auth = cfg.get("auth")
if not isinstance(auth, dict):
    fail("auth 必须是 mapping。")
else:
    kind = auth.get("type")
    if kind == "password":
        if not isinstance(auth.get("password"), str) or not auth["password"]:
            fail("auth.type=password 时必须设置非空 password。")
    elif kind == "userpass":
        users = auth.get("userpass")
        if not isinstance(users, dict) or not users:
            fail("auth.type=userpass 时必须设置非空 userpass mapping。")
    elif kind == "http":
        http = auth.get("http")
        if not isinstance(http, dict) or not isinstance(http.get("url"), str) or not http["url"]:
            fail("auth.type=http 时必须设置 auth.http.url。")
    elif kind == "command":
        command = auth.get("command")
        if not isinstance(command, str) or not command:
            fail("auth.type=command 时必须设置 auth.command。")
    else:
        fail("auth.type 必须为 password、userpass、http 或 command。")

# TLS mode and certificate/key checks.
tls, acme = cfg.get("tls"), cfg.get("acme")
if ("tls" in cfg) == ("acme" in cfg):
    fail("tls 与 acme 必须且只能配置其中一项。")
if "tls" in cfg:
    if not isinstance(tls, dict):
        fail("tls 必须是 mapping。")
    else:
        cert, key = tls.get("cert"), tls.get("key")
        for label, value in (("证书", cert), ("私钥", key)):
            if not isinstance(value, str) or not value:
                fail("TLS " + label + "路径未配置。")
            elif not os.path.isabs(value):
                fail("TLS " + label + "路径必须是绝对路径：" + value)
            elif not os.path.isfile(value) or not os.access(value, os.R_OK):
                fail("TLS " + label + "文件不存在或当前用户不可读：" + value)
        if isinstance(cert, str) and os.path.isfile(cert) and isinstance(key, str) and os.path.isfile(key):
            if shutil.which("openssl"):
                x = run(["openssl", "x509", "-in", cert, "-noout", "-checkend", "0"])
                if x.returncode:
                    fail("TLS 证书已过期或无法解析：" + x.stderr.strip())
                else:
                    soon = run(["openssl", "x509", "-in", cert, "-noout", "-checkend", "2592000"])
                    if soon.returncode:
                        warn("TLS 证书将在 30 天内到期。")
                    subject = run(["openssl", "x509", "-in", cert, "-noout", "-subject", "-dates"])
                    if subject.returncode == 0:
                        print("[证书] " + subject.stdout.strip().replace("\n", " | "))
                    san = run(["openssl", "x509", "-in", cert, "-noout", "-ext", "subjectAltName"])
                    if san.returncode == 0 and san.stdout.strip():
                        print("[证书 SAN] " + san.stdout.strip().replace("\n", " "))
                    else:
                        warn("证书没有可读取的 subjectAltName 扩展；请确认客户端 SNI 与证书配置兼容。")
                cert_pub = run(["openssl", "x509", "-in", cert, "-pubkey", "-noout"])
                key_pub = run(["openssl", "pkey", "-in", key, "-pubout"])
                if cert_pub.returncode or key_pub.returncode:
                    fail("无法读取证书或私钥公钥；请检查文件格式及私钥口令。")
                elif cert_pub.stdout.strip() != key_pub.stdout.strip():
                    fail("证书与私钥不匹配。")
                else:
                    print("[证书] 证书与私钥公钥匹配。")
            else:
                warn("系统未安装 openssl，跳过证书有效期和公私钥匹配检查。")
elif "acme" in cfg:
    if not isinstance(acme, dict):
        fail("acme 必须是 mapping。")
    else:
        domains = acme.get("domains")
        if not isinstance(domains, list) or not domains or not all(isinstance(d, str) and d.strip() for d in domains):
            fail("acme.domains 必须是非空域名列表。")

# Listen address. Hysteria supports a single port, a port range and realm://.
listen = cfg.get("listen", ":443")
if not isinstance(listen, str) or not listen.strip():
    fail("listen 必须是非空字符串。")
elif listen.startswith("realm://"):
    print("[监听] Hysteria Realms 模式，跳过本机 UDP 端口占用检查。")
else:
    endpoint = listen.rsplit(":", 1)
    port_spec = endpoint[-1]
    if len(endpoint) == 1:
        port_spec = listen
    match = re.fullmatch(r"([0-9]+)(?:-([0-9]+))?", port_spec)
    if not match:
        fail("无法识别 listen 端口格式：" + listen)
    else:
        first = int(match.group(1))
        last = int(match.group(2) or first)
        if not (1 <= first <= 65535 and 1 <= last <= 65535 and first <= last):
            fail("listen 端口必须在 1–65535 范围内，且端口范围起点不得大于终点。")
        else:
            print("[监听] UDP 端口：" + (str(first) if first == last else f"{first}-{last}"))
            if shutil.which("ss"):
                result = run(["ss", "-H", "-lunp"])
                occupied = []
                if result.returncode == 0:
                    for line in result.stdout.splitlines():
                        fields = line.split()
                        if len(fields) < 5:
                            continue
                        local = fields[4]
                        port_match = re.search(r":([0-9]+)$", local)
                        if port_match and int(port_match.group(1)) == first:
                            proc = " ".join(fields[5:]) if len(fields) > 5 else "进程信息不可用"
                            if "hysteria" in proc.lower():
                                warn(f"UDP {first} 当前由 Hysteria 进程占用（可能是正在运行的本服务）。")
                            else:
                                occupied.append(proc)
                if occupied:
                    fail(f"UDP {first} 已被其他进程占用：" + "; ".join(occupied))
                elif not result.returncode:
                    print("[监听] 未发现其他进程占用首个 UDP 端口。")
            else:
                warn("系统缺少 ss 命令，跳过 UDP 端口占用检查。")

# Check whether the official systemd service account can read certificate files.
if "tls" in cfg and isinstance(tls, dict) and shutil.which("systemctl") and shutil.which("runuser"):
    unit = run(["systemctl", "cat", service])
    if unit.returncode == 0:
        user_result = run(["systemctl", "show", service, "--property=User", "--value"])
        service_user = user_result.stdout.strip() if user_result.returncode == 0 else ""
        service_user = service_user or "root"
        for label, value in (("证书", tls.get("cert")), ("私钥", tls.get("key"))):
            if isinstance(value, str) and os.path.isfile(value):
                readable = run(["runuser", "-u", service_user, "--", "test", "-r", value])
                if readable.returncode:
                    fail(f"systemd 服务用户 {service_user} 无法读取 TLS {label}文件：{value}")
        print("[权限] 按 systemd 服务用户检查 TLS 文件读取权限：" + service_user)
    else:
        warn("尚未安装官方 systemd 服务，暂时无法核验服务用户的证书读取权限。")

for item in warnings:
    print("[警告] " + item)
for item in errors:
    print("[错误] " + item, file=sys.stderr)
if errors:
    sys.exit(1)
print("[成功] YAML、认证、TLS/ACME、监听端口及可执行的证书检查通过。")
print("[提示] 此检查不等同于 Hysteria 完整配置语义验证或服务启动测试。")
PY
}
config_validate() {
    ensure_yaml_dependency || return 1
    [[ -s "$HY2_CONFIG_FILE" ]] || { error '配置文件不存在或为空。'; return 1; }
    config_validate_file "$HY2_CONFIG_FILE"
}
config_show_summary() {
    ensure_yaml_dependency || return 1
    [[ -s "$HY2_CONFIG_FILE" ]] || { error '配置文件不存在或为空。'; return 1; }
    python3 - "$HY2_CONFIG_FILE" <<'PY'
import sys,yaml
with open(sys.argv[1],encoding="utf-8") as f: c=yaml.safe_load(f) or {}
a=c.get("auth") or {}; t=c.get("tls") or {}; m=c.get("acme") or {}
print("监听地址: "+str(c.get("listen",":443")))
print("认证类型: "+str(a.get("type","未配置")))
print("认证密码: "+("已设置（隐藏）" if a.get("password") else "未设置"))
if t:
 print("TLS 模式: 自有证书")
 print("证书: "+str(t.get("cert","")))
 print("私钥: "+str(t.get("key","")))
elif m:
 print("TLS 模式: ACME")
 print("域名: "+", ".join(m.get("domains",[])))
PY
}
config_create_wizard() {
    ensure_yaml_dependency || return 1
    local listen mode domain email cert key password tmp had_config=0
    if [[ -s "$HY2_CONFIG_FILE" ]]; then
        warn '检测到现有配置（可能是官方示例配置或已有自定义配置）。'
        config_show_summary || true
        confirm '继续创建新配置？现有 /etc/hysteria 目录将在替换前完整备份' || return 0
        had_config=1
    fi
    read -r -p '监听地址 [默认 :443]：' listen || return 1
    [[ -n "$listen" ]] || listen=":443"
    read -r -p 'TLS 模式（1 自有证书 / 2 ACME）[1]：' mode || return 1
    [[ -n "$mode" ]] || mode="1"
    case "$mode" in
      1)
        read -r -p '证书绝对路径：' cert || return 1
        read -r -p '私钥绝对路径：' key || return 1
        [[ "$cert" == /* && "$key" == /* ]] || { error '必须使用绝对路径。'; return 1; }
        ;;
      2)
        read -r -p '服务端域名：' domain || return 1
        read -r -p 'ACME 邮箱（可留空）：' email || return 1
        [[ -n "$domain" ]] || { error '域名不能为空。'; return 1; }
        ;;
      *) error '无效的 TLS 模式。'; return 1 ;;
    esac
    read -r -s -p '客户端认证密码：' password || return 1
    echo
    [[ -n "$password" ]] || { error '密码不能为空。'; return 1; }
    if [[ ! -d "$HY2_CONFIG_DIR" ]]; then install -d -m 755 "$HY2_CONFIG_DIR" || return 1; fi
    tmp="$(mktemp "$HY2_CONFIG_DIR/.config.yaml.XXXXXX")" || return 1
    if ! printf '%s\0' "$listen" "$mode" "$domain" "$email" "$cert" "$key" "$password" | python3 -c '
import json,sys
v=sys.stdin.buffer.read().decode().split(chr(0))
listen,mode,domain,email,cert,key,password=v[:7]
q=lambda x: json.dumps(x,ensure_ascii=False)
o=["listen: "+q(listen)]
if mode=="1":
 o += ["tls:","  cert: "+q(cert),"  key: "+q(key)]
else:
 o += ["acme:","  domains:","    - "+q(domain)]
 if email.strip(): o += ["  email: "+q(email)]
o += ["auth:","  type: password","  password: "+q(password)]
sys.stdout.write(chr(10).join(o)+chr(10))
' > "$tmp"; then
        rm -f "$tmp"; error '生成配置失败。'; return 1
    fi
    chmod 640 "$tmp"
    if ! config_validate_file "$tmp"; then
        rm -f "$tmp"; error '新配置验证失败，未写入正式配置。'; return 1
    fi
    if [[ "$had_config" -eq 1 ]]; then
        backup_hysteria_config || { rm -f "$tmp"; return 1; }
    fi
    if getent group hysteria >/dev/null 2>&1; then chown root:hysteria "$tmp"; else chown root:root "$tmp"; fi
    mv -f "$tmp" "$HY2_CONFIG_FILE" || { rm -f "$tmp"; error '原子替换失败。'; return 1; }
    chmod 640 "$HY2_CONFIG_FILE"
    success "配置已保存：$HY2_CONFIG_FILE"
}
config_edit_existing() {
    local field="$1" value tmp
    ensure_yaml_dependency || return 1
    [[ -s "$HY2_CONFIG_FILE" ]] || { error '配置文件不存在或为空。'; return 1; }

    case "$field" in
        listen)
            printf '当前监听地址：'
            python3 - "$HY2_CONFIG_FILE" <<'PY'
import sys,yaml
with open(sys.argv[1],encoding="utf-8") as f: c=yaml.safe_load(f) or {}
print(c.get("listen",":443"))
PY
            read -r -p '输入新的监听地址（例如 :443 或 :20000-50000）：' value || return 1
            [[ -n "$value" ]] || { error '监听地址不能为空。'; return 1; }
            ;;
        password)
            local auth_type
            auth_type="$(python3 - "$HY2_CONFIG_FILE" <<'PY'
import sys,yaml
with open(sys.argv[1],encoding="utf-8") as f: c=yaml.safe_load(f) or {}
a=c.get("auth") or {}
print(a.get("type",""))
PY
)" || return 1
            if [[ "$auth_type" != "password" ]]; then
                error "当前认证类型为 ${auth_type:-未配置}，快捷改密仅支持 auth.type=password；未修改配置。"
                return 1
            fi
            read -r -s -p '输入新的认证密码：' value || return 1
            printf '\n'
            [[ -n "$value" ]] || { error '密码不能为空。'; return 1; }
            ;;
        cert|key)
            local tls_mode
            tls_mode="$(python3 - "$HY2_CONFIG_FILE" <<'PY'
import sys,yaml
with open(sys.argv[1],encoding="utf-8") as f: c=yaml.safe_load(f) or {}
print("tls" if isinstance(c.get("tls"),dict) else "acme" if "acme" in c else "unknown")
PY
)" || return 1
            if [[ "$tls_mode" != "tls" ]]; then
                error '当前配置不是自有证书 TLS 模式（可能使用 ACME），不能修改该路径。'
                return 1
            fi
            if [[ "$field" == cert ]]; then
                read -r -p '输入新的证书绝对路径：' value || return 1
            else
                read -r -p '输入新的私钥绝对路径：' value || return 1
            fi
            [[ "$value" == /* ]] || { error '必须输入绝对路径。'; return 1; }
            ;;
        *) error '不支持的配置字段。'; return 1 ;;
    esac

    tmp="$(mktemp "$HY2_CONFIG_DIR/.config.yaml.edit.XXXXXX")" || {
        error '无法创建临时配置文件。'
        return 1
    }

    # PyYAML preserves unknown configuration keys and values, but normalizes
    # formatting and does not preserve comments.
    if ! H2M_EDIT_FIELD="$field" H2M_EDIT_VALUE="$value" python3 - "$HY2_CONFIG_FILE" "$tmp" <<'PY'
import os,sys,yaml
source,destination=sys.argv[1:3]
field=os.environ["H2M_EDIT_FIELD"]
value=os.environ["H2M_EDIT_VALUE"]
try:
    with open(source,encoding="utf-8") as stream:
        cfg=yaml.safe_load(stream)
    if not isinstance(cfg,dict):
        raise ValueError("配置顶层必须是 mapping")
    if field=="listen":
        cfg["listen"]=value
    elif field=="password":
        auth=cfg.get("auth")
        if not isinstance(auth,dict) or auth.get("type")!="password":
            raise ValueError("当前认证配置不是 password 类型")
        auth["password"]=value
    elif field in ("cert","key"):
        tls=cfg.get("tls")
        if not isinstance(tls,dict):
            raise ValueError("当前配置没有自有证书 TLS mapping")
        tls[field]=value
    else:
        raise ValueError("不支持的字段")
    with open(destination,"w",encoding="utf-8") as stream:
        yaml.safe_dump(cfg,stream,allow_unicode=True,sort_keys=False)
except Exception as exc:
    print("[错误] 生成临时配置失败: "+str(exc),file=sys.stderr)
    sys.exit(1)
PY
    then
        rm -f -- "$tmp"
        return 1
    fi

    if ! config_validate_file "$tmp"; then
        rm -f -- "$tmp"
        error '修改后的配置验证失败，原配置保持不变。'
        return 1
    fi

    chmod --reference="$HY2_CONFIG_FILE" "$tmp" || {
        rm -f -- "$tmp"
        error '无法保留原配置文件权限，未替换配置。'
        return 1
    }
    chown --reference="$HY2_CONFIG_FILE" "$tmp" || {
        rm -f -- "$tmp"
        error '无法保留原配置文件属主，未替换配置。'
        return 1
    }

    backup_hysteria_config || {
        rm -f -- "$tmp"
        error '备份失败，原配置保持不变。'
        return 1
    }

    if ! mv -f -- "$tmp" "$HY2_CONFIG_FILE"; then
        rm -f -- "$tmp"
        error '原子替换失败，原配置未主动删除。'
        return 1
    fi

    success "配置已保存：$HY2_CONFIG_FILE"
    warn 'PyYAML 会规范化 YAML 排版并移除注释；未修改的配置键和值会保留。'
    warn '配置保存成功不代表服务已应用新配置。'
    if confirm '现在重启 Hysteria 服务以应用新配置吗？'; then
        restart_hysteria_service
    else
        info '未重启服务；新配置将在下次服务启动/重启时应用。'
    fi
}

config_export() {
    require_command tar || return 1
    require_command python3 || return 1
    [[ -d "$HY2_CONFIG_DIR" && ! -L "$HY2_CONFIG_DIR" ]] || {
        error 'Hysteria 配置目录不存在或不是普通目录，无法导出。'
        return 1
    }

    local default_path destination parent base tmp
    default_path="/root/hysteria-config-$(date +%Y%m%d-%H%M%S).tar.gz"
    echo '导出内容：整个 /etc/hysteria 配置目录（包含其中的证书、私钥及其他文件）。'
    warn '导出文件可能包含认证密码和 TLS 私钥，请妥善保管，不要发送给他人。'
    warn '配置引用的 /etc/hysteria 目录以外文件（例如外部证书路径）不会被打包。'
    read -r -p "导出文件路径 [$default_path]： " destination || return 1
    destination="${destination:-$default_path}"

    [[ "$destination" == /* ]] || {
        error '请输入绝对路径。'
        return 1
    }
    parent="$(dirname -- "$destination")"
    base="$(basename -- "$destination")"
    [[ -d "$parent" && ! -L "$parent" ]] || {
        error '目标目录不存在或不是普通目录，请先创建目录。'
        return 1
    }
    [[ "$base" != "." && "$base" != ".." && -n "$base" ]] || {
        error '导出文件名无效。'
        return 1
    }
    [[ ! -e "$destination" && ! -L "$destination" ]] || {
        error '目标文件已存在，为避免覆盖已取消导出。'
        return 1
    }

    # The restore workflow intentionally rejects links and special files.
    # Refuse to create an archive that this manager cannot safely restore.
    if ! python3 - "$HY2_CONFIG_DIR" <<'PY'
import os, stat, sys
root = sys.argv[1]
for current, dirs, files in os.walk(root, followlinks=False):
    for name in dirs + files:
        path = os.path.join(current, name)
        mode = os.lstat(path).st_mode
        if not (stat.S_ISDIR(mode) or stat.S_ISREG(mode)):
            print("[错误] 配置目录包含符号链接或特殊文件：" + path, file=sys.stderr)
            sys.exit(1)
PY
    then
        error '配置目录含有符号链接或特殊文件。为确保导出的备份可由本管理器安全恢复，本次导出已取消。'
        return 1
    fi

    umask 077
    tmp="$(mktemp "$parent/.h2m-export.XXXXXX")" || {
        error '无法在目标目录创建临时文件。'
        return 1
    }
    if ! tar -czf "$tmp" -C /etc hysteria; then
        rm -f -- "$tmp"
        error '配置打包失败，未生成导出文件。'
        return 1
    fi
    chmod 600 "$tmp" || {
        rm -f -- "$tmp"
        error '无法设置导出文件权限。'
        return 1
    }
    if ! mv -n -- "$tmp" "$destination"; then
        rm -f -- "$tmp"
        error '导出文件保存失败。'
        return 1
    fi
    if [[ -e "$tmp" ]]; then
        rm -f -- "$tmp"
        error '目标文件可能已被其他进程创建，未覆盖该文件。'
        return 1
    fi
    success "配置已导出：$destination"
    info '导出文件权限为 600，仅 root 可读写。'
}

config_backup_list() {
    local -a archives=()
    local i archive
    if [[ ! -d "$H2M_BACKUP_DIR" ]]; then
        info '尚无配置备份目录。'
        return 0
    fi
    mapfile -t archives < <(find "$H2M_BACKUP_DIR" -maxdepth 1 -type f -name 'hysteria-config-*.tar.gz' -printf '%f\n' | sort -r)
    if [[ "${#archives[@]}" -eq 0 ]]; then
        info '尚无 Hysteria 配置备份。'
        return 0
    fi
    printf '%-4s %-42s %-12s %s\n' '序号' '备份文件' '大小' '修改时间'
    for i in "${!archives[@]}"; do
        archive="$H2M_BACKUP_DIR/${archives[$i]}"
        printf '%-4s %-42s %-12s %s\n' "$((i + 1))" "${archives[$i]}" "$(du -h "$archive" | cut -f1)" "$(date -r "$archive" '+%Y-%m-%d %H:%M:%S')"
    done
}


config_backup_cleanup() {
    local action choice count keep i record path total_bytes=0 size
    local -a entries=() paths=()
    if [[ -L "$H2M_BACKUP_DIR" ]]; then
        error '备份目录是符号链接，拒绝执行清理。'
        return 1
    fi
    if [[ ! -d "$H2M_BACKUP_DIR" ]]; then
        info '尚无配置备份目录。'
        return 0
    fi

    mapfile -d '' -t entries < <(
        find "$H2M_BACKUP_DIR" -maxdepth 1 -type f -name 'hysteria-config-*.tar.gz' -printf '%T@ %p\0' |
            sort -z -nr
    )
    for record in "${entries[@]}"; do
        paths+=("${record#* }")
    done
    count="${#paths[@]}"

    while true; do
        echo
        echo '========== 配置备份清理 =========='
        echo "配置备份数量：$count"
        for path in "${paths[@]}"; do
            size="$(stat -c '%s' -- "$path" 2>/dev/null || echo 0)"
            total_bytes=$((total_bytes + size))
        done
        printf '占用空间：%s（%s 字节）\n' "$(numfmt --to=iec-i --suffix=B "$total_bytes" 2>/dev/null || printf '%s 字节' "$total_bytes")" "$total_bytes"
        echo '1. 删除指定备份'
        echo '2. 按保留份数清理旧备份'
        echo '0. 返回'
        read -r -p '请选择：' action || return 0
        case "$action" in
            1)
                (( count > 0 )) || { info '没有可删除的配置备份。'; continue; }
                echo '可删除的备份（按修改时间从新到旧）：'
                for i in "${!paths[@]}"; do
                    printf '%2d) %s\n' "$((i + 1))" "${paths[$i]##*/}"
                done
                read -r -p '输入要删除的备份序号（0 取消）：' choice || return 1
                [[ "$choice" =~ ^[0-9]+$ ]] || { error '请输入有效序号。'; continue; }
                (( choice == 0 )) && continue
                (( choice >= 1 && choice <= count )) || { error '备份序号超出范围。'; continue; }
                path="${paths[$((choice - 1))]}"
                printf '即将删除：%s\n' "$path"
                confirm '确认永久删除该备份吗？' || { info '已取消。'; continue; }
                if [[ "$path" == "$H2M_BACKUP_DIR/"* && -f "$path" && ! -L "$path" && "${path##*/}" == hysteria-config-*.tar.gz ]]; then
                    if rm -f -- "$path"; then success '备份已删除。'; else error '删除失败。'; fi
                else
                    error '备份文件状态或路径已变化，拒绝删除。'
                fi
                ;;
            2)
                (( count > 1 )) || { info '当前备份不超过 1 份，无需清理。'; continue; }
                read -r -p '输入清理后保留的份数（至少 1）：' keep || return 1
                [[ "$keep" =~ ^[0-9]+$ ]] && (( keep >= 1 )) || { error '请输入大于或等于 1 的整数。'; continue; }
                if (( keep >= count )); then
                    info "当前共 $count 份，不超过保留数量 $keep，无需清理。"
                    continue
                fi
                echo
                echo "将保留最近 $keep 份："
                for ((i=0; i<keep; i++)); do
                    printf '  保留：%s\n' "${paths[$i]##*/}"
                done
                echo "将删除其余 $((count - keep)) 份："
                for ((i=keep; i<count; i++)); do
                    printf '  删除：%s\n' "${paths[$i]##*/}"
                done
                confirm '确认按以上清单清理旧备份吗？' || { info '已取消清理。'; continue; }
                local deleted=0 failed=0
                for ((i=keep; i<count; i++)); do
                    path="${paths[$i]}"
                    if [[ "$path" == "$H2M_BACKUP_DIR/"* && -f "$path" && ! -L "$path" && "${path##*/}" == hysteria-config-*.tar.gz ]]; then
                        if rm -f -- "$path"; then ((deleted+=1)); else ((failed+=1)); fi
                    else
                        ((failed+=1))
                        warn "文件状态或路径已变化，跳过：$path"
                    fi
                done
                success "清理完成：删除 $deleted 份，失败/跳过 $failed 份。"
                ;;
            0) return 0 ;;
            *) warn '无效选项。' ;;
        esac

        entries=()
        paths=()
        total_bytes=0
        mapfile -d '' -t entries < <(
            find "$H2M_BACKUP_DIR" -maxdepth 1 -type f -name 'hysteria-config-*.tar.gz' -printf '%T@ %p\0' |
                sort -z -nr
        )
        for record in "${entries[@]}"; do paths+=("${record#* }"); done
        count="${#paths[@]}"
    done
}

config_backup_restore() {
    local -a archives=()
    local choice archive stage rollback
    require_command tar || return 1
    ensure_yaml_dependency || return 1
    [[ -d "$H2M_BACKUP_DIR" ]] || { info '尚无配置备份。'; return 0; }
    mapfile -t archives < <(find "$H2M_BACKUP_DIR" -maxdepth 1 -type f -name 'hysteria-config-*.tar.gz' -printf '%f\n' | sort -r)
    if [[ "${#archives[@]}" -eq 0 ]]; then
        info '尚无 Hysteria 配置备份。'
        return 0
    fi

    echo '可用配置备份（最新的排在前面）：'
    local i
    for i in "${!archives[@]}"; do
        printf '%2d) %s  (%s)\n' "$((i + 1))" "${archives[$i]}" "$(date -r "$H2M_BACKUP_DIR/${archives[$i]}" '+%Y-%m-%d %H:%M:%S')"
    done
    read -r -p '输入要恢复的备份序号（0 取消）：' choice || return 1
    [[ "$choice" =~ ^[0-9]+$ ]] || { error '请输入有效序号。'; return 1; }
    (( choice == 0 )) && return 0
    (( choice >= 1 && choice <= ${#archives[@]} )) || { error '备份序号超出范围。'; return 1; }
    archive="$H2M_BACKUP_DIR/${archives[$((choice - 1))]}"

    if ! python3 - "$archive" <<'PY'
import sys, tarfile
path = sys.argv[1]
try:
    with tarfile.open(path, "r:gz") as tf:
        members = tf.getmembers()
        entries = {}
        found_config = False

        for member in members:
            raw_name = member.name
            if not raw_name or raw_name.startswith("/") or "\\" in raw_name or "\x00" in raw_name:
                raise ValueError("归档包含空路径、绝对路径或非法路径")

            name = raw_name[:-1] if raw_name.endswith("/") else raw_name
            parts = name.split("/")
            if (not name or any(part in ("", ".", "..") for part in parts)
                    or parts[0] != "hysteria"):
                raise ValueError("归档包含越界、非规范或非 hysteria 路径")

            if not (member.isdir() or member.isfile()):
                raise ValueError("归档包含符号链接、硬链接或特殊文件，出于安全考虑拒绝恢复")
            if name == "hysteria" and not member.isdir():
                raise ValueError("归档根路径 hysteria 必须是目录")

            kind = "dir" if member.isdir() else "file"
            if name in entries:
                raise ValueError("归档包含重复路径：" + name)
            entries[name] = kind

            if name == "hysteria/config.yaml":
                if kind != "file":
                    raise ValueError("hysteria/config.yaml 必须是普通文件")
                found_config = True

        if not found_config:
            raise ValueError("备份中缺少 hysteria/config.yaml")

        for name, kind in entries.items():
            parts = name.split("/")
            for index in range(1, len(parts)):
                parent = "/".join(parts[:index])
                if entries.get(parent) == "file":
                    raise ValueError("归档存在文件与子路径冲突：" + parent)
            if kind == "file":
                prefix = name + "/"
                if any(other.startswith(prefix) for other in entries):
                    raise ValueError("归档存在文件与子路径冲突：" + name)
except Exception as exc:
    print("[错误] 备份归档检查失败：" + str(exc), file=sys.stderr)
    sys.exit(1)
PY
    then
        error '备份未通过安全检查，未执行恢复。'
        return 1
    fi

    if [[ -L "$HY2_CONFIG_DIR" || ( -e "$HY2_CONFIG_DIR" && ! -d "$HY2_CONFIG_DIR" ) ]]; then
        error '当前 Hysteria 配置路径不是普通目录（可能是符号链接或特殊文件），为避免误操作已取消恢复。'
        return 1
    fi

    stage="$(mktemp -d /etc/.hysteria-restore.XXXXXX)" || return 1
    if ! tar -xzf "$archive" -C "$stage" --no-same-owner --no-same-permissions; then
        rm -rf -- "$stage"
        error '解压备份失败，当前配置未改变。'
        return 1
    fi

    if [[ ! -s "$stage/hysteria/config.yaml" ]] || ! config_validate_file "$stage/hysteria/config.yaml"; then
        rm -rf -- "$stage"
        error '备份中的配置文件验证失败，当前配置未改变。'
        return 1
    fi

    echo
    warn '恢复将用备份中的整个 /etc/hysteria 目录替换当前目录。'
    warn '备份中证书、私钥及其他文件也会一并恢复；请确认备份来源可信。'
    confirm '确认继续恢复吗？' || { rm -rf -- "$stage"; info '已取消恢复。'; return 0; }

    if [[ -d "$HY2_CONFIG_DIR" ]]; then
        backup_hysteria_config || { rm -rf -- "$stage"; error '恢复前备份当前配置失败，已取消恢复。'; return 1; }
    fi

    rollback="$(mktemp -d /etc/.hysteria-rollback.XXXXXX)" || {
        rm -rf -- "$stage"
        error '无法创建恢复回滚目录。'
        return 1
    }
    rmdir "$rollback" || { rm -rf -- "$stage"; return 1; }

    if [[ -e "$HY2_CONFIG_DIR" ]]; then
        mv -- "$HY2_CONFIG_DIR" "$rollback" || {
            rm -rf -- "$stage" "$rollback"
            error '无法暂存当前配置目录，未执行恢复。'
            return 1
        }
    fi
    if ! mv -- "$stage/hysteria" "$HY2_CONFIG_DIR"; then
        if [[ -d "$rollback" ]]; then mv -- "$rollback" "$HY2_CONFIG_DIR" || error '严重错误：自动回滚失败，请检查 /etc 下的 .hysteria-rollback 目录。'; fi
        rm -rf -- "$stage"
        error '恢复替换失败，已尝试回滚当前配置。'
        return 1
    fi
    rm -rf -- "$stage" "$rollback"
    success '配置目录已从备份恢复。'
    warn '恢复成功不代表服务已应用该配置。'
    if confirm '现在重启 Hysteria 服务以应用恢复的配置吗？'; then
        restart_hysteria_service
    else
        info '未重启服务；恢复的配置将在下次服务启动/重启时应用。'
    fi
}


migration_export() {
    require_command python3 || return 1
    require_command openssl || return 1
    ensure_yaml_dependency || return 1
    [[ -d "$HY2_CONFIG_DIR" && ! -L "$HY2_CONFIG_DIR" ]] || {
        error 'Hysteria 配置目录不存在或不是普通目录，无法创建迁移包。'
        return 1
    }
    [[ -s "$HY2_CONFIG_FILE" && ! -L "$HY2_CONFIG_FILE" ]] || {
        error '配置文件不存在、为空或为符号链接，无法创建迁移包。'
        return 1
    }

    local default_path destination parent base tmp
    default_path="/root/hysteria-migration-$(date +%Y%m%d-%H%M%S).tar.gz"
    echo '迁移内容：整个 /etc/hysteria 配置目录及其中配置引用的自签证书、私钥。'
    warn '首版只支持 /etc/hysteria 内的自签证书；不支持域名证书、ACME 或外部证书路径。'
    warn '迁移包包含认证凭据和 TLS 私钥，请妥善保管，不要发送给他人。'
    read -r -p "迁移包保存路径 [$default_path]： " destination || return 1
    destination="${destination:-$default_path}"

    [[ "$destination" == /* ]] || {
        error '请输入绝对路径。'
        return 1
    }
    parent="$(dirname -- "$destination")"
    base="$(basename -- "$destination")"
    [[ -d "$parent" && ! -L "$parent" ]] || {
        error '目标目录不存在或不是普通目录，请先创建目录。'
        return 1
    }
    [[ "$base" != "." && "$base" != ".." && -n "$base" ]] || {
        error '迁移包文件名无效。'
        return 1
    }
    [[ ! -e "$destination" && ! -L "$destination" ]] || {
        error '目标文件已存在，为避免覆盖已取消导出。'
        return 1
    }

    config_validate_file "$HY2_CONFIG_FILE" || {
        error '当前配置未通过验证，已取消迁移包生成。'
        return 1
    }

    umask 077
    tmp="$(mktemp "$parent/.h2m-migration.XXXXXX")" || {
        error '无法在目标目录创建临时文件。'
        return 1
    }
    if ! python3 - "$HY2_CONFIG_DIR" "$tmp" "$H2M_VERSION" <<'PY'
import datetime
import hashlib
import json
import os
import platform
import re
import stat
import subprocess
import sys
import tarfile
import yaml

root, archive_path, manager_version = sys.argv[1:4]
root = os.path.abspath(root)

def fail(message):
    raise ValueError(message)

def run(args):
    return subprocess.run(args, stdout=subprocess.PIPE, stderr=subprocess.PIPE,
                          text=True, check=False)

if not os.path.isdir(root) or os.path.islink(root):
    fail("配置目录必须是非符号链接普通目录")
config_path = os.path.join(root, "config.yaml")
if not os.path.isfile(config_path) or os.path.islink(config_path):
    fail("config.yaml 必须是普通文件")

with open(config_path, encoding="utf-8") as stream:
    config = yaml.safe_load(stream)
if not isinstance(config, dict):
    fail("config.yaml 顶层必须是 mapping")
if "acme" in config:
    fail("检测到 ACME 配置；首版迁移只支持自签 TLS 证书")
tls = config.get("tls")
if not isinstance(tls, dict):
    fail("未找到 tls mapping；迁移包只支持自签 TLS 证书")
cert_value, key_value = tls.get("cert"), tls.get("key")
if not isinstance(cert_value, str) or not cert_value or not isinstance(key_value, str) or not key_value:
    fail("tls.cert 和 tls.key 必须配置为非空绝对路径")

def checked_internal_file(value, label):
    if not os.path.isabs(value) or os.path.normpath(value) != value:
        fail(label + "路径必须是规范绝对路径：" + value)
    if os.path.commonpath((root, value)) != root or value == root:
        fail(label + "必须位于 /etc/hysteria 内：" + value)
    relative = os.path.relpath(value, root)
    current = root
    for component in relative.split(os.sep):
        if component in ("", ".", ".."):
            fail(label + "路径包含非法组件：" + value)
        current = os.path.join(current, component)
        mode = os.lstat(current).st_mode
        if stat.S_ISLNK(mode):
            fail(label + "路径经过符号链接：" + current)
    mode = os.lstat(value).st_mode
    if not stat.S_ISREG(mode):
        fail(label + "必须是普通文件：" + value)
    if os.stat(value).st_nlink != 1:
        fail(label + "不支持硬链接文件：" + value)
    return relative

cert_rel = checked_internal_file(cert_value, "TLS 证书")
key_rel = checked_internal_file(key_value, "TLS 私钥")
cert_path, key_path = os.path.join(root, cert_rel), os.path.join(root, key_rel)

cert_check = run(["openssl", "x509", "-in", cert_path, "-noout", "-checkend", "0"])
if cert_check.returncode:
    fail("证书无法解析或已经过期：" + cert_check.stderr.strip())
identity = run(["openssl", "x509", "-in", cert_path, "-noout", "-issuer", "-subject"])
if identity.returncode:
    fail("无法读取证书 issuer/subject")
issuer = next((x.split("=", 1)[1].strip() for x in identity.stdout.splitlines()
               if x.strip().startswith("issuer=")), None)
subject = next((x.split("=", 1)[1].strip() for x in identity.stdout.splitlines()
                if x.strip().startswith("subject=")), None)
if not issuer or not subject or issuer != subject:
    fail("证书不是 issuer 与 subject 相同的自签证书")
self_verify = run(["openssl", "verify", "-CAfile", cert_path, cert_path])
if self_verify.returncode:
    fail("OpenSSL 无法验证该证书为自签证书：" + self_verify.stderr.strip())
cert_pub = run(["openssl", "x509", "-in", cert_path, "-pubkey", "-noout"])
key_pub = run(["openssl", "pkey", "-in", key_path, "-pubout"])
if cert_pub.returncode or key_pub.returncode or cert_pub.stdout.strip() != key_pub.stdout.strip():
    fail("TLS 证书与私钥不匹配，或私钥无法读取")

entries = []
for current, dirs, files in os.walk(root, topdown=True, followlinks=False):
    dirs.sort()
    files.sort()
    for name in list(dirs):
        path = os.path.join(current, name)
        mode = os.lstat(path).st_mode
        if not stat.S_ISDIR(mode):
            fail("配置目录包含符号链接或特殊目录：" + path)
    for name in files:
        path = os.path.join(current, name)
        mode = os.lstat(path).st_mode
        if not stat.S_ISREG(mode):
            fail("配置目录包含符号链接或特殊文件：" + path)
        if os.stat(path).st_nlink != 1:
            fail("配置目录包含硬链接文件：" + path)

# The manifest covers every directory and regular file, so the archive can
# be checked independently before any future importer extracts its contents.
entries.append({"path": "hysteria", "type": "directory"})
for current, dirs, files in os.walk(root, topdown=True, followlinks=False):
    dirs.sort()
    files.sort()
    rel_dir = os.path.relpath(current, root)
    prefix = "hysteria" if rel_dir == "." else "hysteria/" + rel_dir.replace(os.sep, "/")
    for name in dirs:
        entries.append({"path": prefix + "/" + name, "type": "directory"})
    for name in files:
        path = os.path.join(current, name)
        rel = os.path.relpath(path, root).replace(os.sep, "/")
        digest = hashlib.sha256()
        size = 0
        with open(path, "rb") as stream:
            for chunk in iter(lambda: stream.read(1024 * 1024), b""):
                digest.update(chunk)
                size += len(chunk)
        entries.append({"path": "hysteria/" + rel, "type": "file",
                        "size": size, "sha256": digest.hexdigest()})
entries.sort(key=lambda item: item["path"])
manifest = {
    "format_version": 1,
    "created_at": datetime.datetime.now(datetime.timezone.utc).isoformat(),
    "manager_version": manager_version,
    "source_system": platform.platform(),
    "tls": {"mode": "self_signed", "certificate": cert_rel, "private_key": key_rel,
            "subject": subject},
    "entries": entries,
}
manifest_bytes = (json.dumps(manifest, ensure_ascii=False, sort_keys=True, indent=2) + "\n").encode()

def add_directory(tf, arcname, source):
    info = tarfile.TarInfo(arcname + "/")
    info.type = tarfile.DIRTYPE
    info.mode = 0o755
    info.uid = info.gid = 0
    info.uname = info.gname = ""
    info.mtime = 0
    tf.addfile(info)

def add_file(tf, arcname, source):
    st = os.stat(source, follow_symlinks=False)
    info = tarfile.TarInfo(arcname)
    info.type = tarfile.REGTYPE
    info.mode = stat.S_IMODE(st.st_mode) & 0o755
    info.uid = info.gid = 0
    info.uname = info.gname = ""
    info.mtime = 0
    info.size = st.st_size
    with open(source, "rb") as stream:
        tf.addfile(info, stream)

with tarfile.open(archive_path, "w:gz", format=tarfile.PAX_FORMAT) as tf:
    manifest_info = tarfile.TarInfo("manifest.json")
    manifest_info.mode = 0o600
    manifest_info.uid = manifest_info.gid = 0
    manifest_info.uname = manifest_info.gname = ""
    manifest_info.mtime = 0
    manifest_info.size = len(manifest_bytes)
    import io
    tf.addfile(manifest_info, io.BytesIO(manifest_bytes))
    add_directory(tf, "hysteria", root)
    for current, dirs, files in os.walk(root, topdown=True, followlinks=False):
        dirs.sort()
        files.sort()
        rel_dir = os.path.relpath(current, root)
        prefix = "hysteria" if rel_dir == "." else "hysteria/" + rel_dir.replace(os.sep, "/")
        for name in dirs:
            add_directory(tf, prefix + "/" + name, os.path.join(current, name))
        for name in files:
            add_file(tf, prefix + "/" + name, os.path.join(current, name))

# Re-open the finished archive and verify exact members and file digests.
expected = {item["path"]: item for item in entries}
seen = set()
with tarfile.open(archive_path, "r:gz") as tf:
    members = tf.getmembers()
    for member in members:
        name = member.name.rstrip("/") if member.isdir() else member.name
        if (not name or name.startswith("/") or "\\" in name
                or any(part in ("", ".", "..") for part in name.split("/"))):
            fail("生成的归档包含非法成员路径：" + repr(member.name))
        if name in seen:
            fail("生成的归档包含重复成员：" + name)
        seen.add(name)
        if name == "manifest.json":
            if not member.isfile():
                fail("manifest.json 不是普通文件")
            data = tf.extractfile(member).read()
            if data != manifest_bytes:
                fail("归档中的 manifest.json 校验失败")
            continue
        item = expected.get(name)
        if item is None:
            fail("归档出现 manifest 未声明的成员：" + name)
        if item["type"] == "directory":
            if not member.isdir():
                fail("归档成员类型不匹配：" + name)
        else:
            if not member.isfile():
                fail("归档成员类型不匹配：" + name)
            stream = tf.extractfile(member)
            digest = hashlib.sha256()
            size = 0
            for chunk in iter(lambda: stream.read(1024 * 1024), b""):
                digest.update(chunk)
                size += len(chunk)
            if size != item["size"] or digest.hexdigest() != item["sha256"]:
                fail("归档成员大小或 SHA-256 校验失败：" + name)
if seen != set(expected) | {"manifest.json"}:
    fail("归档成员清单与 manifest 不一致")
print("[成功] 自签证书、私钥匹配及迁移包成员/哈希校验通过")
print("[信息] 文件数量：" + str(sum(1 for x in entries if x["type"] == "file")))
print("[信息] 自签证书：" + cert_rel)
PY
    then
        rm -f -- "$tmp"
        error '迁移包生成或安全校验失败，未保存迁移包。'
        return 1
    fi
    chmod 600 "$tmp" || {
        rm -f -- "$tmp"
        error '无法设置迁移包权限。'
        return 1
    }
    if ! mv -n -- "$tmp" "$destination"; then
        rm -f -- "$tmp"
        error '迁移包保存失败。'
        return 1
    fi
    if [[ -e "$tmp" ]]; then
        rm -f -- "$tmp"
        error '目标文件可能已被其他进程创建，未覆盖该文件。'
        return 1
    fi
    success "跨服务器迁移包已创建：$destination"
    info '迁移包权限为 600；请通过安全方式传输，并在目标服务器导入前妥善保管。'
}

config_manager_menu() {
    while true; do
        echo
        echo '========== 配置管理 =========='
        echo '1. 验证配置'
        echo '2. 查看配置摘要（隐藏密码）'
        echo '3. 创建初始配置向导'
        echo '4. 修改监听地址/端口'
        echo '5. 修改认证密码（仅 password 类型）'
        echo '6. 修改 TLS 证书路径'
        echo '7. 修改 TLS 私钥路径'
        echo '8. 查看配置备份列表'
        echo '9. 从备份恢复配置'
        echo '10. 导出配置到指定路径'
        echo '11. 管理配置备份（统计/删除/清理）'
        echo '12. 创建跨服务器迁移包（仅自签证书）'
        echo '提示：编辑会保留未修改的配置项，但 YAML 注释和排版会被规范化。'
        echo '0. 返回'
        local choice
        read -r -p '请选择：' choice || return 0
        case "$choice" in
            1) config_validate; pause ;;
            2) config_show_summary; pause ;;
            3) config_create_wizard; pause ;;
            4) config_edit_existing listen; pause ;;
            5) config_edit_existing password; pause ;;
            6) config_edit_existing cert; pause ;;
            7) config_edit_existing key; pause ;;
            8) config_backup_list; pause ;;
            9) config_backup_restore; pause ;;
            10) config_export; pause ;;
            11) config_backup_cleanup; pause ;;
            12) migration_export; pause ;;
            0) return 0 ;;
            *) warn '无效选项。' ;;
        esac
    done
}

main() {
    require_root
    check_ubuntu_support
    require_command systemctl
    while true; do
        clear 2>/dev/null || true
        printf '%s\n' "========================================"
        printf '       Hysteria 2 管理器 v%s\n' "$H2M_VERSION"
        printf '%s\n' "========================================"
        printf '%s\n' "1. 安装 / 更新管理器（安装到系统）"
        printf '%s\n' "2. 从 GitHub 更新管理器"
        printf '%s\n' "3. 卸载管理器（不影响 Hysteria）"
        printf '%s\n' "----------------------------------------"
        printf '%s\n' "4. 安装 / 升级 Hysteria 2"
        printf '%s\n' "5. 卸载 Hysteria 2（保留配置）"
        printf '%s\n' "6. 启动服务"
        printf '%s\n' "7. 停止服务"
        printf '%s\n' "8. 重启服务"
        printf '%s\n' "9. 查看服务状态"
        printf '%s\n' "10. 查看最近日志"
        echo "11. 配置管理"
        printf '%s\n' "0. 退出"
        printf '%s' "请选择："
        local choice
        read -r choice || return 0
        case "$choice" in
            1) manager_install_or_update; pause ;;
            2) manager_upgrade_from_github; pause ;;
            3) manager_uninstall; pause ;;
            4) install_or_upgrade_hysteria; pause ;;
            5) uninstall_hysteria; pause ;;
            6) start_hysteria_service; pause ;;
            7) stop_hysteria_service; pause ;;
            8) restart_hysteria_service; pause ;;
            9) show_hysteria_status; pause ;;
            10) show_hysteria_logs; pause ;;
            11) config_manager_menu ;;
            0) return 0 ;;
            *) warn "无效选项"; pause ;;
        esac
    done
}
main "$@"
