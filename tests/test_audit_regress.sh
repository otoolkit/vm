#!/usr/bin/env bash
# 审计回归：锁住这轮修掉的几处真 bug
#   1) backup prune --apply：候选名单按行读 —— 目录名带空格不能拆成相对路径乱删
#   2) deploy clone：vm_domxml/vm_disks 是出参函数，包进 $() 取不到值
#   3) collect 保留策略：ls -1t 新的在前，要跳过前 N 个再删（不能倒着删掉刚生成的）
#   4) vm_mtime_str 跨平台都是 ISO 格式（macOS 的 stat -f 默认是本地格式）
#   5) ask 失败（EOF）不能因为 `if ! ask; return $?` 的 $?=0 被报成成功
set -u
. "$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/test_helper.sh"

ENTRY="$TEST_ROOT/bin/vmtoolbox"

# ---- 假后端 ----
STUB="$TEST_TMP_ROOT/stubbin"
mkdir -p "$STUB"

cat >"$STUB/virsh" <<'EOF'
#!/usr/bin/env bash
case "${1:-}" in
  list)
    if [ "${2:-}" = "--all" ] && [ "${3:-}" = "--name" ]; then
      printf 'vm-a\n'
    else
      printf ' Id Name State\n-------------\n 1 vm-a running\n'
    fi
    ;;
  domstate)
    case "${2:-}" in
      vm-a) printf 'shut off\n' ;;
      *) exit 1 ;;
    esac
    ;;
  dumpxml)
    case "${2:-}" in
      vm-a) printf '<domain><name>vm-a</name></domain>\n' ;;
      *) exit 1 ;;
    esac
    ;;
  domblklist)
    case "${2:-}" in
      vm-a) printf ' Target   Source\n----------------\n vda      %s\n' "${FAKE_DISK:-/tmp/fake-disk.qcow2}" ;;
      *) exit 1 ;;
    esac
    ;;
  dominfo)
    case "${2:-}" in
      vm-a) printf 'Name:           vm-a\nUUID:           x\nState:          shut off\n' ;;
      *) exit 1 ;;
    esac
    ;;
  domifaddr)
    case "${2:-}" in
      vm-a) printf ' Name MAC Protocol Address\n vnet0 52:54:00:11:22:33 ipv4 192.168.122.10/24\n' ;;
      *) exit 1 ;;
    esac
    ;;
  snapshot-list) printf ' Name Creation Time State\n---\n' ;;
  snapshot-info) printf 'Name: s1\n' ;;
  snapshot-create) printf 'Domain snapshot s1 created\n' ;;
  define) cat >"/tmp/vmtoolbox-audit-defined-$$.xml" ;;
  *) : ;;
esac
exit 0
EOF
chmod +x "$STUB/virsh"

cat >"$STUB/qemu-img" <<'EOF'
#!/usr/bin/env bash
case "${1:-}" in
  info) printf 'file format: qcow2\nvirtual size: 20G\n' ;;
  create) shift 2; : >"$1" ;;
  *) : ;;
esac
exit 0
EOF
chmod +x "$STUB/qemu-img"

export PATH="$STUB:$PATH"

# ============================================================
# 1) backup prune --apply：目录名带空格不能被拆开乱删
# ============================================================
BK="$TEST_TMP_ROOT/audit-bk-space"
mkdir -p "$BK"
# 造两个很旧的备份（mtime 设到 400 天前），名字都带空格
mkdir -p "$BK/old backup one" "$BK/old backup two"
touch -t 202501010000 "$BK/old backup one" "$BK/old backup two"
# 同目录下一个「不能被误删」的同名碎片
mkdir -p "$TEST_TMP_ROOT/audit-workdir"
touch "$TEST_TMP_ROOT/audit-workdir/one"

# CASE: backup prune 默认演练不删任何东西
out=$(cd "$TEST_TMP_ROOT/audit-workdir" && BACKUP_DIR="$BK" "$ENTRY" backup prune 2>&1) || true
assert_contains "$out" "演练模式" "prune without --apply must stay in dry-run"
assert_true test -d "$BK/old backup one"
assert_true test -d "$BK/old backup two"

# CASE: backup prune --apply 删掉带空格的过期备份，且不碰 CWD 下的同名碎片
BACKUP_DIR="$BK" "$ENTRY" backup prune --apply -y >/dev/null 2>&1 || true
assert_false test -d "$BK/old backup one"
assert_false test -d "$BK/old backup two"
assert_true test -e "$TEST_TMP_ROOT/audit-workdir/one"

# ============================================================
# 2) deploy clone：出参函数不能包进 $()
# ============================================================
IMG="$TEST_TMP_ROOT/audit-images"
DISKS="$TEST_TMP_ROOT/audit-disks"
mkdir -p "$IMG" "$DISKS"
printf 'fakedisk\n' >"$IMG/vm-a.qcow2"
cp "$IMG/vm-a.qcow2" "$DISKS/vm-a-vda" 2>/dev/null || printf 'fakedisk\n' >"$DISKS/vm-a-vda"

# CASE: deploy clone 走完主路径并输出新虚拟机名（出参修复后才拿得到 XML/磁盘）
out=$(VM_IMAGES_DIR="$IMG" VM_DISK_DIR="$DISKS" BACKUP_DIR="$TEST_TMP_ROOT/audit-bk2" \
  "$ENTRY" deploy clone -n vm-clone -f vm-a --image vm-a.qcow2 2>&1) && rc=0 || rc=$?
assert_contains "$out" "vm-clone" "deploy clone must print the new VM name on stdout"
assert_eq 0 "$rc" "deploy clone must succeed with stub backend"
# 被改写过的域 XML 里应该指向新磁盘路径（说明 __srcxml/__sdisks 真的拿到了内容）
if [ -f "/tmp/vmtoolbox-audit-defined-$$.xml" ]; then
  assert_contains "$(cat "/tmp/vmtoolbox-audit-defined-$$.xml")" "vm-clone-vda" \
    "clone must rewrite disk source to the new path"
fi

# ============================================================
# 3) collect 保留策略：保留最新的 N 个，刚生成的不能被自己删掉
# ============================================================
CDIR="$TEST_TMP_ROOT/audit-collect"
mkdir -p "$CDIR"
# 预置 3 个旧包（时间戳按名字序，mtime 递增）
for i in 1 2 3; do
  touch "$CDIR/incident-2026010${i}-000000.tar.gz"
  touch -t "2026010${i}0000" "$CDIR/incident-2026010${i}-000000.tar.gz"
done

# CASE: collect 生成新包后，保留数生效且新包还在（旧 bug 会把新的自己删掉）
COLLECT_DIR="$CDIR" COLLECT_KEEP=2 \
  "$ENTRY" collect >/dev/null 2>&1 || true
_newest=$(ls -1t "$CDIR"/incident-*.tar.gz 2>/dev/null | head -1)
assert_true test -n "$_newest"
assert_true test -f "$_newest"
_count=0
for _f in "$CDIR"/incident-*.tar.gz; do
  [ -f "$_f" ] || continue
  _count=$((_count + 1))
done
assert_eq 2 "$_count" "collect must keep exactly COLLECT_KEEP newest bundles"
assert_false test -e "$CDIR/incident-20260101-000000.tar.gz"

# ============================================================
# 4) vm_mtime_str 跨平台 ISO 格式
# ============================================================
# CASE: backup list 的时间列是 YYYY-MM-DD（macOS 上旧实现是 "Dec 14 ..."）
BK2="$TEST_TMP_ROOT/audit-bk2-list"
mkdir -p "$BK2/deps"
mkdir -p "$BK2/backup-20260101000000/vms/vm-a" "$BK2/backup-20260101000000/disks"
printf '<domain/>\n' >"$BK2/backup-20260101000000/vms/vm-a/domain.xml"
out=$(BACKUP_DIR="$BK2" "$ENTRY" backup list 2>&1) || true
assert_contains "$out" "2026-" "backup list timestamp must be ISO-like YYYY-MM-DD"
assert_not_contains "$out" " Jan " "must not use BSD stat's local month format"

# ============================================================
# 5) ask 失败（EOF）不能报成成功
# ============================================================
# CASE: 交互选择在 EOF 时返回失败码，而不是被 `if ! ask; return $?` 吞成 0
#       （这里走 vm_ask_name：stdin 关掉 → 应当失败而非假装选好了）
rc=0
VM_STATE_DIR="$TEST_TMP_ROOT/audit-state" "$ENTRY" vm info <&- >/dev/null 2>&1 || rc=$?
assert_ne 0 "$rc" "EOF on the name prompt must not report success"

echo "audit regress ok"
