#!/usr/bin/env bash
# 回归 issue#3：--verbose 必须真的产出 debug 输出（帮助文本承诺 enable debug output）。
set -u
. "$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/test_helper.sh"

ENTRY="$TEST_ROOT/bin/vmtoolbox"

# ---- 假 virsh：让 vm list 走通后端调用路径 ----
STUB="$TEST_TMP_ROOT/stubbin"
mkdir -p "$STUB"
cat >"$STUB/virsh" <<'EOF'
#!/usr/bin/env bash
case "${1:-}" in
  list) printf 'vm-a\n' ;;
  domstate) printf 'running\n' ;;
  domifaddr) printf ' Name       MAC address          Protocol     Address\n vnet0      52:54:00:11:22:33    ipv4         192.168.122.10/24\n' ;;
  *) exit 0 ;;
esac
EOF
chmod +x "$STUB/virsh"
export PATH="$STUB:$PATH"

# CASE: 带 --verbose 时 stderr 出现 [DEBUG]，且能看到后端调用
err=$("$ENTRY" --verbose vm list 2>&1 >/dev/null)
assert_contains "$err" "[DEBUG]" "--verbose must emit DEBUG lines"
assert_contains "$err" "virsh" "debug line should show the backend call"

# CASE: 不带 --verbose 时没有任何 [DEBUG]（debug 是 opt-in）
err=$("$ENTRY" vm list 2>&1 >/dev/null)
assert_not_contains "$err" "[DEBUG]" "no DEBUG output without --verbose"

# CASE: --verbose 不污染 stdout（stdout 仍是纯数据）
out=$("$ENTRY" --verbose vm list 2>/dev/null)
assert_contains "$out" "vm-a" "stdout stays data-only with --verbose"
assert_not_contains "$out" "[DEBUG]" "DEBUG must not leak to stdout"
