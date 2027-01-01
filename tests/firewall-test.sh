#!/usr/bin/env bash
# Isolated firewall regression tests. No host firewall is modified.
set -Eeuo pipefail
ROOT="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd)"
TMP="$(mktemp -d)"
trap 'rm -rf -- "$TMP"' EXIT
if (( EUID != 0 )); then exec sudo -E bash "$0" "$@"; fi

BIN="$TMP/bin"; DATA="$TMP/data"; STATE="$TMP/state"
mkdir -p "$BIN" "$DATA"
export MOCK_UFW_RULES="$DATA/ufw.rules"
export MOCK_FD_RULES="$DATA/firewalld.rules"
export MOCK_FD_ZONE="$DATA/zone"
: > "$MOCK_UFW_RULES"; : > "$MOCK_FD_RULES"; echo public > "$MOCK_FD_ZONE"

cat > "$BIN/ufw" <<'EOF'
#!/usr/bin/env bash
set -Eeuo pipefail
render() {
  local numbered="$1" n=0 p fam kind line
  while IFS='|' read -r p fam kind; do
    [[ -n "$p" ]] || continue
    ((n+=1)); line="$p/udp"
    [[ "$fam" == v6 ]] && line+=" (v6)"
    line+=" ALLOW IN Anywhere"
    [[ "$fam" == v6 ]] && line+=" (v6)"
    [[ "$kind" == managed ]] && line+=" # h2manager-managed"
    if [[ "$numbered" == yes ]]; then printf '[ %d] %s\n' "$n" "$line"; else echo "$line"; fi
  done < "$MOCK_UFW_RULES"
}
case "$1" in
 status) echo 'Status: active'; [[ "${2:-}" == numbered ]] && render yes || render no ;;
 allow)
   p="${2%/udp}"
   [[ "${3:-}" == comment && "${4:-}" == h2manager-managed ]]
   printf '%s|v4|managed\n%s|v6|managed\n' "$p" "$p" >> "$MOCK_UFW_RULES"
   ;;
 --force)
   [[ "${2:-}" == delete ]]
   awk -F'|' -v n="$3" 'NR!=n' "$MOCK_UFW_RULES" > "$MOCK_UFW_RULES.tmp"
   mv "$MOCK_UFW_RULES.tmp" "$MOCK_UFW_RULES"
   ;;
 *) exit 2 ;;
esac
EOF
chmod +x "$BIN/ufw"

cat > "$BIN/firewall-cmd" <<'EOF'
#!/usr/bin/env bash
set -Eeuo pipefail
[[ "$1" == --state ]] && { echo running; exit 0; }
[[ "$1" == --get-default-zone ]] && { cat "$MOCK_FD_ZONE"; exit 0; }
[[ "$1" == --reload ]] && { [[ "${MOCK_FD_FAIL_RELOAD:-0}" != 1 ]]; exit $?; }
zone="" op=""
for a in "$@"; do
  [[ "$a" == --zone=* ]] && zone="${a#--zone=}"
  [[ "$a" == --query-port=* || "$a" == --add-port=* || "$a" == --remove-port=* ]] && op="$a"
done
[[ "$1" == --permanent && -n "$zone" && -n "$op" ]] || exit 2
port="${op#*=}"
case "$op" in
 --query-port=*) grep -Fqx -- "$zone|$port" "$MOCK_FD_RULES" ;;
 --add-port=*) grep -Fqx -- "$zone|$port" "$MOCK_FD_RULES" || echo "$zone|$port" >> "$MOCK_FD_RULES" ;;
 --remove-port=*) awk -F'|' -v z="$zone" -v p="$port" '!($1==z && $2==p)' "$MOCK_FD_RULES" > "$MOCK_FD_RULES.tmp"; mv "$MOCK_FD_RULES.tmp" "$MOCK_FD_RULES" ;;
esac
EOF
chmod +x "$BIN/firewall-cmd"

# Source the real functions, redirecting only the ownership file to the temp area.
sed -e "s|readonly H2M_FIREWALL_STATE_DIR=.*|readonly H2M_FIREWALL_STATE_DIR=\"$STATE\"|" \
    -e "s|readonly H2M_FIREWALL_STATE_FILE=.*|readonly H2M_FIREWALL_STATE_FILE=\"$STATE/firewall-managed.rules\"|" \
    -e 's|^main "\$@"$|: # disabled during tests|' "$ROOT/h2manager.sh" > "$TMP/source.sh"
export PATH="$BIN:$PATH"
# shellcheck source=/dev/null
source "$TMP/source.sh"

count=0
pass() { echo "[PASS] $1"; ((count+=1)); }
fail() { echo "[FAIL] $1" >&2; exit 1; }
confirm() { return 0; }
pause() { :; }
info() { :; }
success() { :; }
warn() { :; }
error() { :; }
has() { grep -Fqx -- "$2" "$1" || fail "missing $2 in $1"; }
lacks() { ! grep -Fqx -- "$2" "$1" || fail "unexpected $2 in $1"; }

# UFW dual-stack add and exact ownership-based removal.
firewall_ufw_add 443
has "$H2M_FIREWALL_STATE_FILE" 'ufw|443'
[[ "$(wc -l < "$MOCK_UFW_RULES")" -eq 2 ]] || fail 'expected IPv4 and IPv6 rules'
pass 'UFW add creates dual-stack rules and ownership record'
echo '443|manual|manual' >> "$MOCK_UFW_RULES"
firewall_ufw_remove 443
has "$MOCK_UFW_RULES" '443|manual|manual'
[[ "$(wc -l < "$MOCK_UFW_RULES")" -eq 1 ]] || fail 'manual rule was removed'
lacks "$H2M_FIREWALL_STATE_FILE" 'ufw|443'
pass 'UFW removal preserves unrelated same-port rule'

# Pre-existing manual rule must not be claimed.
: > "$MOCK_UFW_RULES"; echo '8443|manual|manual' >> "$MOCK_UFW_RULES"
firewall_ufw_add 8443
lacks "$H2M_FIREWALL_STATE_FILE" 'ufw|8443'
pass 'UFW does not claim pre-existing manual rule'

# Failed state write after adding rules must roll them back.
: > "$MOCK_UFW_RULES"
eval "$(declare -f firewall_state_add | sed '1s/firewall_state_add/firewall_state_add_real/')"
firewall_state_add() { return 1; }
if firewall_ufw_add 9443; then fail 'expected UFW state-write failure'; fi
[[ ! -s "$MOCK_UFW_RULES" ]] || fail 'UFW rollback left rules behind'
firewall_state_add() { firewall_state_add_real "$@"; }
pass 'UFW rolls back when ownership record cannot be written'

# Original firewalld zone must be used even after default-zone changes.
firewall_firewalld_add 443
has "$H2M_FIREWALL_STATE_FILE" 'firewalld|public|443'
echo trusted > "$MOCK_FD_ZONE"
firewall_firewalld_remove 443
lacks "$MOCK_FD_RULES" 'public|443/udp'
lacks "$H2M_FIREWALL_STATE_FILE" 'firewalld|public|443'
pass 'firewalld deletes from recorded zone, not current default zone'

# Reload failure must revert permanent addition.
echo public > "$MOCK_FD_ZONE"
export MOCK_FD_FAIL_RELOAD=1
if firewall_firewalld_add 10443; then fail 'expected reload failure'; fi
unset MOCK_FD_FAIL_RELOAD
lacks "$MOCK_FD_RULES" 'public|10443/udp'
pass 'firewalld rolls back after reload failure'

# State-file symlink must be rejected without modifying its target.
rm -rf "$STATE"; mkdir -p "$STATE"; echo protected > "$TMP/protected"
ln -s "$TMP/protected" "$STATE/firewall-managed.rules"
if firewall_state_prepare; then fail 'state symlink should be rejected'; fi
[[ "$(cat "$TMP/protected")" == protected ]] || fail 'symlink target changed'
pass 'state-file symlink is rejected safely'

# Drive the actual menu loop and check its add/remove dispatch.
rm -f "$STATE/firewall-managed.rules"; firewall_state_prepare
actions=(); firewall_apply() { actions+=("$1"); }
firewall_manager_menu >/dev/null < <(printf '2\n3\n0\n')
[[ "${actions[*]}" == 'add remove' ]] || fail 'menu dispatch mismatch'
pass 'firewall menu dispatches add and remove correctly'

printf '\nFirewall regression tests passed: %d\n' "$count"
