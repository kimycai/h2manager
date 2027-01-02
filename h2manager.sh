#!/usr/bin/env bash
# Hysteria 2 Manager - single-file edition
set -Eeuo pipefail

readonly H2M_VERSION="2.0.0-rebuild"
readonly H2M_REPO="kimycai/h2manager"
readonly H2M_BRANCH="main"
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
    success "管理器更新完成，正在自动重新启动管理器以加载新版本……"
    exec "$H2M_INSTALL_PATH"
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
readonly H2M_TLS_CERT="/etc/hysteria/server.crt"
readonly H2M_TLS_KEY="/etc/hysteria/server.key"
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

cleanup_hysteria_systemd_residuals() {
    local wants_dir="/etc/systemd/system/multi-user.target.wants"
    local link target target_name removed=0 failed=0
    local -a links=()

    if [[ -d "$wants_dir" ]]; then
        shopt -s nullglob
        links=( "$wants_dir/hysteria-server.service" "$wants_dir"/hysteria-server@*.service )
        shopt -u nullglob

        for link in "${links[@]}"; do
            [[ -L "$link" ]] || continue
            target="$(readlink -- "$link")" || { warn "无法读取 systemd 残留链接：$link"; failed=1; continue; }
            target_name="${target##*/}"
            case "$target_name" in
                hysteria-server.service|hysteria-server@.service)
                    if rm -f -- "$link"; then
                        info "已清理 Hysteria systemd 启动链接：$link"
                        ((removed+=1))
                    else
                        error "无法清理 Hysteria systemd 启动链接：$link"
                        failed=1
                    fi
                    ;;
                *)
                    warn "发现名称匹配但目标不属于 Hysteria 官方单元的链接，保留不动：$link -> $target"
                    ;;
            esac
        done
    fi

    if ! systemctl daemon-reload; then
        error "systemd daemon-reload 执行失败。"
        failed=1
    fi

    if (( removed == 0 )); then
        info "未发现需要清理的 Hysteria 开机启动链接。"
    fi
    (( failed == 0 ))
}

check_hysteria_config() {
    [[ -s "$HY2_CONFIG_FILE" ]]
}
install_or_upgrade_hysteria() {
    require_command curl || return 1
    require_command bash || return 1
    require_command tar || return 1

    local action='首次安装'
    local was_installed=0 previous_enable_state=''
    if check_hysteria_installed; then
        was_installed=1
        action='升级 / 修复安装'
        previous_enable_state="$(systemctl is-enabled "$HY2_SERVICE" 2>/dev/null || true)"
        info "检测到现有版本：$("$HY2_BINARY" version 2>&1 | head -n 1 || true)"
        if ! backup_hysteria_config; then
            return 1
        fi
    fi

    printf '即将调用 Hysteria 官方安装器执行%s。\n' "$action"
    printf '%s\n' '说明：官方安装器负责二进制、运行用户和 systemd 服务文件。'
    printf '%s\n' '首次安装成功且配置文件存在时，管理器会启用开机自启动。'
    printf '%s\n' '升级时保留原有开机自启动状态。'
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
    if systemctl cat "$HY2_SERVICE" >/dev/null 2>&1 && check_hysteria_config; then
        if (( was_installed == 0 )); then
            if systemctl enable "$HY2_SERVICE" && systemctl is-enabled --quiet "$HY2_SERVICE"; then
                success '首次安装已启用 Hysteria 开机自启动。'
            else
                error 'Hysteria 已安装，但启用开机自启动失败；请检查 systemd。'
                return 1
            fi
        else
            case "$previous_enable_state" in
                enabled)
                    if systemctl enable "$HY2_SERVICE" >/dev/null && systemctl is-enabled --quiet "$HY2_SERVICE"; then
                        success '升级后保持原有开机自启动状态：enabled。'
                    else
                        error '升级后未能恢复原有 enabled 状态。'
                        return 1
                    fi
                    ;;
                disabled)
                    if systemctl disable "$HY2_SERVICE" >/dev/null 2>&1; then
                        info '升级后保持原有开机自启动状态：disabled。'
                    else
                        error '升级后未能恢复原有 disabled 状态。'
                        return 1
                    fi
                    ;;
                *) info "升级前开机自启动状态为 ${previous_enable_state:-未知}，未主动更改。" ;;
            esac
        fi
    elif ! systemctl cat "$HY2_SERVICE" >/dev/null 2>&1; then
        warn "未找到 systemd 服务单元 $HY2_SERVICE，跳过开机自启动设置。"
    else
        warn "配置文件不存在或为空（$HY2_CONFIG_FILE），跳过开机自启动设置。"
    fi

    if check_hysteria_config; then
        info '检测到现有配置。请在服务状态菜单确认服务是否正常。'
    else
        warn "尚无实际配置文件（$HY2_CONFIG_FILE）。首次安装不会自动启动服务，请先完成配置。"
    fi
}

uninstall_hysteria() {
    printf '%s\n' '官方卸载器将移除 Hysteria 二进制和官方 systemd 服务文件。'
    printf '%s\n' '官方默认保留 /etc/hysteria 配置目录；本管理器也不会主动删除它。'
    if ! confirm '确定卸载 Hysteria 2 吗？'; then
        info '已取消卸载。'
        return 0
    fi

    if ! backup_hysteria_config; then
        return 1
    fi

    local installer need_official=0
    if check_hysteria_installed \
        || systemctl cat "$HY2_SERVICE" >/dev/null 2>&1 \
        || systemctl cat 'hysteria-server@.service' >/dev/null 2>&1; then
        need_official=1
    fi

    if (( need_official )); then
        require_command curl || return 1
        require_command bash || return 1
        installer="$(mktemp)" || { error '无法创建临时卸载脚本文件。'; return 1; }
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
    else
        info '未发现 Hysteria 二进制或官方 systemd 单元，跳过官方卸载器，继续检查并清理上次卸载遗留。'
    fi

    if ! cleanup_hysteria_systemd_residuals; then
        error 'Hysteria 程序已卸载，但 systemd 残留清理未全部完成，请检查上方提示。'
        return 1
    fi

    success 'Hysteria 二进制、官方服务文件及开机启动残留已处理。'
    if [[ -d "$HY2_CONFIG_DIR" ]]; then
        info "配置目录仍予以保留：$HY2_CONFIG_DIR（卸载前备份已保存）。"
    fi
    if getent passwd hysteria >/dev/null 2>&1; then
        info '系统用户 hysteria 仍予以保留，避免误删其他文件或服务依赖的账户。'
        info '如确认不再需要，可在核对文件归属后手动执行：userdel -r hysteria'
    fi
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

service_autostart_status() {
    local state
    if ! systemctl cat "$HY2_SERVICE" >/dev/null 2>&1; then
        error "未找到官方服务单元：$HY2_SERVICE"
        return 1
    fi
    state="$(systemctl is-enabled "$HY2_SERVICE" 2>/dev/null || true)"
    printf 'Hysteria 服务：%s\n' "$HY2_SERVICE"
    case "$state" in
        enabled) success '开机自启动：已启用（enabled）' ;;
        disabled) warn '开机自启动：未启用（disabled）' ;;
        static) warn '开机自启动：static（服务单元未配置为可独立 enable）' ;;
        masked) error '开机自启动：masked（服务单元已屏蔽，不能直接启用）' ;;
        *) warn "开机自启动状态：${state:-未知}" ;;
    esac
    return 0
}

service_autostart_enable() {
    if ! systemctl cat "$HY2_SERVICE" >/dev/null 2>&1; then
        error "未找到官方服务单元：$HY2_SERVICE"
        return 1
    fi
    if ! check_hysteria_installed; then
        error '未检测到 Hysteria 可执行文件，不能启用开机自启动。'
        return 1
    fi
    if ! check_hysteria_config; then
        error "配置文件不存在或为空：$HY2_CONFIG_FILE；请先完成配置。"
        return 1
    fi
    local state
    state="$(systemctl is-enabled "$HY2_SERVICE" 2>/dev/null || true)"
    if [[ "$state" == enabled ]]; then
        success 'Hysteria 开机自启动已经启用，无需重复操作。'
        return 0
    fi
    if [[ "$state" == masked ]]; then
        error '服务当前为 masked 状态。为避免擅自解除屏蔽，请先检查 systemd 配置。'
        return 1
    fi
    if systemctl enable "$HY2_SERVICE" && systemctl is-enabled --quiet "$HY2_SERVICE"; then
        success '已启用 Hysteria 开机自启动。'
        info '此操作只设置开机启动，不会立即启动或重启当前服务。'
    else
        error '启用开机自启动失败，请检查 systemctl 输出和服务单元。'
        return 1
    fi
}

service_autostart_disable() {
    if ! systemctl cat "$HY2_SERVICE" >/dev/null 2>&1; then
        error "未找到官方服务单元：$HY2_SERVICE"
        return 1
    fi
    local state
    state="$(systemctl is-enabled "$HY2_SERVICE" 2>/dev/null || true)"
    if [[ "$state" == disabled ]]; then
        info 'Hysteria 开机自启动已经关闭，无需重复操作。'
        return 0
    fi
    if ! confirm '确定关闭 Hysteria 开机自启动吗？'; then
        info '已取消。'
        return 0
    fi
    if systemctl disable "$HY2_SERVICE" && [[ "$(systemctl is-enabled "$HY2_SERVICE" 2>/dev/null || true)" == disabled ]]; then
        success '已关闭 Hysteria 开机自启动。'
        info '当前运行中的服务不会因此停止。'
    else
        error '关闭开机自启动失败，请检查 systemctl 输出。'
        return 1
    fi
}

service_autostart_menu() {
    while true; do
        echo
        echo '========== Hysteria 开机自启动管理 =========='
        service_autostart_status || true
        echo
        echo '1. 启用开机自启动'
        echo '2. 关闭开机自启动'
        echo '0. 返回'
        local choice
        read -r -p '请选择：' choice || return 0
        case "$choice" in
            1) service_autostart_enable || warn '启用操作未完成；管理器保持运行。'; pause ;;
            2) service_autostart_disable || warn '关闭操作未完成；管理器保持运行。'; pause ;;
            0) return 0 ;;
            *) warn '无效选项。' ;;
        esac
    done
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

# TLS: this manager only supports explicitly configured self-signed certificates.
tls = cfg.get("tls")
if "acme" in cfg:
    fail("当前管理器只支持自签 TLS 证书，不支持 ACME/Let's Encrypt。")
if not isinstance(tls, dict):
    fail("必须配置 tls mapping；当前版本只支持自签 TLS 证书。")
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
                    warn("证书没有 subjectAltName；客户端需使用 insecure 或 pinSHA256。")
            identity = run(["openssl", "x509", "-in", cert, "-noout", "-issuer", "-subject"])
            identity_lines = [line.split("=", 1)[1].strip() for line in identity.stdout.splitlines()
                              if "=" in line]
            if identity.returncode or len(identity_lines) < 2 or identity_lines[0] != identity_lines[1]:
                fail("TLS 证书不是可确认的自签证书。")
            else:
                verified = run(["openssl", "verify", "-CAfile", cert, cert])
                if verified.returncode:
                    fail("TLS 自签证书验证失败：" + verified.stderr.strip())
                else:
                    print("[证书] 自签证书验证通过。")
            cert_pub = run(["openssl", "x509", "-in", cert, "-pubkey", "-noout"])
            key_pub = run(["openssl", "pkey", "-in", key, "-pubout"])
            if cert_pub.returncode or key_pub.returncode:
                fail("无法读取证书或私钥公钥；请检查文件格式及私钥口令。")
            elif cert_pub.stdout.strip() != key_pub.stdout.strip():
                fail("证书与私钥不匹配。")
            else:
                print("[证书] 证书与私钥公钥匹配。")
        else:
            warn("系统未安装 openssl，跳过证书、自签属性及公私钥匹配检查。")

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
tls_generate_self_signed() {
    require_command openssl || return 1
    local san="$1" cert_tmp key_tmp
    local -a openssl_args=(
        req -x509 -newkey rsa:2048 -sha256 -nodes -days 3650
        -subj "/CN=Hysteria 2 Server"
    )

    if [[ -e "$H2M_TLS_CERT" || -L "$H2M_TLS_CERT" || -e "$H2M_TLS_KEY" || -L "$H2M_TLS_KEY" ]]; then
        error "默认自签证书文件已存在，拒绝覆盖：$H2M_TLS_CERT 或 $H2M_TLS_KEY"
        error '如需更换证书，请先备份并手动处理现有文件。'
        return 1
    fi

    if [[ -n "$san" ]]; then
        if ! python3 - "$san" <<'PY'
import ipaddress,sys
try:
    ipaddress.ip_address(sys.argv[1])
except ValueError:
    print("[错误] SAN 只接受服务器公网 IP 地址；域名证书申请不在当前支持范围内。", file=sys.stderr)
    sys.exit(1)
PY
        then
            return 1
        fi
        openssl_args+=(-addext "subjectAltName=IP:$san")
    fi

    cert_tmp="$(mktemp "$HY2_CONFIG_DIR/.server.crt.XXXXXX")" || return 1
    key_tmp="$(mktemp "$HY2_CONFIG_DIR/.server.key.XXXXXX")" || {
        rm -f -- "$cert_tmp"
        return 1
    }

    if ! openssl "${openssl_args[@]}" -keyout "$key_tmp" -out "$cert_tmp"; then
        rm -f -- "$cert_tmp" "$key_tmp"
        error '自签证书生成失败。'
        return 1
    fi
    chmod 644 "$cert_tmp" || { rm -f -- "$cert_tmp" "$key_tmp"; return 1; }
    chmod 600 "$key_tmp" || { rm -f -- "$cert_tmp" "$key_tmp"; return 1; }
    chown root:root "$cert_tmp" "$key_tmp" || { rm -f -- "$cert_tmp" "$key_tmp"; return 1; }

    if ! openssl verify -CAfile "$cert_tmp" "$cert_tmp" >/dev/null 2>&1; then
        rm -f -- "$cert_tmp" "$key_tmp"
        error '生成的证书未通过自签验证。'
        return 1
    fi
    local cert_pub key_pub
    cert_pub="$(openssl x509 -in "$cert_tmp" -pubkey -noout)" || { rm -f -- "$cert_tmp" "$key_tmp"; return 1; }
    key_pub="$(openssl pkey -in "$key_tmp" -pubout)" || { rm -f -- "$cert_tmp" "$key_tmp"; return 1; }
    [[ "$cert_pub" == "$key_pub" ]] || {
        rm -f -- "$cert_tmp" "$key_tmp"
        error '生成的证书与私钥不匹配。'
        return 1
    }

    if getent group hysteria >/dev/null 2>&1; then
        chown root:hysteria "$key_tmp" || { rm -f -- "$cert_tmp" "$key_tmp"; return 1; }
        chmod 640 "$key_tmp" || { rm -f -- "$cert_tmp" "$key_tmp"; return 1; }
    fi

    if ! mv -- "$cert_tmp" "$H2M_TLS_CERT"; then
        rm -f -- "$cert_tmp" "$key_tmp"
        error '保存自签证书失败。'
        return 1
    fi
    if ! mv -- "$key_tmp" "$H2M_TLS_KEY"; then
        rm -f -- "$H2M_TLS_CERT" "$key_tmp"
        error '保存自签私钥失败，已清理未完成的证书文件。'
        return 1
    fi

    success '已生成 10 年有效期的 RSA 2048 位自签证书。'
    info "证书：$H2M_TLS_CERT"
    info "私钥：$H2M_TLS_KEY"
    info "SHA-256 指纹：$(openssl x509 -in "$H2M_TLS_CERT" -noout -fingerprint -sha256 | cut -d= -f2)"
    if [[ -n "$san" ]]; then info "证书 IP SAN：$san"; else warn '未设置 IP SAN；客户端需使用 insecure 或证书指纹 pinSHA256 信任证书。'; fi
}

tls_show_info() {
    require_command openssl || return 1
    if [[ ! -f "$H2M_TLS_CERT" || -L "$H2M_TLS_CERT" ]]; then
        error "未找到默认自签证书，或证书路径不是普通文件：$H2M_TLS_CERT"
        return 1
    fi
    if [[ ! -f "$H2M_TLS_KEY" || -L "$H2M_TLS_KEY" ]]; then
        error "未找到默认私钥，或私钥路径不是普通文件：$H2M_TLS_KEY"
        return 1
    fi

    echo '========== 自签 TLS 证书信息 =========='
    openssl x509 -in "$H2M_TLS_CERT" -noout -subject -issuer -serial -dates || return 1
    echo
    openssl x509 -in "$H2M_TLS_CERT" -noout -ext subjectAltName 2>/dev/null || true
    echo
    info "证书文件：$H2M_TLS_CERT"
    info "私钥文件：$H2M_TLS_KEY"
    info "证书 SHA-256 指纹（可用于客户端 tls.pinSHA256）："
    openssl x509 -in "$H2M_TLS_CERT" -noout -fingerprint -sha256 || return 1
    local cert_pub key_pub
    cert_pub="$(openssl x509 -in "$H2M_TLS_CERT" -pubkey -noout)" || return 1
    key_pub="$(openssl pkey -in "$H2M_TLS_KEY" -pubout 2>/dev/null)" || {
        error '无法读取私钥，可能格式错误或私钥带有口令。'
        return 1
    }
    if [[ "$cert_pub" != "$key_pub" ]]; then
        error '证书与私钥不匹配。'
        return 1
    fi
    success '证书与私钥匹配。'
}

tls_regenerate_self_signed() {
    require_root
    require_command openssl || return 1
    require_command python3 || return 1
    [[ -s "$HY2_CONFIG_FILE" ]] || { error '当前没有有效配置，无法安全更换证书。'; return 1; }
    [[ -d "$HY2_CONFIG_DIR" && ! -L "$HY2_CONFIG_DIR" ]] || {
        error 'Hysteria 配置目录不存在或是符号链接。'
        return 1
    }

    if [[ -L "$H2M_TLS_CERT" || -L "$H2M_TLS_KEY" ]]; then
        error '证书或私钥是符号链接，拒绝自动替换。'
        return 1
    fi
    if [[ -e "$H2M_TLS_CERT" && ! -f "$H2M_TLS_CERT" ]] || [[ -e "$H2M_TLS_KEY" && ! -f "$H2M_TLS_KEY" ]]; then
        error '证书或私钥路径不是普通文件，拒绝自动替换。'
        return 1
    fi

    if ! python3 - "$HY2_CONFIG_FILE" "$H2M_TLS_CERT" "$H2M_TLS_KEY" <<'PY'
import sys,yaml
try:
    with open(sys.argv[1],encoding="utf-8") as f: cfg=yaml.safe_load(f)
    tls=cfg.get("tls") if isinstance(cfg,dict) else None
    if not isinstance(tls,dict) or tls.get("cert") != sys.argv[2] or tls.get("key") != sys.argv[3]:
        raise ValueError("当前配置引用的证书/私钥不是管理器默认路径，不能自动更换。")
except Exception as e:
    print("[错误] "+str(e),file=sys.stderr);sys.exit(1)
PY
    then
        return 1
    fi

    local san cert_tmp key_tmp old_cert old_key
    read -r -p '服务器公网 IPv4/IPv6 地址（写入新证书 IP SAN，可留空）：' san || return 1
    if [[ -n "$san" ]]; then
        python3 - "$san" <<'PY' || return 1
import ipaddress,sys
try: ipaddress.ip_address(sys.argv[1])
except ValueError:
    print("[错误] 请输入有效 IP 地址；当前不支持域名证书。",file=sys.stderr);sys.exit(1)
PY
    fi
    warn '重新生成会改变证书指纹，客户端使用 pinSHA256 时必须同步更新。'
    confirm '确认备份当前配置并重新生成自签证书吗？' || return 0

    cert_tmp="$(mktemp "$HY2_CONFIG_DIR/.server.crt.new.XXXXXX")" || return 1
    key_tmp="$(mktemp "$HY2_CONFIG_DIR/.server.key.new.XXXXXX")" || { rm -f -- "$cert_tmp"; return 1; }
    old_cert="$(mktemp "$HY2_CONFIG_DIR/.server.crt.old.XXXXXX")" || { rm -f -- "$cert_tmp" "$key_tmp"; return 1; }
    old_key="$(mktemp "$HY2_CONFIG_DIR/.server.key.old.XXXXXX")" || { rm -f -- "$cert_tmp" "$key_tmp" "$old_cert"; return 1; }
    rm -f -- "$old_cert" "$old_key"

    local -a args=(req -x509 -newkey rsa:2048 -sha256 -nodes -days 3650 -subj "/CN=Hysteria 2 Server")
    [[ -z "$san" ]] || args+=(-addext "subjectAltName=IP:$san")
    if ! openssl "${args[@]}" -keyout "$key_tmp" -out "$cert_tmp"; then
        rm -f -- "$cert_tmp" "$key_tmp" "$old_cert" "$old_key"
        error '新证书生成失败，现有证书未改变。'
        return 1
    fi
    chmod 644 "$cert_tmp" || { rm -f -- "$cert_tmp" "$key_tmp" "$old_cert" "$old_key"; return 1; }
    chmod 600 "$key_tmp" || { rm -f -- "$cert_tmp" "$key_tmp" "$old_cert" "$old_key"; return 1; }
    chown root:root "$cert_tmp" "$key_tmp" || { rm -f -- "$cert_tmp" "$key_tmp" "$old_cert" "$old_key"; return 1; }
    if ! openssl verify -CAfile "$cert_tmp" "$cert_tmp" >/dev/null 2>&1 ||
       [[ "$(openssl x509 -in "$cert_tmp" -pubkey -noout)" != "$(openssl pkey -in "$key_tmp" -pubout 2>/dev/null)" ]]; then
        rm -f -- "$cert_tmp" "$key_tmp" "$old_cert" "$old_key"
        error '新证书校验失败，现有证书未改变。'
        return 1
    fi
    if getent group hysteria >/dev/null 2>&1; then
        chown root:hysteria "$key_tmp" && chmod 640 "$key_tmp" || {
            rm -f -- "$cert_tmp" "$key_tmp" "$old_cert" "$old_key"; return 1;
        }
    fi

    if ! backup_hysteria_config; then
        rm -f -- "$cert_tmp" "$key_tmp" "$old_cert" "$old_key"
        return 1
    fi
    local had_cert=0 had_key=0
    if [[ -e "$H2M_TLS_CERT" ]]; then mv -- "$H2M_TLS_CERT" "$old_cert" || {
        rm -f -- "$cert_tmp" "$key_tmp" "$old_cert" "$old_key"; return 1;
    }; had_cert=1; fi
    if [[ -e "$H2M_TLS_KEY" ]]; then mv -- "$H2M_TLS_KEY" "$old_key" || {
        [[ "$had_cert" -eq 0 ]] || mv -- "$old_cert" "$H2M_TLS_CERT"
        rm -f -- "$cert_tmp" "$key_tmp" "$old_cert" "$old_key"; return 1;
    }; had_key=1; fi

    if ! mv -- "$cert_tmp" "$H2M_TLS_CERT" || ! mv -- "$key_tmp" "$H2M_TLS_KEY"; then
        rm -f -- "$H2M_TLS_CERT" "$H2M_TLS_KEY"
        [[ "$had_cert" -eq 0 ]] || mv -- "$old_cert" "$H2M_TLS_CERT"
        [[ "$had_key" -eq 0 ]] || mv -- "$old_key" "$H2M_TLS_KEY"
        rm -f -- "$cert_tmp" "$key_tmp" "$old_cert" "$old_key"
        error '新证书安装失败，已尝试恢复旧证书。'
        return 1
    fi
    rm -f -- "$old_cert" "$old_key"
    success '自签证书已重新生成。'
    info '证书文件路径保持不变，服务通常会在后续 TLS 握手时读取新证书；请按需重启服务。'
    tls_show_info
}

tls_manager_menu() {
    while true; do
        echo
        echo '========== TLS 自签证书管理 =========='
        echo '1. 查看证书信息和 SHA-256 指纹'
        echo '2. 重新生成自签证书'
        echo '0. 返回'
        local choice
        read -r -p '请选择：' choice || return 0
        case "$choice" in
            1) tls_show_info; pause ;;
            2) tls_regenerate_self_signed; pause ;;
            0) return 0 ;;
            *) warn '无效选项。' ;;
        esac
    done
}

config_create_wizard() {
    ensure_yaml_dependency || return 1
    require_command openssl || return 1
    local listen san password tmp had_config=0
    if [[ -s "$HY2_CONFIG_FILE" ]]; then
        warn '检测到现有配置（可能是官方示例配置或已有自定义配置）。'
        config_show_summary || true
        confirm '继续创建新配置？现有 /etc/hysteria 目录将在替换前完整备份' || return 0
        had_config=1
    fi
    read -r -p '监听地址 [默认 :443]：' listen || return 1
    [[ -n "$listen" ]] || listen=":443"
    read -r -p '服务器公网 IPv4/IPv6 地址（用于证书 IP SAN，可留空）：' san || return 1
    read -r -s -p '客户端认证密码（直接回车自动生成 16 位随机密码）：' password || return 1
    echo
    if [[ -z "$password" ]]; then
        password="$(python3 - <<'PY'
import secrets
import string
alphabet = string.ascii_letters + string.digits
print("".join(secrets.choice(alphabet) for _ in range(16)))
PY
)" || { error '随机密码生成失败。'; return 1; }
        [[ "$password" =~ ^[A-Za-z0-9]{16}$ ]] || { error '随机密码格式校验失败。'; return 1; }
        info '已自动生成 16 位随机认证密码，请妥善保存：'
        printf '客户端认证密码：%s\\n' "$password"
    else
        info '已使用手动输入的客户端认证密码。'
    fi
    if [[ ! -d "$HY2_CONFIG_DIR" ]]; then install -d -m 755 "$HY2_CONFIG_DIR" || return 1; fi

    if ! tls_generate_self_signed "$san"; then
        return 1
    fi

    tmp="$(mktemp "$HY2_CONFIG_DIR/.config.yaml.XXXXXX")" || {
        rm -f -- "$H2M_TLS_CERT" "$H2M_TLS_KEY"
        return 1
    }
    if ! python3 - "$listen" "$H2M_TLS_CERT" "$H2M_TLS_KEY" "$password" > "$tmp" <<'PY'
import json,sys
listen,cert,key,password=sys.argv[1:5]
q=lambda value: json.dumps(value,ensure_ascii=False)
lines=[
    "listen: "+q(listen),
    "tls:",
    "  cert: "+q(cert),
    "  key: "+q(key),
    "auth:",
    "  type: password",
    "  password: "+q(password),
]
sys.stdout.write("\n".join(lines)+"\n")
PY
    then
        rm -f -- "$tmp" "$H2M_TLS_CERT" "$H2M_TLS_KEY"
        error '生成配置失败。'
        return 1
    fi
    chmod 640 "$tmp"
    if ! config_validate_file "$tmp"; then
        rm -f -- "$tmp" "$H2M_TLS_CERT" "$H2M_TLS_KEY"
        error '新配置验证失败，未写入正式配置；本次生成的证书已清理。'
        return 1
    fi
    if [[ "$had_config" -eq 1 ]]; then
        backup_hysteria_config || {
            rm -f -- "$tmp" "$H2M_TLS_CERT" "$H2M_TLS_KEY"
            return 1
        }
    fi
    if getent group hysteria >/dev/null 2>&1; then chown root:hysteria "$tmp"; else chown root:root "$tmp"; fi
    if ! mv -f -- "$tmp" "$HY2_CONFIG_FILE"; then
        rm -f -- "$tmp" "$H2M_TLS_CERT" "$H2M_TLS_KEY"
        error '原子替换失败；本次生成的证书已清理。'
        return 1
    fi
    chmod 640 "$HY2_CONFIG_FILE"
    success "配置已保存：$HY2_CONFIG_FILE"
    info 'TLS 仅使用本向导生成的自签证书；客户端需配置 insecure 或 pinSHA256。'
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



client_link_generate() {
    ensure_yaml_dependency || return 1
    require_command openssl || return 1
    [[ -s "$HY2_CONFIG_FILE" ]] || {
        error '配置文件不存在或为空，请先完成服务器配置。'
        return 1
    }

    local server_address display_name
    echo '客户端连接地址应填写客户端实际能够访问的公网 IP 或域名。'
    echo '注意：此地址不等同于证书 SAN；本功能不会申请或管理域名证书。'
    read -r -p '服务器公网 IP/域名：' server_address || return 1
    [[ -n "$server_address" ]] || { error '连接地址不能为空。'; return 1; }
    read -r -p '客户端节点名称 [Hysteria-2]：' display_name || return 1
    display_name="${display_name:-Hysteria-2}"

    echo
    warn '生成的链接包含认证密码，等同于登录凭据。请勿公开分享或发送给不可信人员。'
    python3 - "$HY2_CONFIG_FILE" "$server_address" "$display_name" <<'PY'
import ipaddress
import os
import re
import subprocess
import sys
from urllib.parse import quote, urlencode
import yaml

config_path, address, name = sys.argv[1:4]

def fail(message):
    print("[错误] " + message, file=sys.stderr)
    raise SystemExit(1)

def run(args):
    return subprocess.run(args, text=True, stdout=subprocess.PIPE,
                          stderr=subprocess.PIPE, check=False)

try:
    with open(config_path, encoding="utf-8") as stream:
        cfg = yaml.safe_load(stream)
except Exception as exc:
    fail("读取 YAML 配置失败：" + str(exc))

if not isinstance(cfg, dict):
    fail("配置顶层必须是 mapping。")

auth = cfg.get("auth")
if not isinstance(auth, dict) or auth.get("type") != "password":
    fail("当前仅支持 auth.type=password 的客户端链接生成方式。")
password = auth.get("password")
if not isinstance(password, str) or not password:
    fail("配置中没有有效的 password 认证密码。")

listen = cfg.get("listen", ":443")
if not isinstance(listen, str) or not listen.strip():
    fail("listen 配置无效。")
listen = listen.strip()
if listen.startswith("realm://"):
    fail("当前不支持 Hysteria Realms 监听模式的链接生成。")

if listen.startswith("["):
    match = re.fullmatch(r"\[([^\]]+)\]:(\d+)", listen)
    if not match:
        fail("无法识别 IPv6 listen 格式，要求形如 [::]:443。")
    try:
        ipaddress.IPv6Address(match.group(1))
    except ValueError:
        fail("listen 中的 IPv6 地址无效。")
    port_text = match.group(2)
else:
    if ":" in listen:
        bind_host, separator, port_text = listen.rpartition(":")
        if not separator or ":" in bind_host:
            fail("IPv6 listen 地址必须使用方括号，例如 [::]:443。")
    else:
        port_text = listen

if not port_text.isdigit():
    fail("当前只支持单个固定监听端口，不支持端口范围或端口跳跃。")
port = int(port_text)
if not 1 <= port <= 65535:
    fail("listen 端口必须在 1–65535 范围内。")

try:
    parsed_ip = ipaddress.ip_address(address)
    host = parsed_ip.compressed
    hostport = f"[{host}]:{port}" if parsed_ip.version == 6 else f"{host}:{port}"
except ValueError:
    raw_host = address.rstrip(".")
    try:
        host = raw_host.encode("idna").decode("ascii").lower()
    except UnicodeError:
        fail("服务器域名格式无效。")
    if len(host) > 253 or not host:
        fail("服务器域名长度无效。")
    labels = host.split(".")
    if any(not label or len(label) > 63 or
           not re.fullmatch(r"[a-z0-9](?:[a-z0-9-]*[a-z0-9])?", label)
           for label in labels):
        fail("服务器地址不是有效的 IP 或域名。")
    hostport = f"{host}:{port}"

tls = cfg.get("tls")
if not isinstance(tls, dict):
    fail("配置中没有自有 TLS 证书；当前仅支持自签 TLS。")
cert = tls.get("cert")
key = tls.get("key")
if not isinstance(cert, str) or not os.path.isabs(cert):
    fail("TLS cert 必须是有效的绝对路径。")
if not isinstance(key, str) or not os.path.isabs(key):
    fail("TLS key 必须是有效的绝对路径。")
for label, path in (("证书", cert), ("私钥", key)):
    if os.path.islink(path) or not os.path.isfile(path):
        fail(f"TLS {label}不是普通文件，或文件不存在：{path}")

check = run(["openssl", "x509", "-in", cert, "-noout", "-checkend", "0"])
if check.returncode:
    fail("TLS 证书已过期或无法读取。")
identity = run(["openssl", "x509", "-in", cert, "-noout", "-issuer", "-subject"])
identity_lines = [line.split("=", 1)[1].strip()
                  for line in identity.stdout.splitlines() if "=" in line]
if identity.returncode or len(identity_lines) < 2 or identity_lines[0] != identity_lines[1]:
    fail("证书不是可确认的自签证书。")
verified = run(["openssl", "verify", "-CAfile", cert, cert])
if verified.returncode:
    fail("自签证书验证失败：" + verified.stderr.strip())
cert_pub = run(["openssl", "x509", "-in", cert, "-pubkey", "-noout"])
key_pub = run(["openssl", "pkey", "-in", key, "-pubout"])
if cert_pub.returncode or key_pub.returncode or cert_pub.stdout.strip() != key_pub.stdout.strip():
    fail("TLS 证书与私钥不匹配，或私钥无法读取。")

fingerprint_result = run(["openssl", "x509", "-in", cert, "-noout", "-fingerprint", "-sha256"])
if fingerprint_result.returncode or "=" not in fingerprint_result.stdout:
    fail("无法读取证书 SHA-256 指纹。")
fingerprint = fingerprint_result.stdout.strip().split("=", 1)[1].replace(":", "").upper()
if not re.fullmatch(r"[0-9A-F]{64}", fingerprint):
    fail("证书 SHA-256 指纹格式异常。")
fingerprint = ":".join(fingerprint[i:i+2] for i in range(0, 64, 2))

query = urlencode(
    [("insecure", "1"), ("pinSHA256", fingerprint)],
    quote_via=quote,
    safe="",
)
uri = f"hysteria2://{quote(password, safe='')}@{hostport}/?{query}#{quote(name, safe='')}"
print()
print("========== Hysteria 2 客户端链接 ==========")
print(uri)
print()
print("服务器地址：" + host)
print("UDP 端口：" + str(port))
print("TLS 信任：insecure=1 + pinSHA256（证书指纹固定）")
print("SHA-256 指纹：" + fingerprint)
print("提示：重新生成服务器证书后，必须重新生成并更新客户端链接。")
PY
}


readonly H2M_FIREWALL_STATE_DIR="/var/lib/h2manager"
readonly H2M_FIREWALL_STATE_FILE="/var/lib/h2manager/firewall-managed.rules"

firewall_get_configured_port() {
    ensure_yaml_dependency || return 1
    [[ -s "$HY2_CONFIG_FILE" ]] || { error 'Hysteria 配置不存在。'; return 1; }
    python3 - "$HY2_CONFIG_FILE" <<'PY'
import re,sys,yaml
try:
    with open(sys.argv[1],encoding="utf-8") as f: cfg=yaml.safe_load(f)
    listen=cfg.get("listen",":443") if isinstance(cfg,dict) else None
    if not isinstance(listen,str) or not listen.strip(): raise ValueError("listen 配置无效")
    listen=listen.strip()
    if listen.startswith("realm://"): raise ValueError("Realms 模式不支持本地 UDP 端口规则管理")
    if listen.startswith("["):
        m=re.fullmatch(r"\[[^\]]+\]:(\d+)",listen)
        if not m: raise ValueError("无法识别 IPv6 listen 地址")
        p=m.group(1)
    elif ":" in listen:
        host,sep,p=listen.rpartition(":")
        if not sep or ":" in host: raise ValueError("IPv6 listen 必须使用方括号")
    else: p=listen
    if not p.isdigit(): raise ValueError("当前只支持单个固定 UDP 端口，不支持端口范围")
    port=int(p)
    if not 1<=port<=65535: raise ValueError("UDP 端口必须在 1–65535 范围内")
    print(port)
except Exception as e:
    print("[错误] "+str(e),file=sys.stderr); sys.exit(1)
PY
}

firewall_detect() {
    local found=0
    echo '========== 防火墙环境检测 =========='
    if command -v ufw >/dev/null 2>&1; then
        found=1; echo '[检测到] UFW'; ufw status verbose 2>&1 | sed 's/^/  /' || true
    fi
    if command -v firewall-cmd >/dev/null 2>&1; then
        found=1; echo '[检测到] firewalld'
        firewall-cmd --state 2>&1 | sed 's/^/  状态：/'
        firewall-cmd --get-default-zone 2>&1 | sed 's/^/  默认区域：/'
    fi
    if command -v nft >/dev/null 2>&1; then
        found=1; echo '[检测到] nftables 命令'
        nft list ruleset 2>/dev/null | head -n 35 | sed 's/^/  /' || true
    fi
    if command -v iptables >/dev/null 2>&1; then
        found=1; echo '[检测到] iptables 命令'
        iptables -S 2>/dev/null | head -n 25 | sed 's/^/  /' || true
    fi
    (( found )) || warn '未检测到 UFW、firewalld、nftables 或 iptables 命令。'
    info '自动修改仅支持 UFW 和 firewalld；nftables/iptables 目前只检测展示。'
}

firewall_state_prepare() {
    local dir_meta file_meta
    [[ ! -L "$H2M_FIREWALL_STATE_DIR" ]] || { error '防火墙状态目录是符号链接。'; return 1; }
    [[ ! -e "$H2M_FIREWALL_STATE_DIR" || -d "$H2M_FIREWALL_STATE_DIR" ]] || { error '防火墙状态目录不是目录。'; return 1; }
    install -d -o root -g root -m 700 "$H2M_FIREWALL_STATE_DIR" || return 1
    [[ -d "$H2M_FIREWALL_STATE_DIR" && ! -L "$H2M_FIREWALL_STATE_DIR" ]] || return 1
    dir_meta="$(stat -c '%u' "$H2M_FIREWALL_STATE_DIR" 2>/dev/null)" || return 1
    [[ "$dir_meta" == "0" ]] || { error '防火墙状态目录必须由 root 所有。'; return 1; }
    chmod 700 "$H2M_FIREWALL_STATE_DIR" || return 1
    if [[ -L "$H2M_FIREWALL_STATE_FILE" ]] || { [[ -e "$H2M_FIREWALL_STATE_FILE" ]] && [[ ! -f "$H2M_FIREWALL_STATE_FILE" ]]; }; then
        error '防火墙状态路径不是普通文件或是符号链接。'; return 1
    fi
    [[ -e "$H2M_FIREWALL_STATE_FILE" ]] || (umask 077; : > "$H2M_FIREWALL_STATE_FILE") || return 1
    file_meta="$(stat -c '%u:%h' "$H2M_FIREWALL_STATE_FILE" 2>/dev/null)" || return 1
    [[ "$file_meta" == "0:1" ]] || { error '防火墙状态文件必须由 root 所有且硬链接数为 1。'; return 1; }
    chmod 600 "$H2M_FIREWALL_STATE_FILE" || return 1
}
firewall_state_has() { grep -Fqx -- "$1" "$H2M_FIREWALL_STATE_FILE"; }
firewall_state_add() {
    local entry="$1" tmp
    firewall_state_has "$entry" && return 0
    tmp="$(mktemp "$H2M_FIREWALL_STATE_FILE.XXXXXX")" || return 1
    if ! cat -- "$H2M_FIREWALL_STATE_FILE" > "$tmp" || ! printf '%s\n' "$entry" >> "$tmp"; then rm -f -- "$tmp"; return 1; fi
    chmod 600 "$tmp" && chown root:root "$tmp" && mv -f -- "$tmp" "$H2M_FIREWALL_STATE_FILE"
}
firewall_state_remove() {
    local entry="$1" tmp
    tmp="$(mktemp "$H2M_FIREWALL_STATE_FILE.XXXXXX")" || return 1
    if ! awk -v target="$entry" '$0 != target' "$H2M_FIREWALL_STATE_FILE" > "$tmp"; then rm -f -- "$tmp"; return 1; fi
    chmod 600 "$tmp" && chown root:root "$tmp" && mv -f -- "$tmp" "$H2M_FIREWALL_STATE_FILE"
}
firewall_show_managed() {
    firewall_state_prepare || return 1
    echo '========== 管理器记录的防火墙规则 =========='
    if [[ -s "$H2M_FIREWALL_STATE_FILE" ]]; then cat -- "$H2M_FIREWALL_STATE_FILE"; else info '没有由管理器记录的防火墙规则。'; fi
}

firewall_ufw_managed_numbers() {
    local port="$1"
    ufw status numbered 2>/dev/null | awk -v target="$port/udp" '
        /^\[[[:space:]]*[0-9]+\]/ {
            prefix=$0
            sub(/\].*$/, "]", prefix)
            number=prefix
            gsub(/[^0-9]/, "", number)
            rest=$0
            sub(/^\[[[:space:]]*[0-9]+\][[:space:]]*/, "", rest)
            if ((index(rest, target " ALLOW IN ") == 1 || index(rest, target " (v6) ALLOW IN ") == 1) &&
                rest ~ /# h2manager-managed$/) print number
        }
    '
}

firewall_ufw_add() {
    local port="$1" entry="ufw|$1" status
    local -a managed_numbers=()
    firewall_state_prepare || return 1
    status="$(ufw status 2>&1)" || { error '无法读取 UFW 状态。'; return 1; }
    if grep -Eq "^[[:space:]]*$port/udp([[:space:]]+\\(v6\\))?[[:space:]]+ALLOW([[:space:]]|$)" <<< "$status"; then
        info "UFW 已存在 UDP $port 放行规则，不重复添加，也不认领该规则。"; return 0
    fi
    confirm "确认通过 UFW 放行 UDP $port 吗？" || return 0
    ufw allow "$port/udp" comment 'h2manager-managed' || { error 'UFW 添加规则失败。'; return 1; }
    mapfile -t managed_numbers < <(firewall_ufw_managed_numbers "$port")
    if (( ${#managed_numbers[@]} < 1 )); then
        error '规则已添加，但无法定位带管理器标记的规则；未记录所有权，请检查 ufw status numbered。'; return 1
    fi
    if firewall_state_add "$entry"; then success "已添加并记录 UFW UDP $port 规则。"; return 0; fi
    error '规则已添加，但所有权记录失败，尝试回滚。'
    mapfile -t managed_numbers < <(firewall_ufw_managed_numbers "$port")
    local idx
    for (( idx=${#managed_numbers[@]}-1; idx>=0; idx-- )); do
        if ! ufw --force delete "${managed_numbers[idx]}"; then
            error '自动回滚未能删除全部 UFW 规则，请检查编号规则并手动清理。'
            return 1
        fi
    done
    warn '已回滚本次添加的 UFW 规则。'
    return 1
}

firewall_ufw_remove() {
    local port="$1" entry="ufw|$1" idx
    local -a managed_numbers=()
    firewall_state_prepare || return 1
    firewall_state_has "$entry" || { warn '没有该 UFW 规则的所有权记录，拒绝删除。'; return 1; }
    mapfile -t managed_numbers < <(firewall_ufw_managed_numbers "$port")
    if (( ${#managed_numbers[@]} == 0 )); then
        warn '未发现带管理器标记的规则，清理过期所有权记录。'
        firewall_state_remove "$entry" || { error '清理过期记录失败。'; return 1; }
        return 0
    fi
    confirm "确认删除管理器标记的 UFW UDP $port 规则吗？" || return 0
    for (( idx=${#managed_numbers[@]}-1; idx>=0; idx-- )); do
        if ! ufw --force delete "${managed_numbers[idx]}"; then
            error 'UFW 删除失败，保留所有权记录，请检查规则编号。'; return 1
        fi
    done
    [[ -z "$(firewall_ufw_managed_numbers "$port")" ]] || { error '仍存在管理器标记规则，保留所有权记录。'; return 1; }
    firewall_state_remove "$entry" && success "已删除 UFW UDP $port 管理器规则。" ||
        { error '规则已删除，但所有权记录清理失败。'; return 1; }
}

firewall_firewalld_add() {
    local port="$1" zone entry
    firewall_state_prepare || return 1
    [[ "$(firewall-cmd --state 2>/dev/null)" == running ]] || { error 'firewalld 未运行。'; return 1; }
    zone="$(firewall-cmd --get-default-zone 2>/dev/null)" || return 1
    [[ "$zone" =~ ^[A-Za-z0-9_.-]+$ && "$zone" != -* ]] || { error 'firewalld 区域名称无效。'; return 1; }
    entry="firewalld|$zone|$port"
    if firewall-cmd --permanent --zone="$zone" --query-port="$port/udp" >/dev/null 2>&1; then
        info "区域 $zone 已有永久 UDP $port 规则，不重复添加，也不认领。"; return 0
    fi
    confirm "确认在 firewalld 区域 $zone 永久放行 UDP $port 吗？" || return 0
    firewall-cmd --permanent --zone="$zone" --add-port="$port/udp" || { error 'firewalld 添加失败。'; return 1; }
    if ! firewall-cmd --reload; then
        error 'firewalld reload 失败，尝试回滚永久规则。'
        if firewall-cmd --permanent --zone="$zone" --remove-port="$port/udp" && firewall-cmd --reload; then
            warn '已回滚本次 firewalld 规则。'
        else error "回滚失败，请检查区域 $zone 的 UDP $port。"; fi
        return 1
    fi
    if firewall_state_add "$entry"; then success "已在区域 $zone 放行并记录 UDP $port。"; return 0; fi
    error '规则已生效但所有权记录失败，尝试回滚。'
    if firewall-cmd --permanent --zone="$zone" --remove-port="$port/udp" && firewall-cmd --reload; then
        warn '已回滚本次 firewalld 规则。'
    else error "自动回滚失败，请检查区域 $zone 的 UDP $port。"; fi
    return 1
}

firewall_firewalld_remove() {
    local port="$1" entry zone
    local -a entries=()
    firewall_state_prepare || return 1
    mapfile -t entries < <(awk -F'|' -v p="$port" '$1=="firewalld" && $3==p {print $0}' "$H2M_FIREWALL_STATE_FILE")
    if (( ${#entries[@]} == 0 )); then
        warn '没有该 UDP 端口的 firewalld 所有权记录，拒绝删除。'; return 1
    fi
    [[ "$(firewall-cmd --state 2>/dev/null)" == running ]] || { error 'firewalld 未运行，无法安全删除规则。'; return 1; }
    for entry in "${entries[@]}"; do
        zone="$(printf '%s\n' "$entry" | awk -F'|' '{print $2}')"
        [[ "$zone" =~ ^[A-Za-z0-9_.-]+$ && "$zone" != -* ]] || { error "状态记录中的 zone 无效：$zone"; return 1; }
        if ! firewall-cmd --permanent --zone="$zone" --query-port="$port/udp" >/dev/null 2>&1; then
            warn "原始区域 $zone 已不存在 UDP $port 永久规则，清理过期记录。"
            firewall_state_remove "$entry" || { error '清理过期记录失败。'; return 1; }
            continue
        fi
        confirm "确认从原始区域 $zone 删除管理器记录的 UDP $port 规则吗？" || continue
        firewall-cmd --permanent --zone="$zone" --remove-port="$port/udp" || { error "无法从区域 $zone 删除规则。"; return 1; }
        if ! firewall-cmd --reload; then
            error 'firewalld reload 失败，尝试恢复刚删除的规则。'
            if firewall-cmd --permanent --zone="$zone" --add-port="$port/udp" && firewall-cmd --reload; then
                warn "已恢复区域 $zone 的 UDP $port 规则。"
            else error "恢复失败，请立即检查区域 $zone 的 UDP $port。"; fi
            return 1
        fi
        if firewall_state_remove "$entry"; then success "已从原始区域 $zone 删除 UDP $port 管理器规则。"
        else error '规则已删除，但所有权记录清理失败；再次执行可清理过期记录。'; return 1; fi
    done
}

firewall_apply() {
    local action="$1" port
    require_root
    port="$(firewall_get_configured_port)" || return 1
    info "当前 Hysteria 配置监听 UDP 端口：$port"
    if command -v ufw >/dev/null 2>&1 && ufw status 2>/dev/null | grep -q '^Status: active'; then
        if [[ "$action" == add ]]; then firewall_ufw_add "$port"; else firewall_ufw_remove "$port"; fi
        return $?
    fi
    if command -v firewall-cmd >/dev/null 2>&1 && [[ "$(firewall-cmd --state 2>/dev/null)" == running ]]; then
        if [[ "$action" == add ]]; then firewall_firewalld_add "$port"; else firewall_firewalld_remove "$port"; fi
        return $?
    fi
    error '未发现正在运行且受支持的 UFW/firewalld，本次不执行任何变更。'
    info 'nftables/iptables 目前只提供只读检测。'; return 1
}
firewall_manager_menu() {
    while true; do
        echo; echo '========== 防火墙管理 =========='
        echo '1. 检测防火墙及查看状态'
        echo '2. 放行 Hysteria 当前 UDP 监听端口'
        echo '3. 删除管理器创建的 UDP 放行规则'
        echo '4. 查看管理器记录的规则'
        echo '0. 返回'
        local choice
        read -r -p '请选择：' choice || return 0
        case "$choice" in
            1) firewall_detect; pause ;;
            2) firewall_apply add; pause ;;
            3) firewall_apply remove; pause ;;
            4) firewall_show_managed; pause ;;
            0) return 0 ;;
            *) warn '无效选项。' ;;
        esac
    done
}


system_diagnose() {
    local ok=0 warn_count=0 fail_count=0 state='' port='' fw_active=0
    echo
    echo '========== Hysteria 2 综合诊断 =========='
    echo '只读检查：不会修改配置、证书、防火墙、服务状态或 Oracle Cloud 云端规则。'

    if [[ -r /etc/os-release ]]; then
        . /etc/os-release
        info "系统：$(grep '^PRETTY_NAME=' /etc/os-release | cut -d= -f2- | tr -d '"')；架构：$(uname -m)"
        if [[ "$ID" == ubuntu && ( "$VERSION_ID" == 22.04 || "$VERSION_ID" == 24.04 ) ]]; then
            success '系统版本符合支持范围。'; ((ok+=1))
        else warn '系统不在首要支持范围（Ubuntu 22.04/24.04）。'; ((warn_count+=1)); fi
    else error '无法读取系统版本。'; ((fail_count+=1)); fi

    for cmd in python3 openssl systemctl ss; do
        if command -v "$cmd" >/dev/null 2>&1; then success "依赖可用：$cmd"; ((ok+=1))
        else warn "缺少命令：$cmd"; ((warn_count+=1)); fi
    done

    if [[ -x "$HY2_BINARY" ]]; then
        info "Hysteria：$("$HY2_BINARY" version 2>&1 | head -n 1 || true)"
        success 'Hysteria 二进制存在。'; ((ok+=1))
    else error "未找到 $HY2_BINARY"; ((fail_count+=1)); fi

    if systemctl cat "$HY2_SERVICE" >/dev/null 2>&1; then
        state="$(systemctl show "$HY2_SERVICE" --property=ActiveState --value 2>/dev/null || true)"
        info "服务状态：$state；开机启动：$(systemctl is-enabled "$HY2_SERVICE" 2>/dev/null || true)"
        if [[ "$state" == active ]]; then success 'Hysteria 服务正在运行。'; ((ok+=1))
        else error "Hysteria 服务未运行（$state）。"; ((fail_count+=1)); fi
    else error "未找到服务单元：$HY2_SERVICE"; ((fail_count+=1)); fi

    if [[ -s "$HY2_CONFIG_FILE" ]]; then
        success '配置文件存在。'; ((ok+=1))
        if command -v python3 >/dev/null 2>&1 && python3 -c 'import yaml' >/dev/null 2>&1; then
            echo '--- 复用现有配置验证器（不会安装依赖）---'
            if config_validate_file "$HY2_CONFIG_FILE"; then ((ok+=1))
            else error '配置验证失败。'; ((fail_count+=1)); fi
            port="$(python3 - "$HY2_CONFIG_FILE" <<'PY'
import re,sys,yaml
try:
 c=yaml.safe_load(open(sys.argv[1],encoding="utf-8")) or {}
 v=c.get("listen",":443")
 if isinstance(v,str) and v.startswith("realm://"): print("REALM")
 else:
  m=re.fullmatch(r"([0-9]+)(?:-([0-9]+))?",v.rsplit(":",1)[-1])
  if not m: print("UNKNOWN")
  elif int(m.group(1)) != int(m.group(2) or m.group(1)): print("RANGE")
  elif 1 <= int(m.group(1)) <= 65535: print("PORT:"+m.group(1))
  else: print("UNKNOWN")
except Exception: print("UNKNOWN")
PY
)"
        else warn '缺少 Python3/PyYAML，跳过配置验证；本诊断不会安装依赖。'; ((warn_count+=1)); fi
    else error "配置文件缺失或为空：$HY2_CONFIG_FILE"; ((fail_count+=1)); fi

    if [[ "$port" == PORT:* ]]; then
        port="$(printf '%s' "$port" | sed 's/^PORT://')"
        info "配置监听 UDP 端口：$port"
        if command -v ss >/dev/null 2>&1 && ss -H -lunp 2>/dev/null | awk -v p="$port" '$5 ~ (":" p "$") {f=1} END {exit !f}'; then
            success "本机发现 UDP $port 监听。"; ((ok+=1))
        elif [[ "$state" == active ]]; then error "服务 active，但未发现 UDP $port 监听。"; ((fail_count+=1))
        else warn "未发现 UDP $port 监听。"; ((warn_count+=1)); fi

        if command -v ufw >/dev/null 2>&1; then
            local ufw_status
            ufw_status="$(ufw status 2>&1 || true)"
            if grep -q '^Status: active' <<< "$ufw_status"; then
                fw_active=1
                if grep -Eq "^[[:space:]]*$port/udp[[:space:]]+ALLOW([[:space:]]|$)" <<< "$ufw_status"; then
                    success "UFW 已放行 UDP $port。"; ((ok+=1))
                else warn "UFW active，但未发现 UDP $port ALLOW 规则。"; ((warn_count+=1)); fi
            else info 'UFW 未启用。'; fi
        fi

        if command -v firewall-cmd >/dev/null 2>&1 && [[ "$(firewall-cmd --state 2>/dev/null || true)" == running ]]; then
            fw_active=1
            local zone
            zone="$(firewall-cmd --get-default-zone 2>/dev/null || true)"
            if [[ -n "$zone" ]] && firewall-cmd --zone="$zone" --query-port="$port/udp" >/dev/null 2>&1; then
                success "firewalld 区域 $zone 已放行 UDP $port。"; ((ok+=1))
            else warn "firewalld 运行中，但未确认放行 UDP $port。"; ((warn_count+=1)); fi
        fi
        if (( ! fw_active )); then
            warn '未确认 UFW/firewalld 的有效放行规则；nftables/iptables 暂不自动判定。'
            ((warn_count+=1))
        fi
    elif [[ "$port" == RANGE ]]; then warn 'listen 为端口范围，跳过单端口监听和防火墙判断。'; ((warn_count+=1))
    elif [[ "$port" == REALM ]]; then warn '当前为 Hysteria Realms 模式，跳过普通 UDP 监听判断。'; ((warn_count+=1))
    elif [[ -n "$port" ]]; then warn '无法识别 listen 端口，跳过网络检查。'; ((warn_count+=1)); fi

    echo
    echo '--- Oracle Cloud 云端网络规则（必须人工核对）---'
    if [[ "$port" == PORT:* || "$port" =~ ^[0-9]+$ ]]; then
        info "请在实例子网 Security List 或绑定 VNIC 的 NSG 中确认入站 UDP $port 已放行。"
    else info '请按 Hysteria 实际 listen 配置，在 Security List 或 NSG 中核对 UDP 入站规则。'; fi
    info '同时检查来源 CIDR、子网路由表及 Internet Gateway。'
    warn 'VPS 内部无法证明 Oracle Cloud Security Lists/NSG 的实际生效状态，云端规则未验证。'
    ((warn_count+=1))

    echo
    printf '诊断汇总：通过 %d 项，警告 %d 项，失败 %d 项\n' "$ok" "$warn_count" "$fail_count"
    if (( fail_count > 0 )); then error '发现失败项，请优先处理。'; return 1
    elif (( warn_count > 0 )); then warn '存在需人工核对项目，尤其是 Oracle Cloud 云端规则。'; return 0
    else success '所有自动检查项目均通过。'; return 0; fi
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
        echo '12. 自签 TLS 证书管理'
        echo '13. 生成客户端连接链接（hysteria2://）'
        echo '提示：编辑会保留未修改的配置项，但 YAML 注释和排版会被规范化。'
        echo '0. 返回'
        local choice
        read -r -p '请选择：' choice || return 0
        case "$choice" in
            1) config_validate || warn '配置验证未通过；管理器保持运行，请根据上方信息处理。'; pause ;;
            2) config_show_summary || warn '查看配置摘要失败；管理器保持运行。'; pause ;;
            3) config_create_wizard || warn '初始配置向导未完成；管理器保持运行。'; pause ;;
            4) config_edit_existing listen || warn '监听地址/端口修改失败；管理器保持运行。'; pause ;;
            5) config_edit_existing password || warn '认证密码修改失败；管理器保持运行。'; pause ;;
            6) config_edit_existing cert || warn 'TLS 证书路径修改失败；管理器保持运行。'; pause ;;
            7) config_edit_existing key || warn 'TLS 私钥路径修改失败；管理器保持运行。'; pause ;;
            8) config_backup_list || warn '读取配置备份列表失败；管理器保持运行。'; pause ;;
            9) config_backup_restore || warn '配置恢复未完成；管理器保持运行。'; pause ;;
            10) config_export || warn '配置导出失败；管理器保持运行。'; pause ;;
            11) config_backup_cleanup || warn '配置备份管理操作未完成；管理器保持运行。'; pause ;;
            12) tls_manager_menu || warn 'TLS 管理操作未完成；管理器保持运行。' ;;
            13) client_link_generate || warn '客户端连接链接生成失败；管理器保持运行。'; pause ;;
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
        echo "12. 防火墙管理"
        echo "13. 综合诊断（只读检查）"
        echo "14. Hysteria 开机自启动管理"
        printf '%s\n' "0. 退出"
        printf '%s' "请选择："
        local choice
        read -r choice || return 0
        case "$choice" in
            1) manager_install_or_update; pause ;;
            2) manager_upgrade_from_github; pause ;;
            3) manager_uninstall; pause ;;
            4) install_or_upgrade_hysteria; pause ;;
            5) uninstall_hysteria || warn 'Hysteria 卸载流程未完全完成；管理器保持运行。'; pause ;;
            6) start_hysteria_service; pause ;;
            7) stop_hysteria_service; pause ;;
            8) restart_hysteria_service; pause ;;
            9) show_hysteria_status; pause ;;
            10) show_hysteria_logs; pause ;;
            11) config_manager_menu ;;
            12) firewall_manager_menu ;;
            13) system_diagnose; pause ;;
            14) service_autostart_menu ;;
            0) return 0 ;;
            *) warn "无效选项"; pause ;;
        esac
    done
}
main "$@"
