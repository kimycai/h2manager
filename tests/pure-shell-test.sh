#!/usr/bin/env bash
set -Eeuo pipefail

ROOT_DIR="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd)"
# shellcheck source=../h2manager-pure.sh
source "$ROOT_DIR/h2manager-pure.sh"

assert_ok() {
    local label="$1"
    shift
    if "$@"; then
        printf '[通过] %s\n' "$label"
    else
        printf '[失败] %s\n' "$label" >&2
        exit 1
    fi
}

assert_eq() {
    local label="$1" expected="$2" actual="$3"
    if [[ "$expected" == "$actual" ]]; then
        printf '[通过] %s\n' "$label"
    else
        printf '[失败] %s：期望 <%s>，实际 <%s>\n' "$label" "$expected" "$actual" >&2
        exit 1
    fi
}

assert_ok '有效端口 443' validate_port 443
assert_ok '最大有效端口 65535' validate_port 65535
if validate_port 0; then echo '[失败] 端口 0 不应通过' >&2; exit 1; fi
if validate_port 65536; then echo '[失败] 端口 65536 不应通过' >&2; exit 1; fi
assert_ok '默认监听地址' validate_listen_address ':443'
assert_ok 'IPv4 监听地址' validate_listen_address '0.0.0.0:8443'
assert_ok 'IPv6 监听地址' validate_listen_address '[::]:443'
if validate_listen_address 'example.com:443'; then echo '[失败] 不支持的监听地址不应通过' >&2; exit 1; fi
assert_ok '有效 IPv4 SAN' validate_san_ip '203.0.113.10'
assert_ok '有效 IPv6 SAN' validate_san_ip '2001:db8::10'
if validate_san_ip '999.1.1.1'; then echo '[失败] 无效 IPv4 SAN 不应通过' >&2; exit 1; fi
assert_ok '域名连接地址' validate_server_host 'node.example.com'
assert_ok 'IPv6 连接地址' validate_server_host '2001:db8::10'
if validate_server_host 'bad host.example'; then echo '[失败] 含空格主机名不应通过' >&2; exit 1; fi
assert_eq 'YAML 单引号转义' "'abc''def'" "$(yaml_quote_single "abc'def")"
assert_eq '空 YAML 字符串转义' "''" "$(yaml_quote_single '')"
assert_eq 'URI 百分号编码' 'A%20b%40c%3A' "$(percent_encode 'A b@c:')"
password="$(generate_random_password)"
[[ "$password" =~ ^[A-Za-z0-9]{16}$ ]] || { echo '[失败] 随机密码格式不正确' >&2; exit 1; }
printf '[通过] 16 位安全随机密码生成\n'

tmp_dir="$(mktemp -d)"
trap 'rm -rf -- "$tmp_dir"' EXIT
openssl req -x509 -newkey rsa:2048 -sha256 -nodes -days 1 \
    -keyout "$tmp_dir/key.pem" -out "$tmp_dir/cert.pem" \
    -subj '/CN=unit-test' >/dev/null 2>&1
fingerprint="$(get_certificate_fingerprint "$tmp_dir/cert.pem")"
[[ "$fingerprint" =~ ^([A-Fa-f0-9]{2}:){31}[A-Fa-f0-9]{2}$ ]] || {
    echo '[失败] SHA-256 指纹格式不正确' >&2
    exit 1
}
encoded_fingerprint="$(percent_encode "$fingerprint")"
[[ "$encoded_fingerprint" == *'%3A'* ]] || {
    echo '[失败] 指纹 URI 编码不正确' >&2
    exit 1
}
printf '[通过] SHA-256 证书指纹读取及 URI 编码\n'

# Deployment rollback must restore both file contents and the config
# directory's original owner/group/mode, including targets that did not exist.
test_config_dir="$tmp_dir/config-rollback"
test_stage="$tmp_dir/deploy-stage"
install -d -m 751 "$test_config_dir" "$test_stage"
test_config_owner="$(stat -c '%u:%g' "$test_config_dir")"
printf 'original certificate\n' > "$test_config_dir/server.crt"
printf 'original private key\n' > "$test_config_dir/server.key"
chmod 640 "$test_config_dir/server.key"
snapshot_deployment_targets "$test_stage" "$test_config_dir"
chmod 700 "$test_config_dir"
printf 'replacement certificate\n' > "$test_config_dir/server.crt"
printf 'replacement private key\n' > "$test_config_dir/server.key"
printf 'new config\n' > "$test_config_dir/config.yaml"
rollback_deployment_targets "$test_stage" "$test_config_dir"
assert_eq '部署回滚恢复原证书内容' 'original certificate' "$(cat "$test_config_dir/server.crt")"
assert_eq '部署回滚恢复原私钥内容' 'original private key' "$(cat "$test_config_dir/server.key")"
[[ ! -e "$test_config_dir/config.yaml" ]] || {
    echo '[失败] 部署回滚未删除原本不存在的配置文件' >&2
    exit 1
}
assert_eq '部署回滚恢复配置目录属主和属组' "$test_config_owner" "$(stat -c '%u:%g' "$test_config_dir")"
[[ "$(stat -c '%a' "$test_config_dir")" == 751 ]] || {
    echo '[失败] 部署回滚未恢复配置目录权限' >&2
    exit 1
}
[[ "$(stat -c '%a' "$test_config_dir/server.key")" == 640 ]] || {
    echo '[失败] 部署回滚未恢复私钥权限' >&2
    exit 1
}
printf '[通过] 部署回滚恢复文件、缺失状态及目录元数据\n'

# An official installer may have created an example config. A failed manager
# deployment must restore that exact file and the directory's original mode.
test_sample_dir="$tmp_dir/config-sample"
test_sample_stage="$tmp_dir/sample-stage"
install -d -m 755 "$test_sample_dir" "$test_sample_stage"
printf 'official installer example config\n' > "$test_sample_dir/config.yaml"
snapshot_deployment_targets "$test_sample_stage" "$test_sample_dir"
chmod 700 "$test_sample_dir"
printf 'manager replacement config\n' > "$test_sample_dir/config.yaml"
rollback_deployment_targets "$test_sample_stage" "$test_sample_dir"
assert_eq '回滚恢复官方安装器示例配置' 'official installer example config' "$(cat "$test_sample_dir/config.yaml")"
assert_eq '回滚恢复示例配置目录原始权限' '755' "$(stat -c '%a' "$test_sample_dir")"

# If the directory did not exist at snapshot time, rollback removes only
# manager-owned target files and removes the directory only when empty.
test_absent_dir="$tmp_dir/config-absent"
test_absent_stage="$tmp_dir/absent-stage"
install -d -m 700 "$test_absent_stage"
snapshot_deployment_targets "$test_absent_stage" "$test_absent_dir"
install -d -m 750 "$test_absent_dir"
printf 'temporary config\n' > "$test_absent_dir/config.yaml"
printf 'temporary cert\n' > "$test_absent_dir/server.crt"
rollback_deployment_targets "$test_absent_stage" "$test_absent_dir"
[[ ! -e "$test_absent_dir" ]] || {
    echo '[失败] 回滚未移除本次部署新建的空配置目录' >&2
    exit 1
}
printf '[通过] 回滚恢复部署前不存在的配置目录\n'

# Untracked files created by the official installer or another process are
# never recursively deleted during rollback.
test_preserve_dir="$tmp_dir/config-preserve"
test_preserve_stage="$tmp_dir/preserve-stage"
install -d -m 755 "$test_preserve_stage"
snapshot_deployment_targets "$test_preserve_stage" "$test_preserve_dir"
install -d -m 750 "$test_preserve_dir"
printf 'manager config\n' > "$test_preserve_dir/config.yaml"
printf 'installer auxiliary file\n' > "$test_preserve_dir/installer-note"
rollback_deployment_targets "$test_preserve_stage" "$test_preserve_dir"
assert_eq '回滚保留非管理器创建的辅助文件' 'installer auxiliary file' "$(cat "$test_preserve_dir/installer-note")"
printf '[通过] 回滚不递归删除非管理器文件\n'

# Refuse to follow a replaced config-directory symlink during rollback.
test_link_target="$tmp_dir/external-target"
test_link_stage="$tmp_dir/link-stage"
install -d -m 700 "$test_link_stage" "$test_link_target"
snapshot_deployment_targets "$test_link_stage" "$tmp_dir/config-link"
printf 'external sentinel\n' > "$test_link_target/config.yaml"
ln -s "$test_link_target" "$tmp_dir/config-link"
if rollback_deployment_targets "$test_link_stage" "$tmp_dir/config-link"; then
    echo '[失败] 回滚不应跟随被替换为符号链接的配置目录' >&2
    exit 1
fi
assert_eq '回滚拒绝跟随目录符号链接' 'external sentinel' "$(cat "$test_link_target/config.yaml")"
rm -f -- "$tmp_dir/config-link"
printf '[通过] 回滚拒绝目录符号链接并保护外部目标\n'

# Mock systemctl to verify rollback restores the original active and
# enablement states without touching the host service manager.
SYSTEMCTL_TEST_ACTIVE='inactive'
SYSTEMCTL_TEST_ENABLED='disabled'
SYSTEMCTL_TEST_STATIC=0
systemctl() {
    case "$1" in
        is-active)
            if [[ "${2:-}" == --quiet ]]; then
                [[ "$SYSTEMCTL_TEST_ACTIVE" == active ]]
            else
                printf '%s\n' "$SYSTEMCTL_TEST_ACTIVE"
            fi
            ;;
        is-enabled)
            printf '%s\n' "$SYSTEMCTL_TEST_ENABLED"
            ;;
        enable)
            if [[ "${2:-}" == --runtime ]]; then
                SYSTEMCTL_TEST_ENABLED='enabled-runtime'
            else
                SYSTEMCTL_TEST_ENABLED='enabled'
            fi
            ;;
        disable)
            if (( SYSTEMCTL_TEST_STATIC )); then
                SYSTEMCTL_TEST_ENABLED='static'
            else
                SYSTEMCTL_TEST_ENABLED='disabled'
            fi
            ;;
        restart) SYSTEMCTL_TEST_ACTIVE='active' ;;
        stop) SYSTEMCTL_TEST_ACTIVE='inactive' ;;
        *) return 1 ;;
    esac
}

SERVICE_STATE_CAPTURED=0
SYSTEMCTL_TEST_ACTIVE='active'
SYSTEMCTL_TEST_ENABLED='disabled'
capture_previous_service_state
assert_eq '捕获原服务运行状态' '1' "$PREVIOUS_SERVICE_ACTIVE"
assert_eq '捕获原自启动关闭状态' 'disabled' "$PREVIOUS_SERVICE_ENABLED"
SYSTEMCTL_TEST_ENABLED='enabled'
SYSTEMCTL_TEST_ACTIVE='inactive'
restore_previous_service_state
assert_eq '回滚恢复原服务运行状态' 'active' "$SYSTEMCTL_TEST_ACTIVE"
assert_eq '回滚保留原自启动关闭状态' 'disabled' "$SYSTEMCTL_TEST_ENABLED"
printf '[通过] 服务运行中且自启动关闭时的状态回滚\n'

SERVICE_STATE_CAPTURED=0
SYSTEMCTL_TEST_ACTIVE='inactive'
SYSTEMCTL_TEST_ENABLED='enabled'
capture_previous_service_state
PREVIOUS_SERVICE_ENABLED='enabled-runtime'
SYSTEMCTL_TEST_ENABLED='enabled'
restore_previous_service_state
assert_eq '回滚恢复 enabled-runtime 状态' 'enabled-runtime' "$SYSTEMCTL_TEST_ENABLED"
assert_eq '回滚保持原服务停止状态' 'inactive' "$SYSTEMCTL_TEST_ACTIVE"
printf '[通过] enabled-runtime 与停止状态回滚\n'

SERVICE_STATE_CAPTURED=0
SYSTEMCTL_TEST_ENABLED='masked'
if capture_previous_service_state; then
    echo '[失败] masked 服务状态不应允许部署' >&2
    exit 1
fi
printf '[通过] masked 服务状态拒绝部署\n'

SERVICE_STATE_CAPTURED=0
SYSTEMCTL_TEST_ENABLED='static'
if capture_previous_service_state; then
    echo '[失败] static 服务状态不应允许部署' >&2
    exit 1
fi
SYSTEMCTL_TEST_ENABLED='disabled'
SYSTEMCTL_TEST_ACTIVE='activating'
if capture_previous_service_state; then
    echo '[失败] 服务正在切换状态时不应允许部署' >&2
    exit 1
fi
SYSTEMCTL_TEST_ACTIVE='inactive'
unset -f systemctl
printf '[通过] 不支持的自启动及运行状态拒绝部署\n'

# The official installer may only be invoked from a completely absent
# installation state. Partial binary/unit states must be rejected.
assert_ok '完整安装组件状态通过' validate_hysteria_component_state 1 1
if validate_hysteria_component_state 1 0; then
    echo '[失败] 只有二进制而缺少服务单元时必须拒绝自动安装' >&2
    exit 1
fi
if validate_hysteria_component_state 0 1; then
    echo '[失败] 只有服务单元而缺少二进制时必须拒绝自动安装' >&2
    exit 1
fi
if validate_hysteria_component_state 0 0; then
    echo '[失败] 全新安装状态应返回“未安装”而不是完整安装' >&2
    exit 1
else
    component_state_rc=$?
    assert_eq '全新安装状态使用专用返回码' '2' "$component_state_rc"
fi
printf '[通过] 官方安装器调用前的完整性状态门禁\\n'

# Existing service units must resolve to a real system unit file with
# the expected Hysteria ExecStart. Mock systemctl only; no host unit is read.
unit_test_dir="$tmp_dir/systemd-units"
install -d -m 755 "$unit_test_dir"
cat > "$unit_test_dir/hysteria-server.service" <<EOF
[Unit]
Description=Hysteria Server Service (config.yaml)
[Service]
ExecStart=$HY2_BINARY server --config $HY2_CONFIG_FILE
User=hysteria
Group=hysteria
[Install]
WantedBy=multi-user.target
EOF
SYSTEMCTL_TEST_FRAGMENT="$unit_test_dir/hysteria-server.service"
systemctl() {
    case "$1" in
        show)
            case "${2:-}" in
                "$HY2_SERVICE")
                    case "${3:-}" in
                        --property=FragmentPath)
                            printf '%s\\n' "$SYSTEMCTL_TEST_FRAGMENT"
                            ;;
                        --property=User)
                            printf 'hysteria\\n'
                            ;;
                        *) return 1 ;;
                    esac
                    ;;
                *) return 1 ;;
            esac
            ;;
        *) return 1 ;;
    esac
}
assert_ok '识别受支持目录中的官方格式 unit 文件' validate_hysteria_unit_file "$SYSTEMCTL_TEST_FRAGMENT" "$unit_test_dir"
sed -i 's#ExecStart=.*#ExecStart=/usr/bin/false#' "$SYSTEMCTL_TEST_FRAGMENT"
if validate_hysteria_unit_file "$SYSTEMCTL_TEST_FRAGMENT" "$unit_test_dir"; then
    echo '[失败] 非预期 ExecStart 的 unit 文件必须拒绝' >&2
    exit 1
fi
sed -i "s#ExecStart=.*#ExecStart=$HY2_BINARY server --config $HY2_CONFIG_FILE#" "$SYSTEMCTL_TEST_FRAGMENT"
SYSTEMCTL_TEST_FRAGMENT='/tmp/third-party/hysteria-server.service'
if validate_hysteria_unit_file "$SYSTEMCTL_TEST_FRAGMENT" /tmp; then
    echo '[失败] 非系统单元目录中的 unit 文件必须拒绝' >&2
    exit 1
fi
SYSTEMCTL_TEST_FRAGMENT='/dev/null'
if validate_hysteria_service_unit; then
    echo '[失败] masked unit 必须拒绝' >&2
    exit 1
fi
unset -f systemctl
printf '[通过] systemd FragmentPath、官方 ExecStart 与 masked 状态验证\\n'

# Service identity must honor both systemd User= and Group= directives.
# Mock systemctl, id, and getent so these tests never inspect host accounts.
MOCK_SERVICE_USER='hysteria'
MOCK_SERVICE_GROUP='hysteria'
systemctl() {
    [[ "$1" == show && "$2" == "$HY2_SERVICE" ]] || return 1
    case "$3" in
        --property=User) printf '%s\\n' "$MOCK_SERVICE_USER" ;;
        --property=Group) printf '%s\\n' "$MOCK_SERVICE_GROUP" ;;
        *) return 1 ;;
    esac
}
id() {
    if [[ "$1" == -gn ]]; then
        [[ "$2" == hysteria ]] && { printf 'hysteria\\n'; return 0; }
        [[ "$2" == root ]] && { printf 'root\\n'; return 0; }
        return 1
    fi
    case "$1" in hysteria|root) return 0 ;; *) return 1 ;; esac
}
getent() {
    [[ "$1" == group ]] || return 1
    case "$2" in hysteria|root|proxy|custom) printf '%s:x:1000:\\n' "$2"; return 0 ;; *) return 2 ;; esac
}
assert_eq '官方服务身份读取 hysteria 用户及组' 'hysteria:hysteria' "$(get_service_identity)"
MOCK_SERVICE_GROUP='proxy'
assert_eq '显式 Group= 覆盖用户主组' 'hysteria:proxy' "$(get_service_identity)"
MOCK_SERVICE_USER='root'
MOCK_SERVICE_GROUP='custom'
assert_eq 'root 用户仍尊重显式 Group=' 'root:custom' "$(get_service_identity)"
MOCK_SERVICE_GROUP=''
assert_eq '未指定 Group= 时回退到用户主组' 'root:root' "$(get_service_identity)"
MOCK_SERVICE_USER='missing-user'
if get_service_identity; then
    echo '[失败] 不存在的服务用户必须拒绝' >&2
    exit 1
fi
MOCK_SERVICE_USER='hysteria'
MOCK_SERVICE_GROUP='missing-group'
if get_service_identity; then
    echo '[失败] 不存在的服务组必须拒绝' >&2
    exit 1
fi
MOCK_SERVICE_GROUP='bad group'
if get_service_identity; then
    echo '[失败] 含空格的服务组名称必须拒绝' >&2
    exit 1
fi
unset -f systemctl id getent
printf '[通过] systemd User/Group 服务身份识别及异常拒绝\\n'

# An existing but unparseable/masked unit path is still a collision;
# it must not be mistaken for a completely absent installation.
MOCK_UNIT_PRESENT=0
get_hysteria_fragment_path() { return 1; }
SYSTEMCTL_TEST_FRAGMENT="$unit_test_dir/hysteria-server.service"
rm -f -- "$SYSTEMCTL_TEST_FRAGMENT"
if hysteria_service_fragment_present "$unit_test_dir"; then
    echo '[失败] 没有 unit 文件时不应检测为组件存在' >&2
    exit 1
fi
printf 'unparseable unit placeholder\\n' > "$unit_test_dir/hysteria-server@.service"
if ! hysteria_service_fragment_present "$unit_test_dir"; then
    echo '[失败] systemctl 无法解析但实际存在的模板 unit 文件必须视为冲突' >&2
    exit 1
fi
rm -f -- "$unit_test_dir/hysteria-server@.service"
unset -f get_hysteria_fragment_path
printf '[通过] 无法解析的残留 unit 文件冲突检测\\n'

# Exercise the complete installation-state decision with mocked probes
# and installer calls. Partial states must never invoke the installer.
MOCK_BINARY_PRESENT=0
MOCK_UNIT_PRESENT=0
MOCK_INSTALL_CALLS=0
MOCK_VERIFY_CALLS=0
hysteria_binary_path_present() { (( MOCK_BINARY_PRESENT == 1 )); }
get_hysteria_fragment_path() {
    (( MOCK_UNIT_PRESENT == 1 )) || return 1
    printf '/tmp/mock-hysteria-server.service'
}
verify_hysteria_installation() { (( MOCK_VERIFY_CALLS += 1 )); }
download_and_install_hysteria() { (( MOCK_INSTALL_CALLS += 1 )); }
if ! ensure_hysteria_installed; then
    echo '[失败] 全新状态应调用官方安装器' >&2
    exit 1
fi
assert_eq '全新状态不会误判为已安装' '0' "$MOCK_VERIFY_CALLS"
assert_eq '全新状态进入官方安装器' '1' "$MOCK_INSTALL_CALLS"

MOCK_INSTALL_CALLS=0
MOCK_BINARY_PRESENT=1
MOCK_UNIT_PRESENT=0
if ensure_hysteria_installed; then
    echo '[失败] 只有二进制时必须拒绝继续部署' >&2
    exit 1
fi
assert_eq '只有二进制时不调用安装器' '0' "$MOCK_INSTALL_CALLS"

MOCK_BINARY_PRESENT=0
MOCK_UNIT_PRESENT=1
if ensure_hysteria_installed; then
    echo '[失败] 只有 unit 时必须拒绝继续部署' >&2
    exit 1
fi
assert_eq '只有 unit 时不调用安装器' '0' "$MOCK_INSTALL_CALLS"

MOCK_BINARY_PRESENT=1
MOCK_UNIT_PRESENT=1
if ! ensure_hysteria_installed; then
    echo '[失败] 两个组件完整时应通过验证' >&2
    exit 1
fi
assert_eq '完整组件状态调用完整性验证' '1' "$MOCK_VERIFY_CALLS"
assert_eq '完整组件状态不重复调用安装器' '0' "$MOCK_INSTALL_CALLS"
unset -f hysteria_binary_path_present get_hysteria_fragment_path
unset -f verify_hysteria_installation download_and_install_hysteria
printf '[通过] 安装状态门禁集成测试：全新、半安装及完整状态\\n'

# Firewall ownership records must preserve prior entries and use the atomic
# replacement helper rather than direct append operations.
test_state_dir="$tmp_dir/state"
test_state_file="$test_state_dir/firewall-managed.rules"
install -d -m 700 "$test_state_dir"
printf 'ufw|53\n' > "$test_state_file"
chmod 600 "$test_state_file"
record_firewall_rule 'firewalld|public|443' "$test_state_file"
assert_eq '防火墙所有权记录保留旧条目并追加新条目' \
    $'ufw|53\nfirewalld|public|443' "$(cat "$test_state_file")"
[[ "$(stat -c '%a' "$test_state_file")" == 600 ]] || {
    echo '[失败] 防火墙所有权记录权限不是 600' >&2
    exit 1
}
printf '[通过] 防火墙所有权记录原子替换及权限检查\n'
echo '全部纯 Shell 单元测试通过。'
