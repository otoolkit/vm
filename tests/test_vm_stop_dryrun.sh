#!/usr/bin/env bash
# 回归 issue#1：vm stop 默认演练，--apply 才真调用 virsh destroy。
set -u
. "$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/test_helper.sh"

ENTRY="$TEST_ROOT/bin/vmtoolbox"

# ---- 假 virsh：记录每次调用到 $VIRSH_LOG ----
STUB="$TEST_TMP_ROOT/stubbin"
mkdir -p "$STUB"
cat >"$STUB/virsh" <<'EOF'
#!/usr/bin/env bash
printf '%s\n' "$*" >>"${VIRSH_LOG:?}"
case "${1:-}" in
  list) printf 'vm-a\n' ;;
  dominfo) printf 'Name:           vm-a\nState:          running\n' ;;
  domstate) printf 'running\n' ;;
  *) exit 0 ;;
esac
EOF
chmod +x "$STUB/virsh"
export PATH="$STUB:$PATH"
VIRSH_LOG="$TEST_TMP_ROOT/virsh.log"
export VIRSH_LOG
: >"$VIRSH_LOG"

# CASE: vm stop 默认演练 —— 打印演练提示，且绝不调用 destroy
out=$("$ENTRY" vm stop -n vm-a 2>&1)
assert_contains "$out" "演练" "vm stop must be dry-run by default"
assert_not_contains "$(cat "$VIRSH_LOG")" "destroy" "destroy must not run without --apply"

# CASE: 加 --apply 才真断电（virsh destroy 被调用）
: >"$VIRSH_LOG"
out=$("$ENTRY" vm stop -n vm-a --apply 2>&1)
assert_contains "$(cat "$VIRSH_LOG")" "destroy vm-a" "--apply must run virsh destroy"

# CASE: vm -h 用法里列出 --apply
out=$("$ENTRY" vm -h 2>&1)
assert_contains "$out" "--apply" "vm usage documents --apply"
