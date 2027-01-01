#!/usr/bin/env bash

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
    if systemctl stop "$HY2_SERVICE" && ! systemctl is-active --quiet "$HY2_SERVICE"; then
        success 'Hysteria 服务已停止。开机自启动设置未改变。'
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
