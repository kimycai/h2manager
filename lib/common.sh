#!/usr/bin/env bash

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
    archive="$H2M_BACKUP_DIR/hysteria-config-$timestamp.tar.gz"

    if tar -czf "$archive" -C /etc hysteria; then
        chmod 600 "$archive"
        success "配置备份已保存：$archive"
    else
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
