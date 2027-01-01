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
            0) return 0 ;;
            *) warn "无效选项"; pause ;;
        esac
    done
}
main "$@"
