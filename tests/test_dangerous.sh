#!/usr/bin/env bash
# 危险操作二次确认：
#   1) 非 TTY（脚本/CI）必须直接放行——--apply 就是授权，绝不能卡住或静默取消
#   2) TTY 下弹 confirm：答 n 取消（什么都没动），答 y 才执行
set -u
. "$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/test_helper.sh"

ENTRY="$TEST_ROOT/bin/vmtoolbox"

# ---- 假后端 + 可删的假磁盘 ----
STUB="$TEST_TMP_ROOT/vstub"
mkdir -p "$STUB" "$TEST_TMP_ROOT/disks"
cat >"$STUB/virsh" <<'EOF'
#!/usr/bin/env bash
case "${1:-}" in
  list) printf 'vm-a\ndb-01\n' ;;
  domstate)
    case "${2:-}" in
      db-01) printf 'shut off\n' ;;
      *) printf 'running\n' ;;
    esac
    ;;
  dominfo) printf 'Name: x\n' ;;
  domblklist) printf ' Target Source\n---- ---\n vda %s\n' "${FAKE_DISK:?}" ;;
  *) exit 0 ;;
esac
EOF
chmod +x "$STUB/virsh"
export PATH="$STUB:$PATH"
export FAKE_DISK="$TEST_TMP_ROOT/disks/db-01.qcow2"
: >"$FAKE_DISK"
export BACKUP_DIR="$TEST_TMP_ROOT/backups" VM_STATE_DIR="$TEST_TMP_ROOT/state" \
  VM_DISK_DIR="$TEST_TMP_ROOT/disks" SHELLKIT_LOCK_DIR="$TEST_TMP_ROOT/locks"
mkdir -p "$SHELLKIT_LOCK_DIR"

# CASE: 非 TTY + --apply 直接执行（stdin=/dev/null，runner 保证）
out=$("$ENTRY" vm delete -n db-01 --apply 2>&1)
rc=$?
assert_eq "0" "$rc" "non-tty delete --apply proceeds (got rc=$rc)"
assert_false test -f "$FAKE_DISK"

# CASE: -y 显式跳过确认（同样非交互语义）
: >"$FAKE_DISK"
out=$("$ENTRY" -y vm delete -n db-01 --apply 2>&1)
rc=$?
assert_eq "0" "$rc" "-y delete --apply proceeds (got rc=$rc)"
assert_false test -f "$FAKE_DISK"

# ---- TTY 路径（script 伪终端；延时喂入防 EOF 挂断）----
# BSD(macOS) 与 util-linux(Linux) 的 script 语法不同：
#   BSD:   script -q /dev/null CMD ARGS...
#   Linux: script -qefc "CMD ARGS..." /dev/null   （命令必须经 -c）
run_tty() {
  local __input=$1
  shift
  if script --version 2>/dev/null | grep -qi util-linux; then
    local __cmd=""
    printf -v __cmd '%q ' "$@"
    (printf '%b' "$__input"; sleep 1.2) | script -qefc "$__cmd" /dev/null 2>&1 || true
  else
    (printf '%b' "$__input"; sleep 1.2) | script -q /dev/null "$@" 2>&1 || true
  fi
}

if command -v script >/dev/null 2>&1; then
  # CASE: TTY 答 n → 取消，磁盘还在
  : >"$FAKE_DISK"
  out=$(run_tty 'n\n' "$ENTRY" vm delete -n db-01 --apply)
  assert_contains "$out" "二次确认" "tty shows the confirm prompt"
  assert_contains "$out" "已取消" "tty answer n cancels"
  assert_true test -f "$FAKE_DISK"

  # CASE: TTY 答 y → 真执行
  out=$(run_tty 'y\n' "$ENTRY" vm delete -n db-01 --apply)
  assert_contains "$out" "已删除" "tty answer y executes"
  assert_false test -f "$FAKE_DISK"
else
  echo "skip: script(1) not available for tty cases" >&2
fi

# CASE: 确认函数本身——非 TTY 直接放行
# shellcheck source=../lib/vm.sh
. "$TEST_ROOT/vendor/shellkit/lib/bootstrap.sh"
. "$TEST_ROOT/lib/vm.sh"
vm_confirm_dangerous "should not block" || _fail "non-tty confirm must proceed"
