#!/usr/bin/env bash
# hysteria-manager.sh
# description: official Hysteria 2 installation, uninstallation, and configuration wizard
#可管理版本
# Colors
RED='\033[0;31m'
GREEN='\033[0;32m'
YELLOW='\033[1;33m'
CYAN='\033[0;36m'
NC='\033[0m'

# Check root
if [ "$(id -u)" -ne 0 ]; then
  printf "${RED}Please run as root${NC}\n"
  exit 1
fi

show_menu() {
    clear
    printf "${CYAN}=================================${NC}\n"
    printf "${CYAN}       Hysteria 2 管理脚本        ${NC}\n"
    printf "${CYAN}=================================${NC}\n"
    printf "1. 安装 Hysteria 2\n"
    printf "2. 卸载 Hysteria 2\n"
    printf "3. 配置 Hysteria 2 (向导)\n"
    printf "4. 启动服务\n"
    printf "5. 停止服务\n"
    printf "6. 重启服务\n"
    printf "7. 查看状态\n"
    printf "8. 查看证书\n"
    printf "9. 生成客户端链接\n"
    printf "10. 配置防火墙\n"
    printf "11. 保存防火墙规则（netfilter-persistent）\n"
    printf "0. 退出\n"
    printf "${CYAN}=================================${NC}\n"
    printf "请输入选择: "
    read -r choice
    case $choice in
        1) install_hysteria ;;
        2) uninstall_hysteria ;;
        3) configure_hysteria ;;
        4) start_hysteria_service ;;
        5) stop_hysteria_service ;;
        6) restart_hysteria_service ;;
        7) systemctl status hysteria-server ;;
        8) view_certificate ;;
        9) generate_client_link ;;
        10) configure_firewall ;;
        11) save_firewall_rules ;;
        0) exit 0 ;;
        *) printf "${RED}无效选项${NC}\n"; sleep 1 ;;
    esac
}

# 创建 systemd 服务文件
create_systemd_service() {
    # systemd unit 由 Hysteria 官方安装器维护；管理器不得覆盖。
    systemctl cat hysteria-server.service >/dev/null 2>&1
}

service_pause() { read -r -p "按回车键返回菜单..."; }

start_hysteria_service() {
    if create_systemd_service && systemctl start hysteria-server.service && systemctl is-active --quiet hysteria-server.service; then
        printf "${GREEN}服务已启动并通过 active 状态检查。${NC}\n"
    else
        printf "${RED}服务启动失败或未进入 active 状态。${NC}\n"
        systemctl --no-pager --full status hysteria-server.service 2>&1 | tail -n 25
    fi
    service_pause
}

stop_hysteria_service() {
    if create_systemd_service && systemctl stop hysteria-server.service && ! systemctl is-active --quiet hysteria-server.service; then
        printf "${GREEN}服务已停止并通过状态检查。${NC}\n"
    else
        printf "${RED}服务停止失败或仍处于 active 状态。${NC}\n"
        systemctl --no-pager --full status hysteria-server.service 2>&1 | tail -n 25
    fi
    service_pause
}

restart_hysteria_service() {
    if create_systemd_service && systemctl restart hysteria-server.service && systemctl is-active --quiet hysteria-server.service; then
        printf "${GREEN}服务已重启并通过 active 状态检查。${NC}\n"
    else
        printf "${RED}服务重启失败或未进入 active 状态。${NC}\n"
        systemctl --no-pager --full status hysteria-server.service 2>&1 | tail -n 25
    fi
    service_pause
}

# 安装 Hysteria 2 服务器
install_hysteria() {
    local installer
    printf "${GREEN}开始通过官方安装器安装/升级 Hysteria 2...${NC}\n"
    installer=$(mktemp) || return 1
    if ! curl -fsSL https://get.hy2.sh/ -o "$installer"; then
        rm -f "$installer"
        printf "${RED}无法下载 Hysteria 官方安装器。${NC}\n"
        read -r -p "按回车键返回菜单..."
        return 1
    fi
    if bash "$installer"; then
        printf "${GREEN}官方安装器执行完成。${NC}\n"
        printf "接下来选择菜单 3 配置服务端；配置完成后再启动服务。\n"
    else
        printf "${RED}Hysteria 官方安装器执行失败。${NC}\n"
        rm -f "$installer"
        read -r -p "按回车键返回菜单..."
        return 1
    fi
    rm -f "$installer"
    read -r -p "按回车键返回菜单..."
}

uninstall_hysteria_impl() {
    printf "${YELLOW}警告：将调用 Hysteria 官方安装器移除程序和 systemd 服务。${NC}\n"
    printf "管理器配置、证书和私钥将默认保留在 /etc/hysteria。\n"
    read -r -p "确定继续卸载 Hysteria 2？[y/N]: " confirm
    if [[ ! "$confirm" =~ ^[Yy]$ ]]; then
        printf "${YELLOW}已取消卸载。${NC}\n"
        read -r -p "按回车键返回菜单..."
        return 2
    fi
    local installer
    installer=$(mktemp) || return 1
    if ! curl -fsSL https://get.hy2.sh/ -o "$installer"; then
        rm -f "$installer"
        printf "${RED}无法下载 Hysteria 官方安装器。${NC}\n"
        read -r -p "按回车键返回菜单..."
        return 1
    fi
    if bash "$installer" --remove; then
        printf "${GREEN}Hysteria 程序及官方服务已卸载；配置和证书保留。${NC}\n"
    else
        printf "${RED}官方卸载程序执行失败。${NC}\n"
        rm -f "$installer"
        read -r -p "按回车键返回菜单..."
        return 1
    fi
    rm -f "$installer"
    read -r -p "按回车键返回菜单..."
}

# 卸载保护：校验官方卸载器是否改动 /etc/hysteria；必要时恢复备份。
uninstall_hysteria() {
    local backup_dir had_dir=0 rc=0 restore_failed=0
    [[ ! -L /etc/hysteria ]] || { printf "${RED}/etc/hysteria 是符号链接，拒绝卸载。${NC}\\n"; return 1; }
    backup_dir="$(mktemp -d /var/tmp/hysteria-uninstall-backup.XXXXXX)" || return 1
    chmod 700 "$backup_dir"
    if [[ -d /etc/hysteria ]]; then
        had_dir=1
        if ! cp -a /etc/hysteria/. "$backup_dir/"; then
            rm -rf "$backup_dir"
            printf "${RED}卸载前备份 /etc/hysteria 失败，取消卸载。${NC}\\n"
            return 1
        fi
    fi

    uninstall_hysteria_impl
    rc=$?
    if (( rc == 2 )); then
        rm -rf "$backup_dir"
        return 0
    fi
    if (( had_dir )); then
        if [[ ! -d /etc/hysteria ]] || ! diff -qr "$backup_dir" /etc/hysteria >/dev/null 2>&1; then
            printf "${YELLOW}检测到官方卸载器删除或修改了管理数据，正在恢复备份。${NC}\\n"
            if ! rm -rf /etc/hysteria || ! install -d -o root -g root -m 755 /etc/hysteria ||
               ! cp -a "$backup_dir/." /etc/hysteria/; then
                restore_failed=1
            fi
        fi
    fi

    if (( restore_failed )); then
        printf "${RED}卸载后数据恢复失败，备份保留于：%s${NC}\\n" "$backup_dir"
        return 1
    fi
    rm -rf "$backup_dir"
    if (( rc == 0 )); then
        printf "${GREEN}卸载流程结束；已核对 /etc/hysteria 原有管理数据保持不变。${NC}\\n"
    else
        printf "${YELLOW}官方卸载器返回失败；管理数据已核对/恢复，请检查服务状态。${NC}\\n"
    fi
    return "$rc"
}

generate_random_password() {
    LC_ALL=C tr -dc A-Za-z0-9 </dev/urandom | head -c 16
}

uri_encode() {
    local value="$1" out="" char code i LC_ALL=C
    for ((i=0; i<${#value}; i++)); do
        char="${value:i:1}"
        case "$char" in
            [a-zA-Z0-9.~_-]) out+="$char" ;;
            *) printf -v code '%d' "'$char"; printf -v char '%%%02X' "$code"; out+="$char" ;;
        esac
    done
    printf '%s' "$out"
}

get_certificate_fingerprint() {
    local output
    output=$(openssl x509 -in "$1" -noout -fingerprint -sha256 2>/dev/null) || return 1
    output="${output#*=}"
    [[ "$output" =~ ^([A-Fa-f0-9]{2}:){31}[A-Fa-f0-9]{2}$ ]] || return 1
    printf '%s' "${output^^}"
}

configure_hysteria_impl() {
    mkdir -p /etc/hysteria
    CONFIG_FILE="/etc/hysteria/config.yaml"
    
    printf "${CYAN}--- Hysteria 2 配置向导 ---${NC}\n"
    
    # 1. 端口
    printf "请输入监听端口 (默认: 443): "
    read -r port
    port=${port:-443}
    if [[ ! "$port" =~ ^[0-9]+$ ]] || [ "$port" -lt 1 ] || [ "$port" -gt 65535 ]; then
        printf "${RED}端口必须是 1–65535 之间的整数。${NC}\\n"
        return 1
    fi

    # 2. TLS 配置：首期仅支持管理器生成的自签证书
    printf "\\n${CYAN}--- TLS 配置 ---${NC}\\n"
    printf "请输入证书域名（仅用于证书 SAN，默认: localhost）: "
    read -r self_domain
    self_domain=${self_domain:-localhost}
    if [[ ! "$self_domain" =~ ^[A-Za-z0-9.-]+$ ]]; then
        printf "${RED}证书域名格式无效。\\n"
        return 1
    fi

    printf "请输入客户端 SNI（默认: bing.com）: "
    read -r link_sni
    link_sni=${link_sni:-bing.com}
    if [[ ! "$link_sni" =~ ^[A-Za-z0-9.-]+$ ]]; then
        printf "${RED}SNI 格式无效。\\n"
        return 1
    fi

    cert_path="/etc/hysteria/server.crt"
    key_path="/etc/hysteria/server.key"
    local cert_tmp key_tmp
    cert_tmp=$(mktemp /etc/hysteria/server.crt.XXXXXX) || return 1
    key_tmp=$(mktemp /etc/hysteria/server.key.XXXXXX) || { rm -f "$cert_tmp"; return 1; }
    chmod 600 "$key_tmp"
    if ! openssl genrsa -out "$key_tmp" 2048 2>/dev/null ||
       ! openssl req -new -x509 -days 3650 -key "$key_tmp" -out "$cert_tmp" \\
           -subj "/CN=$self_domain" \\
           -addext "subjectAltName=DNS:$self_domain,DNS:*.$self_domain,DNS:$link_sni" 2>/dev/null; then
        rm -f "$cert_tmp" "$key_tmp"
        printf "${RED}自签证书生成失败，未覆盖现有证书。\\n"
        return 1
    fi
    chmod 644 "$cert_tmp"
    if id hysteria >/dev/null 2>&1; then
        chown hysteria:hysteria "$key_tmp" || { rm -f "$cert_tmp" "$key_tmp"; return 1; }
        chmod 640 "$key_tmp"
    else
        rm -f "$cert_tmp" "$key_tmp"
        printf "${RED}未找到官方服务用户 hysteria，拒绝安装私钥。\\n"
        return 1
    fi
    mv -f "$cert_tmp" "$cert_path" && mv -f "$key_tmp" "$key_path" || {
        rm -f "$cert_tmp" "$key_tmp"
        printf "${RED}安装新证书或私钥失败。\\n"
        return 1
    }
    tls_config="tls:
  cert: \"$cert_path\"
  key: \"$key_path\"
  sniGuard: dns-san"

    # 3. 认证配置
    printf "\n${CYAN}--- 认证配置 ---${NC}\n"
    printf "请输入认证密码 (留空自动生成随机密码): "
    read -r -s password
    printf "\n"
    if [ -z "$password" ]; then
        password=$(generate_random_password)
        printf "${GREEN}生成的密码: ${password}${NC}\n"
    fi
    if [[ "$password" == *'"'* || "$password" == *\\* ]]; then
        printf "${RED}密码不能包含双引号或反斜杠，请更换密码。${NC}\\n"
        return 1
    fi
    auth_config="auth:
  type: password
  password: \"$password\""

    # 4. Masquerade (注释掉)
    # printf "\n${CYAN}--- 伪装配置 ---${NC}\n"
    # printf "请输入代理伪装 URL (默认: https://bing.com): "
    # read -r masq_url
    # masq_url=${masq_url:-https://bing.com}

    # 生成配置
    printf "${YELLOW}正在生成配置...${NC}\n"
    cat > "$CONFIG_FILE" <<EOF
listen: :$port

$tls_config

$auth_config

# masquerade:
#   type: proxy
#   proxy:
#     url: \"https://bing.com\"
#     rewriteHost: true
EOF

    printf "${GREEN}配置已保存到 $CONFIG_FILE${NC}\n"
    chown hysteria:hysteria "$CONFIG_FILE" || { printf "${RED}配置文件属主设置失败。${NC}\\n"; return 1; }
    chmod 640 "$CONFIG_FILE"
    
    # 链接统一在服务重启并检查成功后生成；保存本次 SNI 供菜单复用。
    link_sni=${link_sni:-${sni:-bing.com}}
    printf '%s' "$link_sni" > /etc/hysteria/client-sni
    chmod 600 /etc/hysteria/client-sni

    # 仅检查官方安装器创建的服务单元，不自行创建或覆盖。
    if ! create_systemd_service; then
        printf "${RED}官方服务单元不存在，无法继续启动。${NC}\n"
        read -r -p "按回车键返回菜单..."
        return 1
    fi

    if ! systemctl enable hysteria-server.service; then
        printf "${RED}设置 Hysteria 开机自启失败，未生成客户端链接。${NC}\\n"
        read -r -p "按回车键返回菜单..."
        return 1
    fi

    printf "是否现在重启 hysteria-server 以应用更改? [Y/n]: "
    read -r restart_choice
    restart_choice=${restart_choice:-Y}
    if [ "$restart_choice" = "y" ] || [ "$restart_choice" = "Y" ]; then
        if systemctl restart hysteria-server && systemctl is-active --quiet hysteria-server; then
            printf "${GREEN}服务已重启并通过运行状态检查。${NC}\n"
            printf "请先选择菜单 10 配置本机防火墙，并确认 OCI 云端 UDP 端口已放行；最后选择菜单 9 生成客户端链接。\\n"
        else
            printf "${RED}服务重启或检查失败，未生成客户端链接。${NC}\n"
            return 1
        fi
    fi
    printf "按回车键返回菜单..."
    read -r dummy
}

# 配置向导外层事务保护：失败时恢复整个 /etc/hysteria 原状。
configure_hysteria() {
    local backup_dir had_dir=0 was_active=0 rc=0
    [[ ! -L /etc/hysteria ]] || { printf "${RED}/etc/hysteria 是符号链接，拒绝继续。${NC}\\n"; return 1; }
    systemctl is-active --quiet hysteria-server.service && was_active=1
    backup_dir="$(mktemp -d /var/tmp/hysteria-config-rollback.XXXXXX)" || return 1
    chmod 700 "$backup_dir"
    if [[ -d /etc/hysteria ]]; then
        had_dir=1
        if ! cp -a /etc/hysteria/. "$backup_dir/"; then
            rm -rf "$backup_dir"
            printf "${RED}配置备份失败，未执行配置向导。${NC}\\n"
            return 1
        fi
    fi

    configure_hysteria_impl
    rc=$?
    if (( rc != 0 )); then
        if (( had_dir )); then
            if ! rm -rf /etc/hysteria || ! install -d -o root -g root -m 755 /etc/hysteria ||
               ! cp -a "$backup_dir/." /etc/hysteria/; then
                printf "${RED}严重警告：配置失败且自动恢复未完成，备份保留于 %s${NC}\\n" "$backup_dir"
                return 1
            fi
        else
            rm -rf /etc/hysteria
        fi
        if (( was_active )); then
            systemctl restart hysteria-server.service || {
                printf "${RED}旧配置文件已恢复，但旧服务重启失败；请检查 systemctl status。${NC}\\n"
                printf "备份保留于：%s\\n" "$backup_dir"
                return 1
            }
        fi
        rm -rf "$backup_dir"
        return "$rc"
    fi
    rm -rf "$backup_dir"
    return 0
}

# 查看证书信息
view_certificate() {
    local cert_file="/etc/hysteria/server.crt"
    
    # 检查证书文件是否存在
    if [ ! -f "$cert_file" ]; then
        printf "${RED}证书文件未找到: $cert_file${NC}\n"
        printf "${YELLOW}请先运行配置向导.${NC}\n"
        printf "按回车键返回菜单..."
        read -r dummy
        return 1
    fi
    
    # 直接显示证书 PEM 内容
    cat "$cert_file"
    printf "\n"
    printf "按回车键返回菜单..."
    read -r dummy
}

# 生成客户端链接
generate_client_link() {
    local config_file="/etc/hysteria/config.yaml" cert_file="/etc/hysteria/server.crt"
    local key_file="/etc/hysteria/server.key" listen_value listen_port password_raw password
    local public_ip sni fingerprint encoded_password encoded_sni encoded_fingerprint current_date client_link
    [ -s "$config_file" ] && [ -s "$cert_file" ] && [ -s "$key_file" ] || {
        printf "${RED}配置、证书或私钥缺失，无法生成链接。${NC}\\n"; return 1;
    }

    openssl x509 -in "$cert_file" -noout >/dev/null 2>&1 || {
        printf "${RED}证书无法解析，停止生成链接。${NC}\\n"; return 1;
    }
    openssl pkey -in "$key_file" -noout >/dev/null 2>&1 || {
        printf "${RED}私钥无法解析，停止生成链接。${NC}\\n"; return 1;
    }
    local tmp_dir
    tmp_dir=$(mktemp -d) || return 1
    chmod 700 "$tmp_dir"
    if ! openssl x509 -in "$cert_file" -pubkey -noout > "$tmp_dir/cert.pub" 2>/dev/null ||
       ! openssl pkey -in "$key_file" -pubout > "$tmp_dir/key.pub" 2>/dev/null ||
       ! cmp -s "$tmp_dir/cert.pub" "$tmp_dir/key.pub"; then
        rm -rf "$tmp_dir"
        printf "${RED}证书与私钥不匹配，停止生成链接。${NC}\\n"; return 1
    fi
    rm -rf "$tmp_dir"

    fingerprint=$(get_certificate_fingerprint "$cert_file") || {
        printf "${RED}无法计算证书 SHA256 指纹。${NC}\\n"; return 1;
    }
    listen_value=$(sed -n 's/^[[:space:]]*listen:[[:space:]]*//p' "$config_file" | head -n1)
    listen_port="${listen_value##*:}"
    [[ "$listen_port" =~ ^[0-9]+$ ]] && [ "$listen_port" -ge 1 ] && [ "$listen_port" -le 65535 ] || {
        printf "${RED}无法识别有效监听端口。${NC}\\n"; return 1;
    }

    password_raw=$(sed -n 's/^[[:space:]]*password:[[:space:]]*//p' "$config_file" | head -n1)
    [ -n "$password_raw" ] || { printf "${RED}无法读取认证密码。${NC}\\n"; return 1; }
    if [[ "$password_raw" == \"*\" ]]; then
        password_raw=${password_raw#\"}
        password_raw=${password_raw%\"}
        password=$(printf '%s' "$password_raw" | sed 's/\\\\/\\/g; s/\\"/"/g')
    else
        password="$password_raw"
    fi
    [ -n "$password" ] || { printf "${RED}认证密码为空。${NC}\\n"; return 1; }

    if [ -s /etc/hysteria/client-sni ]; then
        sni=$(cat /etc/hysteria/client-sni)
    elif grep -q '^[[:space:]]*sni:' "$config_file"; then
        sni=$(sed -n 's/^[[:space:]]*sni:[[:space:]]*//p' "$config_file" | head -n1 | tr -d '"')
    else
        sni="bing.com"
    fi
    [[ "$sni" =~ ^[A-Za-z0-9.-]+$ ]] || { printf "${RED}SNI 格式无效。${NC}\\n"; return 1; }
    openssl x509 -in "$cert_file" -noout -checkhost "$sni" >/dev/null 2>&1 || {
        printf "${RED}证书 SAN/CN 不包含当前 SNI：%s，拒绝生成客户端链接。${NC}\\n" "$sni"
        return 1
    }

    printf "${YELLOW}正在获取公网 IPv4 地址...${NC}\\n"
    public_ip=$(curl -4 -fsS --max-time 10 https://ipv4.icanhazip.com 2>/dev/null | tr -d '[:space:]')
    if [[ ! "$public_ip" =~ ^([0-9]{1,3}\.){3}[0-9]{1,3}$ ]] ||
       ! awk -F. 'NF != 4 { exit 1 } { for (i=1; i<=4; i++) if ($i !~ /^[0-9]+$/ || $i+0 > 255) exit 1 }' <<< "$public_ip"; then
        public_ip=$(curl -4 -fsS --max-time 10 https://ifconfig.me/ip 2>/dev/null | tr -d '[:space:]')
    fi
    [[ "$public_ip" =~ ^([0-9]{1,3}\.){3}[0-9]{1,3}$ ]] &&
    awk -F. 'NF == 4 { for (i=1; i<=4; i++) if ($i !~ /^[0-9]+$/ || $i+0 > 255) exit 1; exit 0 } { exit 1 }' <<< "$public_ip" || {
        printf "${RED}无法获取有效公网 IPv4 地址。${NC}\\n"; return 1;
    }

    encoded_password=$(uri_encode "$password")
    encoded_sni=$(uri_encode "$sni")
    encoded_fingerprint=$(uri_encode "$fingerprint")
    current_date=$(date +%Y%m%d)
    client_link="hysteria2://${encoded_password}@${public_ip}:${listen_port}?sni=${encoded_sni}&insecure=0&allowInsecure=0&pinSHA256=${encoded_fingerprint}#Hysteria-${current_date}"

    systemctl is-active --quiet hysteria-server.service || {
        printf "${RED}服务未处于 active 状态，禁止输出客户端链接。${NC}\\n"; return 1;
    }
    if ! command -v ss >/dev/null 2>&1 || ! ss -H -lun "sport = :$listen_port" 2>/dev/null | grep -q .; then
        printf "${RED}服务虽然处于 active，但未检测到 UDP %s 监听，拒绝生成客户端链接。${NC}\\n" "$listen_port"
        return 1
    fi
    local service_started service_epoch config_mtime cert_mtime key_mtime
    service_started="$(systemctl show -p ExecMainStartTimestamp --value hysteria-server.service 2>/dev/null)"
    service_epoch="$(date -d "$service_started" +%s 2>/dev/null)" || service_epoch=0
    config_mtime="$(stat -c %Y "$config_file" 2>/dev/null)" || config_mtime=0
    cert_mtime="$(stat -c %Y "$cert_file" 2>/dev/null)" || cert_mtime=0
    key_mtime="$(stat -c %Y "$key_file" 2>/dev/null)" || key_mtime=0
    if (( service_epoch == 0 || config_mtime > service_epoch || cert_mtime > service_epoch || key_mtime > service_epoch )); then
        printf "${RED}配置或证书可能晚于当前服务启动时间；请先重启服务并确认 active，再生成链接。${NC}\\n"
        return 1
    fi

    printf "\\n${CYAN}=================================${NC}\\n"
    printf "${GREEN}客户端连接链接:${NC}\\n%s\\n" "$client_link"
    printf "${CYAN}=================================${NC}\\n"
    printf "服务器地址: %s:%s\\nSNI: %s\\n证书 SHA256: %s\\n" "$public_ip" "$listen_port" "$sni" "$fingerprint"
    printf "${YELLOW}链接包含认证密码，请妥善保管。${NC}\\n"
    printf "按回车键返回菜单..."
    read -r dummy
}

# 手动保存当前整套防火墙规则；添加 Hysteria 规则时不自动执行
save_firewall_rules() {
    printf "${CYAN}=================================${NC}\\n"
    printf "${CYAN}       防火墙规则持久化          ${NC}\\n"
    printf "${CYAN}=================================${NC}\\n"

    if [ "$EUID" -ne 0 ]; then
        printf "${RED}需要 root 权限。${NC}\\n"
        read -r -p "按回车键返回菜单..."
        return 1
    fi
    if ! command -v netfilter-persistent >/dev/null 2>&1; then
        printf "${YELLOW}未安装 netfilter-persistent，无法执行保存。${NC}\\n"
        printf "此菜单不会自动安装软件，也不会修改现有防火墙规则。\\n"
        read -r -p "按回车键返回菜单..."
        return 1
    fi
    if ! command -v iptables-save >/dev/null 2>&1 || ! iptables-save >/dev/null 2>&1; then
        printf "${RED}无法读取当前 iptables 规则，取消保存。${NC}\\n"
        read -r -p "按回车键返回菜单..."
        return 1
    fi

    printf "${YELLOW}注意：此操作会保存当前整套防火墙规则，而不只是 Hysteria 的 UDP 端口规则。\\n"
    printf "INPUT、OUTPUT、FORWARD 等链及其规则都可能被写入持久化配置。\\n"
    printf "如果当前规则不完整或不正确，重启后可能恢复不合适的规则。\\n${NC}\\n"
    printf "${CYAN}当前 IPv4 防火墙规则（只读预览）：${NC}\\n"
    iptables-save
    printf "\\n确认当前整套规则适合持久化后，才继续保存。\\n"
    read -r -p "确定保存当前整套防火墙规则？[y/N]: " confirm
    if [[ ! "$confirm" =~ ^[Yy]$ ]]; then
        printf "${YELLOW}已取消，未执行保存。${NC}\\n"
        read -r -p "按回车键返回菜单..."
        return 0
    fi

    if netfilter-persistent save; then
        printf "${GREEN}当前整套防火墙规则已提交给 netfilter-persistent 保存。${NC}\\n"
    else
        printf "${RED}防火墙规则持久化保存失败，请检查系统日志和持久化配置。${NC}\\n"
        read -r -p "按回车键返回菜单..."
        return 1
    fi
    read -r -p "按回车键返回菜单..."
}

# 配置防火墙：仅为 Hysteria UDP 监听端口添加放行规则，不修改既有策略
configure_firewall() {
    printf "${CYAN}=================================${NC}\n"
    printf "${CYAN}       防火墙配置工具           ${NC}\n"
    printf "${CYAN}=================================${NC}\n"

    if [ "$EUID" -ne 0 ]; then
        printf "${RED}需要 root 权限，请使用 sudo 运行。${NC}\n"
        read -r -p "按回车键返回菜单..."
        return 1
    fi
    if ! command -v iptables >/dev/null 2>&1 || ! iptables -S INPUT >/dev/null 2>&1; then
        printf "${RED}无法使用 iptables 或读取 INPUT 链，未修改防火墙。${NC}\n"
        read -r -p "按回车键返回菜单..."
        return 1
    fi

    local config_file="/etc/hysteria/config.yaml"
    local listen_value port reject_line
    if [ ! -r "$config_file" ]; then
        printf "${RED}找不到 Hysteria 配置文件：%s${NC}\n" "$config_file"
        read -r -p "按回车键返回菜单..."
        return 1
    fi
    listen_value=$(sed -n 's/^[[:space:]]*listen:[[:space:]]*//p' "$config_file" | head -n1)
    port="${listen_value##*:}"
    if [[ ! "$port" =~ ^[0-9]+$ ]] || [ "$port" -lt 1 ] || [ "$port" -gt 65535 ]; then
        printf "${RED}无法识别有效监听端口，未修改防火墙。${NC}\n"
        read -r -p "按回车键返回菜单..."
        return 1
    fi

    printf "${GREEN}当前 INPUT 链规则（只读）：${NC}\n"
    iptables -L INPUT -n -v --line-numbers
    printf "\n仅检查/添加 Hysteria 所需的 UDP %s 放行规则；不会清空规则，也不会修改默认策略。\n" "$port"
    read -r -p "是否继续？[y/N]: " confirm
    if [[ ! "$confirm" =~ ^[Yy]$ ]]; then
        printf "${YELLOW}操作已取消，现有规则保持不变。${NC}\n"
        read -r -p "按回车键返回菜单..."
        return 0
    fi

    local accept_line deny_line
    accept_line=$(iptables -L INPUT -n --line-numbers | awk -v p="$port" '$2 == "ACCEPT" && $0 ~ ("udp dpt:" p "([[:space:]]|$)") {print $1; exit}')
    deny_line=$(iptables -L INPUT -n --line-numbers | awk '$2 == "DROP" || $2 == "REJECT" {print $1; exit}')
    if [[ -n "$accept_line" ]] && { [[ -z "$deny_line" ]] || (( accept_line < deny_line )); }; then
        printf "${GREEN}UDP %s 放行规则已存在且位于首个 DROP/REJECT 之前，无需重复添加。${NC}\n" "$port"
    else
        if [[ -n "$deny_line" ]]; then
            iptables -I INPUT "$deny_line" -p udp --dport "$port" -j ACCEPT || {
                printf "${RED}添加规则失败；未清空或重置任何现有规则。${NC}\n"
                read -r -p "按回车键返回菜单..."
                return 1
            }
        else
            iptables -A INPUT -p udp --dport "$port" -j ACCEPT || {
                printf "${RED}添加规则失败；未清空或重置任何现有规则。${NC}\n"
                read -r -p "按回车键返回菜单..."
                return 1
            }
        fi
        printf "${GREEN}已添加/前移 UDP %s 放行规则。${NC}\n" "$port"
    fi

    iptables -C INPUT -p udp --dport "$port" -j ACCEPT >/dev/null 2>&1 || {
        printf "${RED}验证失败：未检测到 UDP %s 放行规则。${NC}\n" "$port"
        read -r -p "按回车键返回菜单..."
        return 1
    }
    printf "${GREEN}验证通过：UDP %s 放行规则已生效。${NC}\n" "$port"


    printf "\n${GREEN}最终 INPUT 规则：${NC}\n"
    iptables -L INPUT -n -v --line-numbers
    read -r -p "按回车键返回菜单..."
}

while true; do
    show_menu
done
