#!/usr/bin/env bash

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
