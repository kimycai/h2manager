#!/usr/bin/env bash
# Hysteria 2 Manager - pure Linux Shell edition (development)
# Target: Ubuntu 22.04 LTS / 24.04 LTS
# Runtime: Bash + standard Ubuntu/Linux tools. No Python, pip, PyYAML or yq.

set -Eeuo pipefail
IFS=$'\n\t'
umask 077

readonly H2MP_VERSION="0.2.0-dev"
readonly HY2_INSTALL_URL="https://get.hy2.sh/"
readonly HY2_BINARY="/usr/local/bin/hysteria"
readonly HY2_CONFIG_DIR="/etc/hysteria"
readonly HY2_CONFIG_FILE="/etc/hysteria/config.yaml"
readonly HY2_TLS_CERT="/etc/hysteria/server.crt"
readonly HY2_TLS_KEY="/etc/hysteria/server.key"
readonly HY2_SERVICE="hysteria-server.service"
readonly H2MP_BACKUP_DIR="/var/backups/h2manager"
readonly H2MP_STATE_DIR="/var/lib/h2manager"
readonly H2MP_FIREWALL_STATE="$H2MP_STATE_DIR/firewall-managed.rules"

info()    { printf '[信息] %s\n' "$*"; }
success() { printf '[成功] %s\n' "$*"; }
warn()    { printf '[警告] %s\n' "$*" >&2; }
error()   { printf '[错误] %s\n' "$*" >&2; }

require_root() {
    if [[ "${EUID:-$(id -u)}" -ne 0 ]]; then
        error '请使用 root 用户运行，例如：sudo bash h2manager-pure.sh'
        return 1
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

check_supported_os() {
    [[ -r /etc/os-release ]] || {
        error '无法读取 /etc/os-release。'
        return 1
    }
    # shellcheck disable=SC1091
    source /etc/os-release
    [[ "${ID:-}" == ubuntu ]] || {
        error '当前开发版首要支持 Ubuntu 22.04 LTS 和 24.04 LTS。'
        return 1
    }
    case "${VERSION_ID:-}" in
        22.04|24.04) success "系统版本：${PRETTY_NAME:-Ubuntu}" ;;
        *) error "暂不支持 Ubuntu ${VERSION_ID:-未知版本}。"; return 1 ;;
    esac
}

check_runtime_dependencies() {
    local cmd missing=0
    # GNU tools are expected; BusyBox applets are not accepted as replacements.
    for cmd in bash curl openssl systemctl sed grep tar install mktemp date shuf; do
        if ! command -v "$cmd" >/dev/null 2>&1; then
            printf '[缺少] %s\n' "$cmd"
            missing=1
        fi
    done
    if (( missing )); then
        error '存在缺失的系统命令；请先安装对应 Ubuntu 系统组件。'
        return 1
    fi
    success '基础系统命令检查通过（不需要 Python）。'
}

generate_random_password() {
    local alphabet='ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789'
    local indices index password=''
    require_command shuf || return 1
    indices="$(shuf --random-source=/dev/urandom -r -i 0-61 -n 16)" || {
        error '安全随机密码生成失败。'
        return 1
    }
    while IFS= read -r index; do
        [[ "$index" =~ ^[0-9]+$ ]] || return 1
        (( index >= 0 && index < 62 )) || return 1
        password+="${alphabet:index:1}"
    done <<< "$indices"
    [[ "${#password}" -eq 16 ]] || {
        error '随机密码长度校验失败。'
        return 1
    }
    printf '%s' "$password"
}

check_random_generator() {
    local password
    password="$(generate_random_password)" || return 1
    [[ "$password" =~ ^[A-Za-z0-9]{16}$ ]] || {
        error '随机密码格式校验失败。'
        return 1
    }
    success '安全随机密码生成器检查通过。'
}

validate_port() {
    local port="$1"
    [[ "$port" =~ ^[0-9]{1,5}$ ]] || return 1
    (( 10#$port >= 1 && 10#$port <= 65535 ))
}

validate_listen_address() {
    local address="$1" port
    case "$address" in
        :[0-9]*|0.0.0.0:[0-9]*|'[::]:'[0-9]*)
            port="${address##*:}"
            validate_port "$port"
            ;;
        *)
            return 1
            ;;
    esac
}

validate_san_ip() {
    local value="$1" octet
    local -a octets=()
    if [[ "$value" =~ ^[0-9]+\.[0-9]+\.[0-9]+\.[0-9]+$ ]]; then
        IFS='.' read -r -a octets <<< "$value"
        [[ "${#octets[@]}" -eq 4 ]] || return 1
        for octet in "${octets[@]}"; do
            [[ "$octet" =~ ^[0-9]{1,3}$ ]] || return 1
            (( 10#$octet <= 255 )) || return 1
        done
        return 0
    fi
    if [[ "$value" == *:* && "$value" =~ ^[0-9A-Fa-f:]+$ ]]; then
        return 0
    fi
    return 1
}

validate_server_host() {
    local host="$1"
    [[ -n "$host" && "$host" != *[$' \t\r\n/\\@?#']* ]] || return 1
    if [[ "$host" == *:* ]]; then
        [[ "$host" =~ ^[0-9A-Fa-f:]+$ ]]
    else
        [[ "$host" =~ ^[A-Za-z0-9.-]+$ && "$host" != .* && "$host" != *. ]]
    fi
}

percent_encode() {
    local LC_ALL=C input="$1" output='' char code encoded i
    for ((i=0; i<${#input}; i+=1)); do
        char="${input:i:1}"
        case "$char" in
            [a-zA-Z0-9.~_-]) output+="$char" ;;
            *)
                printf -v code '%d' "'$char"
                printf -v encoded '%%%02X' "$code"
                output+="$encoded"
                ;;
        esac
    done
    printf '%s' "$output"
}

yaml_quote_single() {
    local value="$1"
    [[ "$value" != *$'\n'* && "$value" != *$'\r'* ]] || {
        error 'YAML 字符串不能包含换行符。'
        return 1
    }
    value="${value//\'/\'\'}"
    printf "'%s'" "$value"
}

backup_hysteria_directory() {
    local timestamp archive
    if [[ -L "$HY2_CONFIG_DIR" ]]; then
        error "$HY2_CONFIG_DIR 是符号链接，拒绝继续以避免备份或覆盖错误目标。"
        return 1
    fi
    if [[ -e "$HY2_CONFIG_DIR" && ! -d "$HY2_CONFIG_DIR" ]]; then
        error "$HY2_CONFIG_DIR 已存在但不是目录。"
        return 1
    fi
    [[ -d "$HY2_CONFIG_DIR" ]] || return 0
    install -d -m 700 "$H2MP_BACKUP_DIR"
    timestamp="$(date +%Y%m%d-%H%M%S)"
    archive="$(mktemp "$H2MP_BACKUP_DIR/hysteria-config-$timestamp.XXXXXX.tar.gz")" || return 1
    if tar -czf "$archive" -C /etc hysteria; then
        chmod 600 "$archive"
        success "部署前配置备份：$archive"
    else
        rm -f -- "$archive"
        error '配置目录备份失败，已中止部署。'
        return 1
    fi
}

# The official installer writes hysteria-server.service into a systemd unit
# directory. Do not accept aliases, masked units, drop-in-only units, or
# arbitrary third-party units merely because "systemctl cat" succeeds.
get_hysteria_fragment_path() {
    local fragment
    fragment="$(systemctl show "$HY2_SERVICE" --property=FragmentPath --value 2>/dev/null)" || return 1
    [[ -n "$fragment" && "$fragment" != /dev/null ]] || return 1
    printf '%s' "$fragment"
}

validate_hysteria_unit_file() {
    local fragment="$1" resolved unit_dir allowed_dir=0 expected_exec
    shift
    [[ "$fragment" == /* && -f "$fragment" && ! -L "$fragment" ]] || {
        error "服务单元路径不是受支持的普通文件：$fragment"
        return 1
    }
    resolved="$(readlink -f -- "$fragment")" || return 1
    for unit_dir in "$@"; do
        if [[ -d "$unit_dir" ]]; then
            unit_dir="$(readlink -f -- "$unit_dir")" || return 1
            [[ "$resolved" == "$unit_dir/hysteria-server.service" ]] && allowed_dir=1
        fi
    done
    (( allowed_dir == 1 )) || {
        error "服务单元不在受支持的 systemd 系统单元目录中：$resolved"
        return 1
    }
    expected_exec="ExecStart=$HY2_BINARY server --config $HY2_CONFIG_FILE"
    grep -Fxq "$expected_exec" "$fragment" || {
        error '服务单元 ExecStart 与管理器支持的官方 Hysteria 服务定义不一致。'
        return 1
    }
    grep -Fxq '[Service]' "$fragment" || {
        error '服务单元缺少 [Service] 段。'
        return 1
    }
    grep -Fxq '[Install]' "$fragment" || {
        error '服务单元缺少 [Install] 段。'
        return 1
    }
}

validate_hysteria_service_unit() {
    local fragment
    fragment="$(get_hysteria_fragment_path)" || {
        error "无法取得 $HY2_SERVICE 的 systemd FragmentPath，或服务单元已被屏蔽。"
        return 1
    }
    validate_hysteria_unit_file "$fragment" \
        /etc/systemd/system /usr/lib/systemd/system /lib/systemd/system
}

# Return codes: 0 = both components exist, 2 = neither exists, 1 = partial state.
validate_hysteria_component_state() {
    local binary_present="$1" service_present="$2"
    case "$binary_present:$service_present" in
        1:1)
            return 0
            ;;
        0:0)
            return 2
            ;;
        1:0|0:1)
            error '检测到 Hysteria 二进制与官方 systemd 服务单元不完整，拒绝自动修复或覆盖。'
            error '请先人工核对官方安装状态；管理器不会擅自删除二进制、服务单元或配置。'
            return 1
            ;;
        *)
            error 'Hysteria 安装状态检测结果无效。'
            return 1
            ;;
    esac
}

hysteria_binary_path_present() {
    [[ -e "$HY2_BINARY" || -L "$HY2_BINARY" ]]
}

hysteria_service_fragment_present() {
    local unit_dir unit_name
    local -a unit_dirs=()
    if get_hysteria_fragment_path >/dev/null 2>&1; then
        return 0
    fi
    # The official installer force-writes both the main and template units.
    # Broken, masked, or unparsable files are still collisions and must block
    # installation rather than being silently overwritten.
    if (( $# )); then
        unit_dirs=("$@")
    else
        unit_dirs=(/etc/systemd/system /run/systemd/system /usr/local/lib/systemd/system /usr/lib/systemd/system /lib/systemd/system)
    fi
    for unit_dir in "${unit_dirs[@]}"; do
        for unit_name in hysteria-server.service 'hysteria-server@.service'; do
            if [[ -e "$unit_dir/$unit_name" || -L "$unit_dir/$unit_name" ]]; then
                return 0
            fi
        done
    done
    return 1
}

report_hysteria_installer_state() {
    local binary_present=0 service_present=0
    hysteria_binary_path_present && binary_present=1
    hysteria_service_fragment_present && service_present=1
    warn "安装器结束后的状态：二进制=$([[ "$binary_present" == 1 ]] && printf '存在' || printf '缺失')；服务单元=$([[ "$service_present" == 1 ]] && printf '存在' || printf '缺失')。"
    if [[ -e "$HY2_CONFIG_DIR" ]]; then
        warn "配置目录当前存在：$HY2_CONFIG_DIR；请勿在未核对备份前手动覆盖或删除。"
    fi
    warn "管理器不会自动删除或回滚官方安装器创建的组件；如安装中断，请先检查官方安装状态。"
}

verify_hysteria_installation() {
    [[ -f "$HY2_BINARY" && -x "$HY2_BINARY" && ! -L "$HY2_BINARY" ]] || {
        error "Hysteria 二进制缺失、不可执行或为符号链接：$HY2_BINARY"
        return 1
    }
    "$HY2_BINARY" version >/dev/null 2>&1 || {
        error 'Hysteria 二进制存在，但 version 命令执行失败，安装结果不可信。'
        return 1
    }
    validate_hysteria_service_unit || return 1
    get_service_identity >/dev/null || {
        error '官方服务单元存在，但服务运行用户无法确认。'
        return 1
    }
}

download_and_install_hysteria() {
    local installer
    installer="$(mktemp)" || return 1
    info '正在下载 Hysteria 官方安装脚本……'
    if ! curl -fsSL --connect-timeout 15 --retry 2 "$HY2_INSTALL_URL" -o "$installer"; then
        rm -f -- "$installer"
        error '下载官方安装脚本失败；未执行安装器。'
        return 1
    fi
    if [[ ! -s "$installer" ]] || ! grep -q 'hysteria' "$installer"; then
        rm -f -- "$installer"
        error '下载内容为空或未通过基本内容检查；未执行安装器。'
        return 1
    fi
    if ! bash -n "$installer"; then
        rm -f -- "$installer"
        error '官方安装脚本语法检查失败；未执行安装器。'
        return 1
    fi
    if ! bash "$installer"; then
        rm -f -- "$installer"
        error '官方安装器执行失败或被中断。'
        report_hysteria_installer_state
        return 1
    fi
    rm -f -- "$installer"
    if ! verify_hysteria_installation; then
        report_hysteria_installer_state
        return 1
    fi
    success 'Hysteria 官方安装完成，二进制、版本命令、服务单元及服务用户检查通过。'
}

ensure_hysteria_installed() {
    local binary_present=0 service_present=0 state_rc
    hysteria_binary_path_present && binary_present=1
    hysteria_service_fragment_present && service_present=1

    if validate_hysteria_component_state "$binary_present" "$service_present"; then
        verify_hysteria_installation || {
            error '检测到已有组件，但未通过完整性验证；拒绝继续部署。'
            return 1
        }
        info '检测到有效的 Hysteria 二进制和受支持的 systemd 服务单元，跳过安装及升级。'
        return 0
    else
        state_rc=$?
    fi
    (( state_rc == 2 )) || return 1
    download_and_install_hysteria
}

get_service_identity() {
    local user group
    user="$(systemctl show "$HY2_SERVICE" --property=User --value 2>/dev/null || true)"
    group="$(systemctl show "$HY2_SERVICE" --property=Group --value 2>/dev/null || true)"

    # An empty User/Group means systemd's defaults: root for User, and the
    # selected user's primary group for Group. Do not ignore an explicit
    # Group= directive, including when User=root.
    [[ -n "$user" ]] || user=root
    [[ "$user" =~ ^[a-zA-Z0-9_.-]+[$]?$ || "$user" =~ ^[0-9]+$ ]] || {
        error "systemd 服务指定的用户格式不受支持：$user"
        return 1
    }
    id "$user" >/dev/null 2>&1 || {
        error "systemd 服务指定的用户不存在：$user"
        return 1
    }

    if [[ -z "$group" ]]; then
        group="$(id -gn "$user")" || {
            error "无法读取服务用户的主组：$user"
            return 1
        }
    fi
    [[ "$group" =~ ^[a-zA-Z0-9_.-]+[$]?$ || "$group" =~ ^[0-9]+$ ]] || {
        error "systemd 服务指定的组格式不受支持：$group"
        return 1
    }
    getent group "$group" >/dev/null 2>&1 || {
        error "systemd 服务指定的组不存在：$group"
        return 1
    }
    printf '%s:%s' "$user" "$group"
}

generate_self_signed_certificate() {
    local san_ip="$1" stage="$2" identity owner group
    identity="$(get_service_identity)" || return 1
    owner="${identity%%:*}"
    group="${identity#*:}"

    if [[ -n "$san_ip" ]]; then
        validate_san_ip "$san_ip" || {
            error '证书 SAN 必须填写有效 IPv4 或 IPv6 地址。'
            return 1
        }
        openssl req -x509 -newkey rsa:2048 -sha256 -nodes -days 3650 \
            -keyout "$stage/server.key" \
            -out "$stage/server.crt" \
            -subj '/CN=Hysteria 2 Self-Signed' \
            -addext "subjectAltName=IP:$san_ip" || return 1
    else
        openssl req -x509 -newkey rsa:2048 -sha256 -nodes -days 3650 \
            -keyout "$stage/server.key" \
            -out "$stage/server.crt" \
            -subj '/CN=Hysteria 2 Self-Signed' || return 1
    fi

    openssl x509 -in "$stage/server.crt" -noout -checkend 0 >/dev/null || {
        error '新证书有效期检查失败。'
        return 1
    }
    openssl x509 -in "$stage/server.crt" -noout -subject >/dev/null || return 1
    openssl verify -CAfile "$stage/server.crt" "$stage/server.crt" >/dev/null 2>&1 || {
        error '新证书自签验证失败。'
        return 1
    }
    if [[ -n "$san_ip" ]]; then
        openssl x509 -in "$stage/server.crt" -noout -checkip "$san_ip" >/dev/null 2>&1 || {
            error '证书 SAN 地址校验失败。'
            return 1
        }
    fi

    local cert_pub key_pub
    cert_pub="$(openssl x509 -in "$stage/server.crt" -pubkey -noout | openssl pkey -pubin -outform DER 2>/dev/null | openssl dgst -sha256)"
    key_pub="$(openssl pkey -in "$stage/server.key" -pubout -outform DER 2>/dev/null | openssl dgst -sha256)"
    [[ -n "$cert_pub" && "$cert_pub" == "$key_pub" ]] || {
        error '证书与私钥不匹配。'
        return 1
    }

    chown root:"$group" "$stage/server.crt" "$stage/server.key" || return 1
    chmod 640 "$stage/server.key" || return 1
    chmod 644 "$stage/server.crt" || return 1
    success '自签证书生成成功，证书有效且与私钥匹配。'
}

get_certificate_fingerprint() {
    local cert="$1" fingerprint
    fingerprint="$(openssl x509 -in "$cert" -noout -fingerprint -sha256 2>/dev/null | sed 's/^[^=]*=//')"
    [[ "$fingerprint" =~ ^([A-Fa-f0-9]{2}:){31}[A-Fa-f0-9]{2}$ ]] || {
        error '无法读取有效的 SHA-256 证书指纹。'
        return 1
    }
    printf '%s' "$fingerprint"
}

write_hysteria_config() {
    local listen="$1" password="$2" stage="$3" identity group
    identity="$(get_service_identity)" || return 1
    group="${identity#*:}"

    {
        printf 'listen: %s\n' "$(yaml_quote_single "$listen")"
        printf 'tls:\n'
        printf '  cert: %s\n' "$(yaml_quote_single "$HY2_TLS_CERT")"
        printf '  key: %s\n' "$(yaml_quote_single "$HY2_TLS_KEY")"
        printf 'auth:\n'
        printf '  type: password\n'
        printf '  password: %s\n' "$(yaml_quote_single "$password")"
    } > "$stage/config.yaml" || return 1

    chown root:"$group" "$stage/config.yaml" || return 1
    chmod 640 "$stage/config.yaml" || return 1
}

validate_generated_config() {
    local file="$1" listen="$2" password="$3"
    [[ -s "$file" && -f "$file" && ! -L "$file" ]] || {
        error '生成的配置文件不存在、为空或不是普通文件。'
        return 1
    }
    grep -Fxq "listen: $(yaml_quote_single "$listen")" "$file" || return 1
    grep -Fxq 'tls:' "$file" || return 1
    grep -Fxq "  cert: $(yaml_quote_single "$HY2_TLS_CERT")" "$file" || return 1
    grep -Fxq "  key: $(yaml_quote_single "$HY2_TLS_KEY")" "$file" || return 1
    grep -Fxq 'auth:' "$file" || return 1
    grep -Fxq '  type: password' "$file" || return 1
    grep -Fxq "  password: $(yaml_quote_single "$password")" "$file" || return 1
    success '管理器生成的 YAML 结构和关键字段检查通过。'
}

# Tracks the active deployment staging directory so interruption never leaves
# generated private keys or credentials behind.
ACTIVE_STAGE=''
DEPLOY_ROLLBACK_PENDING=0
SERVICE_STATE_CAPTURED=0
PREVIOUS_SERVICE_ACTIVE=0
PREVIOUS_SERVICE_ENABLED='unknown'

capture_previous_service_state() {
    local enabled_state active_state
    active_state="$(systemctl is-active "$HY2_SERVICE" 2>/dev/null || true)"
    enabled_state="$(systemctl is-enabled "$HY2_SERVICE" 2>/dev/null || true)"

    case "$enabled_state" in
        enabled|enabled-runtime|disabled) ;;
        masked|masked-runtime)
            error "服务单元当前状态为 $enabled_state，拒绝在部署时擅自解除屏蔽。"
            return 1
            ;;
        *)
            error "服务自启动状态为 $enabled_state，当前版本无法安全恢复该状态，拒绝继续部署。"
            return 1
            ;;
    esac

    case "$active_state" in
        active) PREVIOUS_SERVICE_ACTIVE=1 ;;
        inactive|failed) PREVIOUS_SERVICE_ACTIVE=0 ;;
        *)
            error "服务运行状态为 $active_state，可能正在切换状态，拒绝继续部署。"
            return 1
            ;;
    esac
    PREVIOUS_SERVICE_ENABLED="$enabled_state"
    SERVICE_STATE_CAPTURED=1
}

restore_previous_service_state() {
    (( SERVICE_STATE_CAPTURED )) || return 0
    local failed=0 actual_active actual_enabled

    # Restore the enablement policy independently from the runtime state.
    case "$PREVIOUS_SERVICE_ENABLED" in
        enabled)
            systemctl enable "$HY2_SERVICE" >/dev/null 2>&1 || failed=1
            ;;
        enabled-runtime)
            systemctl disable "$HY2_SERVICE" >/dev/null 2>&1 || failed=1
            systemctl enable --runtime "$HY2_SERVICE" >/dev/null 2>&1 || failed=1
            ;;
        disabled)
            systemctl disable "$HY2_SERVICE" >/dev/null 2>&1 || failed=1
            ;;
        *)
            warn "无法恢复未知的原开机自启动状态：$PREVIOUS_SERVICE_ENABLED"
            failed=1
            ;;
    esac

    if (( PREVIOUS_SERVICE_ACTIVE )); then
        systemctl restart "$HY2_SERVICE" >/dev/null 2>&1 || failed=1
    else
        systemctl stop "$HY2_SERVICE" >/dev/null 2>&1 || failed=1
    fi

    actual_enabled="$(systemctl is-enabled "$HY2_SERVICE" 2>/dev/null || true)"
    if [[ "$actual_enabled" != "$PREVIOUS_SERVICE_ENABLED" ]]; then
        warn "开机自启动状态恢复不一致：原状态 $PREVIOUS_SERVICE_ENABLED，当前状态 $actual_enabled。"
        failed=1
    fi

    if (( PREVIOUS_SERVICE_ACTIVE )); then
        systemctl is-active --quiet "$HY2_SERVICE" || failed=1
    else
        if systemctl is-active --quiet "$HY2_SERVICE"; then
            failed=1
        fi
    fi

    if (( failed )); then
        warn '服务状态未能完整恢复，请检查 systemctl status 和 systemctl is-enabled。'
        return 1
    fi
    success '已恢复部署前的 Hysteria 服务运行状态和开机自启动状态。'
}
cleanup_active_stage() {
    if [[ "${DEPLOY_ROLLBACK_PENDING:-0}" == 1 &&
          -n "${ACTIVE_STAGE:-}" &&
          -d "$ACTIVE_STAGE/rollback" &&
          ! -L "$ACTIVE_STAGE/rollback" ]]; then
        warn '检测到部署被中断且文件事务尚未完成，退出前尝试自动回滚。'
        rollback_deployment_targets "$ACTIVE_STAGE" || true
        restore_previous_service_state
        DEPLOY_ROLLBACK_PENDING=0
    fi
    if [[ -n "${ACTIVE_STAGE:-}" && -d "$ACTIVE_STAGE" && ! -L "$ACTIVE_STAGE" ]]; then
        rm -rf -- "$ACTIVE_STAGE"
    fi
}
trap cleanup_active_stage EXIT
trap 'exit 130' INT
trap 'exit 143' TERM

snapshot_deployment_targets() {
    local stage="$1" target_dir="${2:-$HY2_CONFIG_DIR}" target name i
    local directory_metadata
    local -a targets=("$target_dir/server.crt" "$target_dir/server.key" "$target_dir/config.yaml")
    local -a names=(server.crt server.key config.yaml)

    if [[ -L "$target_dir" || ( -e "$target_dir" && ! -d "$target_dir" ) ]]; then
        error "配置目录不是安全的普通目录：$target_dir"
        return 1
    fi
    install -d -m 700 "$stage/rollback" || return 1
    if [[ -d "$target_dir" ]]; then
        directory_metadata="$(stat -c '%u:%g:%a' -- "$target_dir")" || return 1
        printf '%s\n' "$directory_metadata" > "$stage/rollback/.directory-metadata" || return 1
    else
        : > "$stage/rollback/.directory.absent" || return 1
    fi

    for i in 0 1 2; do
        target="${targets[$i]}"
        name="${names[$i]}"
        if [[ -L "$target" || ( -e "$target" && ! -f "$target" ) ]]; then
            error "目标路径不是普通文件或是符号链接，拒绝覆盖：$target"
            return 1
        fi
        if [[ -e "$target" ]]; then
            cp -a -- "$target" "$stage/rollback/$name" || return 1
        else
            : > "$stage/rollback/.$name.absent" || return 1
        fi
    done
    DEPLOY_ROLLBACK_PENDING=1
}

rollback_deployment_targets() {
    local stage="$1" target_dir="${2:-$HY2_CONFIG_DIR}" target name failed=0 i
    local directory_uid directory_gid directory_mode
    local -a targets=("$target_dir/server.crt" "$target_dir/server.key" "$target_dir/config.yaml")
    local -a names=(server.crt server.key config.yaml)

    if [[ -L "$target_dir" || ( -e "$target_dir" && ! -d "$target_dir" ) ]]; then
        error "回滚目标目录类型发生变化，拒绝访问：$target_dir"
        return 1
    fi

    for i in 0 1 2; do
        target="${targets[$i]}"
        name="${names[$i]}"
        if [[ -L "$target" || ( -e "$target" && ! -f "$target" ) ]]; then
            error "回滚目标文件类型发生变化，拒绝覆盖：$target"
            failed=1
            continue
        fi
        if [[ -e "$stage/rollback/.$name.absent" ]]; then
            rm -f -- "$target" || failed=1
        elif [[ -f "$stage/rollback/$name" && ! -L "$stage/rollback/$name" ]]; then
            rm -f -- "$target" || failed=1
            mv -- "$stage/rollback/$name" "$target" || failed=1
        else
            error "回滚快照缺失，无法安全恢复：$target"
            failed=1
        fi
    done

    if [[ -f "$stage/rollback/.directory.absent" && ! -L "$stage/rollback/.directory.absent" ]]; then
        if [[ -L "$target_dir" || ( -e "$target_dir" && ! -d "$target_dir" ) ]]; then
            error "回滚时配置目录类型发生变化，拒绝删除：$target_dir"
            failed=1
        elif [[ -d "$target_dir" ]]; then
            if rmdir -- "$target_dir" 2>/dev/null; then
                success '已移除部署期间新建且现已为空的配置目录。'
            else
                warn "配置目录包含未由本次部署管理的其他文件，已保留目录及其内容：$target_dir"
            fi
        fi
    elif [[ -f "$stage/rollback/.directory-metadata" && ! -L "$stage/rollback/.directory-metadata" ]]; then
        IFS=: read -r directory_uid directory_gid directory_mode < "$stage/rollback/.directory-metadata" || failed=1
        if [[ "$directory_uid" =~ ^[0-9]+$ && "$directory_gid" =~ ^[0-9]+$ &&
              "$directory_mode" =~ ^[0-7]{3,4}$ && -d "$target_dir" && ! -L "$target_dir" ]]; then
            chown "$directory_uid:$directory_gid" "$target_dir" || failed=1
            chmod "$directory_mode" "$target_dir" || failed=1
        else
            error "配置目录元数据快照无效，无法安全恢复：$target_dir"
            failed=1
        fi
    else
        error "配置目录元数据快照缺失，无法安全恢复：$target_dir"
        failed=1
    fi

    if (( failed )); then
        error "文件或目录元数据回滚未能完整完成。请从部署前备份恢复：$H2MP_BACKUP_DIR"
        return 1
    fi
    DEPLOY_ROLLBACK_PENDING=0
    success '已恢复部署前的证书、私钥、配置文件及配置目录权限。'
}

install_generated_files() {
    local stage="$1" identity owner group
    identity="$(get_service_identity)" || return 1
    owner="${identity%%:*}"
    group="${identity#*:}"

    snapshot_deployment_targets "$stage" || return 1
    if ! install -d -o root -g "$group" -m 750 "$HY2_CONFIG_DIR" ||
       ! chown root:"$group" "$stage/server.crt" "$stage/server.key" "$stage/config.yaml" ||
       ! chmod 644 "$stage/server.crt" ||
       ! chmod 640 "$stage/server.key" "$stage/config.yaml"; then
        error '准备目标目录或设置暂存文件权限失败，正在取消文件事务。'
        rollback_deployment_targets "$stage" || true
        return 1
    fi

    # Individual renames are atomic; snapshots provide transaction rollback
    # if any later rename or permission operation fails.
    if ! mv -f -- "$stage/server.crt" "$HY2_TLS_CERT" ||
       ! mv -f -- "$stage/server.key" "$HY2_TLS_KEY" ||
       ! mv -f -- "$stage/config.yaml" "$HY2_CONFIG_FILE"; then
        error '安装文件时发生错误，正在回滚已替换文件。'
        rollback_deployment_targets "$stage" || true
        return 1
    fi

    if [[ "$owner" == root ]]; then
        if ! chmod 700 "$HY2_CONFIG_DIR" ||
           ! chmod 600 "$HY2_TLS_KEY" "$HY2_CONFIG_FILE"; then
            error '设置文件权限失败，正在回滚。'
            rollback_deployment_targets "$stage" || true
            return 1
        fi
    fi
    success '证书、私钥和配置文件已安装到 /etc/hysteria。'
}

configure_service() {
    if ! systemctl cat "$HY2_SERVICE" >/dev/null 2>&1; then
        error "未找到官方服务单元：$HY2_SERVICE"
        return 1
    fi
    systemctl daemon-reload || return 1
    if ! systemctl enable "$HY2_SERVICE"; then
        error '设置开机自启动失败。'
        return 1
    fi
    systemctl is-enabled --quiet "$HY2_SERVICE" || {
        error 'systemd 未确认服务已启用开机自启动。'
        return 1
    }
    success 'Hysteria 开机自启动已启用。'

    if ! systemctl restart "$HY2_SERVICE"; then
        error 'Hysteria 服务启动/重启命令失败。'
        systemctl status "$HY2_SERVICE" --no-pager || true
        return 1
    fi
    if ! systemctl is-active --quiet "$HY2_SERVICE"; then
        error 'Hysteria 服务未进入 active 状态。'
        systemctl status "$HY2_SERVICE" --no-pager || true
        return 1
    fi
    success 'Hysteria 服务已启动并处于 active 状态。'
}

prepare_firewall_state() {
    if [[ -L "$H2MP_STATE_DIR" || -L "$H2MP_FIREWALL_STATE" ]]; then
        error '防火墙状态路径存在符号链接，拒绝修改。'
        return 1
    fi
    install -d -o root -g root -m 700 "$H2MP_STATE_DIR" || return 1
    chown root:root "$H2MP_STATE_DIR" || return 1
    chmod 700 "$H2MP_STATE_DIR" || return 1
    if [[ -e "$H2MP_FIREWALL_STATE" && ! -f "$H2MP_FIREWALL_STATE" ]]; then
        error '防火墙状态文件不是普通文件，拒绝修改。'
        return 1
    fi
    if [[ ! -e "$H2MP_FIREWALL_STATE" ]]; then
        install -m 600 /dev/null "$H2MP_FIREWALL_STATE" || return 1
    fi
    chown root:root "$H2MP_FIREWALL_STATE" || return 1
    chmod 600 "$H2MP_FIREWALL_STATE" || return 1
}

record_firewall_rule() {
    local record="$1" state_file="${2:-$H2MP_FIREWALL_STATE}" state_dir tmp
    state_dir="$(dirname -- "$state_file")"
    tmp="$(mktemp "$state_dir/.firewall-state.XXXXXX")" || return 1
    if ! cat "$state_file" > "$tmp" || ! printf '%s\n' "$record" >> "$tmp"; then
        rm -f -- "$tmp"
        return 1
    fi
    if (( EUID == 0 )); then
        chown root:root "$tmp" || { rm -f -- "$tmp"; return 1; }
    fi
    chmod 600 "$tmp" || { rm -f -- "$tmp"; return 1; }
    if ! mv -f -- "$tmp" "$state_file"; then
        rm -f -- "$tmp"
        return 1
    fi
}

configure_firewall() {
    local port="$1" ufw_active=0 firewalld_active=0 zone
    echo
    echo '========== 最后一步：防火墙配置 =========='

    if command -v ufw >/dev/null 2>&1 && ufw status 2>/dev/null | grep -q '^Status: active'; then
        ufw_active=1
    fi
    if command -v firewall-cmd >/dev/null 2>&1 && firewall-cmd --state >/dev/null 2>&1; then
        firewalld_active=1
    fi

    if (( ufw_active && firewalld_active )); then
        warn 'UFW 和 firewalld 同时处于活动状态；为避免重复或冲突修改，本次不自动调整防火墙。'
        return 1
    fi
    if (( ! ufw_active && ! firewalld_active )); then
        warn '未发现正在运行的 UFW 或 firewalld。管理器不会自动安装防火墙或修改 nftables/iptables。'
        return 1
    fi

    if ! confirm "是否放行 UDP $port 端口？"; then
        warn '用户跳过防火墙配置。请自行确认主机和云端 UDP 端口规则。'
        return 2
    fi

    prepare_firewall_state || return 1

    if (( ufw_active )); then
        if ufw status | grep -E "(^|[[:space:]])${port}/udp([[:space:]]|$).*ALLOW" | grep -vq 'ALLOW OUT'; then
            info "UFW 已存在 UDP $port 入站放行规则，不重复添加，也不认领该规则。"
            return 0
        fi
        ufw allow "$port/udp" comment 'h2manager-managed' || {
            error 'UFW 添加规则失败。'
            return 1
        }
        if ! record_firewall_rule "ufw|$port"; then
            error 'UFW 规则已添加，但所有权记录写入失败；正在尝试撤销刚添加的规则。'
            if ufw --force delete allow "$port/udp" comment 'h2manager-managed' >/dev/null 2>&1; then
                warn '已撤销本次添加的 UFW 规则。'
            else
                warn '无法自动撤销刚添加的 UFW 规则，请手动检查并删除带 h2manager-managed 注释的规则。'
            fi
            return 1
        fi
        success "UFW 已放行 UDP $port，并记录为管理器创建的规则。"
        return 0
    fi

    local active_output active_zone
    local -a active_zones=()
    active_output="$(firewall-cmd --get-active-zones)" || return 1
    while IFS= read -r active_zone; do
        [[ -n "$active_zone" && ! "$active_zone" =~ ^[[:space:]] ]] && active_zones+=( "$active_zone" )
    done <<< "$active_output"
    if (( ${#active_zones[@]} > 1 )); then
        warn "检测到多个 firewalld 活动区域（${active_zones[*]}），无法安全判断应修改哪个区域。"
        return 1
    elif (( ${#active_zones[@]} == 1 )); then
        zone="${active_zones[0]}"
    else
        zone="$(firewall-cmd --get-default-zone)" || return 1
    fi
    if firewall-cmd --zone="$zone" --query-port="$port/udp" >/dev/null 2>&1; then
        info "firewalld 区域 $zone 已存在 UDP $port 放行规则，不重复添加，也不认领该规则。"
        return 0
    fi
    firewall-cmd --zone="$zone" --permanent --add-port="$port/udp" || {
        error 'firewalld 添加永久规则失败。'
        return 1
    }
    if ! firewall-cmd --reload; then
        warn 'firewalld reload 失败，尝试撤销刚添加的永久规则。'
        firewall-cmd --zone="$zone" --permanent --remove-port="$port/udp" >/dev/null 2>&1 || true
        firewall-cmd --reload >/dev/null 2>&1 || true
        return 1
    fi
    if ! firewall-cmd --zone="$zone" --query-port="$port/udp" >/dev/null 2>&1; then
        error 'firewalld reload 后未能验证 UDP 规则。'
        return 1
    fi
    if ! record_firewall_rule "firewalld|$zone|$port"; then
        error 'firewalld 规则已添加，但所有权记录写入失败；正在尝试撤销刚添加的规则。'
        if firewall-cmd --zone="$zone" --permanent --remove-port="$port/udp" &&
           firewall-cmd --reload &&
           ! firewall-cmd --zone="$zone" --query-port="$port/udp" >/dev/null 2>&1; then
            warn '已撤销本次添加的 firewalld 规则。'
        else
            warn '无法确认 firewalld 规则已撤销，请手动检查对应区域。'
        fi
        return 1
    fi
    success "firewalld 区域 $zone 已放行 UDP $port，并记录管理器所有权。"
}

show_deployment_result() {
    local host="$1" port="$2" password="$3" fingerprint="$4" name="$5"
    local uri_host encoded_password encoded_name encoded_fingerprint link
    if [[ "$host" == *:* ]]; then uri_host="[$host]"; else uri_host="$host"; fi
    encoded_password="$(percent_encode "$password")"
    encoded_name="$(percent_encode "$name")"
    encoded_fingerprint="$(percent_encode "$fingerprint")"
    link="hysteria2://${encoded_password}@${uri_host}:${port}/?insecure=1&pinSHA256=${encoded_fingerprint}#${encoded_name}"

    echo
    echo '========== Hysteria 2 部署结果 =========='
    printf '服务状态：'
    if systemctl is-active --quiet "$HY2_SERVICE"; then
        printf 'active\n'
    else
        printf '未运行\n'
    fi
    printf '开机自启动：'
    systemctl is-enabled "$HY2_SERVICE" 2>/dev/null || true
    printf '服务器地址：%s\n' "$host"
    printf 'UDP 端口：%s\n' "$port"
    printf 'TLS 证书：%s\n' "$HY2_TLS_CERT"
    printf 'TLS SHA-256 指纹：%s\n' "$fingerprint"
    printf '客户端链接：\n%s\n' "$link"
    echo
    warn '客户端链接包含认证密码，请勿公开分享；建议立即复制并妥善保存。'
    warn '自签证书使用 insecure=1 与 pinSHA256 指纹固定；请勿删除或随意更换证书。'
    warn 'Oracle Cloud 的 VCN Security List/NSG 仍需单独放行相同 UDP 端口，本脚本不会修改云端规则。'
}

one_click_deploy() {
    local listen port san_ip password host name stage fingerprint
    local firewall_rc=0

    environment_preflight || return 1

    echo
    echo '========== 一键部署参数 =========='
    read -r -p '监听地址 [默认 :443]：' listen || return 1
    listen="${listen:-:443}"
    validate_listen_address "$listen" || {
        error '监听地址格式不支持。请使用 :443、0.0.0.0:443 或 [::]:443 形式。'
        return 1
    }
    port="${listen##*:}"

    read -r -p '证书 SAN 公网 IP（可留空）：' san_ip || return 1
    if [[ -n "$san_ip" ]]; then
        validate_san_ip "$san_ip" || {
            error 'SAN 地址不是有效的 IPv4/IPv6 格式。'
            return 1
        }
    fi

    read -r -s -p '客户端认证密码（直接回车自动生成 16 位随机密码）：' password || return 1
    printf '\n'
    if [[ -z "$password" ]]; then
        password="$(generate_random_password)" || return 1
        success '已生成 16 位安全随机密码。'
    else
        [[ "$password" != *$'\n'* && "$password" != *$'\r'* ]] || return 1
        info '已使用手动输入的客户端认证密码。'
    fi

    read -r -p '客户端连接地址（公网 IP 或域名）：' host || return 1
    validate_server_host "$host" || {
        error '服务器地址格式不正确。IPv6 请填写不带方括号的地址。'
        return 1
    }
    read -r -p '节点名称 [默认 Hysteria-2]：' name || return 1
    name="${name:-Hysteria-2}"
    [[ "$name" != *$'\n'* && "$name" != *$'\r'* ]] || return 1

    if [[ -d "$HY2_CONFIG_DIR" ]]; then
        warn "检测到现有目录 $HY2_CONFIG_DIR。部署会覆盖其中的 config.yaml、server.crt 和 server.key。"
        confirm '是否继续？继续前会完整备份整个 /etc/hysteria 目录' || {
            info '用户取消部署。'
            return 0
        }
    fi

    backup_hysteria_directory || return 1

    ensure_hysteria_installed || return 1

    # Installer may create its example config. The earlier backup is retained.
    if [[ -e "$HY2_CONFIG_DIR" && ! -d "$HY2_CONFIG_DIR" ]]; then
        error "$HY2_CONFIG_DIR 已存在但不是目录。"
        return 1
    fi
    if [[ -L "$HY2_CONFIG_DIR" ]]; then
        error "$HY2_CONFIG_DIR 是符号链接，拒绝写入。"
        return 1
    fi
    if [[ -L "$H2MP_STATE_DIR" || ( -e "$H2MP_STATE_DIR" && ! -d "$H2MP_STATE_DIR" ) ]]; then
        error "管理器状态目录不安全：$H2MP_STATE_DIR"
        return 1
    fi
    install -d -o root -g root -m 700 "$H2MP_STATE_DIR" || return 1
    stage="$(mktemp -d "$H2MP_STATE_DIR/deploy.XXXXXX")" || return 1
    ACTIVE_STAGE="$stage"
    chmod 700 "$stage" || {
        cleanup_active_stage
        ACTIVE_STAGE=''
        return 1
    }

    if ! generate_self_signed_certificate "$san_ip" "$stage"; then
        cleanup_active_stage
        ACTIVE_STAGE=''
        return 1
    fi
    if ! write_hysteria_config "$listen" "$password" "$stage"; then
        cleanup_active_stage
        ACTIVE_STAGE=''
        return 1
    fi
    if ! validate_generated_config "$stage/config.yaml" "$listen" "$password"; then
        error '配置校验失败，未替换现有配置。'
        cleanup_active_stage
        ACTIVE_STAGE=''
        return 1
    fi

    if ! fingerprint="$(get_certificate_fingerprint "$stage/server.crt")"; then
        cleanup_active_stage
        ACTIVE_STAGE=''
        return 1
    fi

    if ! capture_previous_service_state; then
        cleanup_active_stage
        ACTIVE_STAGE=''
        return 1
    fi

    if ! install_generated_files "$stage"; then
        error "文件安装未完成。部署前备份位于：$H2MP_BACKUP_DIR"
        cleanup_active_stage
        ACTIVE_STAGE=''
        return 1
    fi
    printf '\n客户端认证密码（请立即保存）：%s\n' "$password"
    printf 'TLS SHA-256 指纹：%s\n' "$fingerprint"

    if ! configure_service; then
        error '服务启动验证失败，正在恢复部署前的配置文件。'
        rollback_deployment_targets "$stage" || true
        restore_previous_service_state
        error '配置文件已尝试回滚；部署前完整备份仍保留。请检查 systemctl status/journalctl。'
        cleanup_active_stage
        ACTIVE_STAGE=''
        return 1
    fi

    # Service validation succeeded; rollback snapshots are no longer needed.
    DEPLOY_ROLLBACK_PENDING=0
    SERVICE_STATE_CAPTURED=0
    rm -rf -- "$stage"
    ACTIVE_STAGE=''

    # Firewall is deliberately last; a firewall failure does not uninstall
    # Hysteria or delete the newly generated configuration and certificates.
    if configure_firewall "$port"; then
        firewall_rc=0
    else
        firewall_rc=$?
        if (( firewall_rc == 2 )); then
            warn '已跳过防火墙修改。'
        else
            warn '防火墙配置未完成；Hysteria 服务仍保持已启动状态。'
        fi
    fi

    show_deployment_result "$host" "$port" "$password" "$fingerprint" "$name"
    if (( firewall_rc == 0 )); then
        success '一键部署流程已完成。'
    else
        warn 'Hysteria 已部署并启动，但防火墙步骤未完成；请手动核对主机防火墙及云端 UDP 规则。'
    fi
}

environment_preflight() {
    echo
    echo '========== 部署环境预检 =========='
    check_supported_os || return 1
    check_runtime_dependencies || return 1
    openssl version || return 1
    check_random_generator || return 1

    if [[ -x "$HY2_BINARY" ]]; then
        info "检测到 Hysteria 二进制：$HY2_BINARY"
    else
        info '尚未检测到 Hysteria 二进制。'
    fi
    if systemctl cat "$HY2_SERVICE" >/dev/null 2>&1; then
        info "检测到官方服务单元：$HY2_SERVICE"
    else
        info '尚未检测到官方 Hysteria 服务单元。'
    fi
    if [[ -s "$HY2_CONFIG_FILE" ]]; then
        warn "检测到现有配置：$HY2_CONFIG_FILE；部署前将提示备份和覆盖。"
    else
        info '未检测到非空配置文件。'
    fi
    success '环境预检完成。'
}

show_main_menu() {
    clear 2>/dev/null || true
    echo '=========================================='
    echo '       Hysteria 2 Manager（纯 Shell）'
    echo "                 v$H2MP_VERSION"
    echo '=========================================='
    echo '1. 一键部署 Hysteria 2'
    echo '2. 部署环境预检'
    echo '0. 退出'
    echo '------------------------------------------'
}

main() {
    require_root || exit 1
    while true; do
        show_main_menu
        local choice
        read -r -p '请选择：' choice || break
        case "$choice" in
            1)
                one_click_deploy || warn '一键部署未完全完成；管理器保持运行。'
                pause
                ;;
            2)
                environment_preflight || warn '环境预检未通过；管理器保持运行。'
                pause
                ;;
            0)
                info '已退出。'
                return 0
                ;;
            *)
                warn '无效选项，请重新选择。'
                pause
                ;;
        esac
    done
}

if [[ "${BASH_SOURCE[0]}" == "$0" ]]; then
    main "$@"
fi
