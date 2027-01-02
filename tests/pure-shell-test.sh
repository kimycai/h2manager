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
