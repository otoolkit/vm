#!/usr/bin/env bash
# 单实例锁：同名操作并发时第二个进程必须以 rc=3 明确失败，而不是踩坏备份目录。
set -u
. "$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/test_helper.sh"

ENTRY="$TEST_ROOT/bin/vmtoolbox"

# ---- 假 virsh（让 backup 过后端检查，走到锁）----
STUB="$TEST_TMP_ROOT/vstub"
mkdir -p "$STUB"
cat >"$STUB/virsh" <<'EOF'
#!/usr/bin/env bash
case "${1:-}" in
  list) printf 'vm-a\n' ;;
  net-list | pool-list) printf ' Name State\n--- ---\n' ;;
  *) exit 0 ;;
esac
EOF
chmod +x "$STUB/virsh"
export PATH="$STUB:$PATH"

# 锁与备份目录都隔离到测试区
export SHELLKIT_LOCK_DIR="$TEST_TMP_ROOT/locks"
export BACKUP_DIR="$TEST_TMP_ROOT/backups"
mkdir -p "$SHELLKIT_LOCK_DIR"
LOCK="$SHELLKIT_LOCK_DIR/shellkit-vmtoolbox-backup.lock"

# 活着的持有者（后台 sleep 当「另一个实例」）
sleep 60 &
HOLDER=$!
trap 'kill "$HOLDER" 2>/dev/null || true' EXIT
mkdir -p "$LOCK"
echo "$HOLDER" >"$LOCK/pid"

# CASE: 持锁期间 backup config 必须 rc=3，并说清是锁
out=$( "$ENTRY" backup config 2>&1 )
rc=$?
assert_eq "3" "$rc" "backup fails with precondition while lock held (got rc=$rc)"
assert_contains "$out" "another instance" "lock error message is explicit"

# CASE: 锁按操作隔离 —— backup 持锁不影响 clean 拿自己的锁
out=$( "$ENTRY" clean backups --apply 2>&1 )
rc=$?
assert_eq "0" "$rc" "clean has its own lock, unaffected by backup lock (got rc=$rc)"

# CASE: clean 自己的锁被持有时 → rc=3
CLOCK="$SHELLKIT_LOCK_DIR/shellkit-vmtoolbox-clean.lock"
mkdir -p "$CLOCK"
echo "$HOLDER" >"$CLOCK/pid"
out=$( "$ENTRY" clean backups --apply 2>&1 )
rc=$?
assert_eq "3" "$rc" "clean fails while its own lock held (got rc=$rc)"
rm -rf "$CLOCK"

# CASE: backup 锁释放后恢复
rm -rf "$LOCK"
out=$( "$ENTRY" backup config 2>&1 )
rc=$?
assert_eq "0" "$rc" "backup succeeds after lock released (got rc=$rc)"
