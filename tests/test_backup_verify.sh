#!/usr/bin/env bash
# 回归 issue#4：
#   1) backup verify 取「最新备份」必须只挑目录，根下的散文件不能让它跑偏；
#   2) BACKUP_DIR 指向普通文件时要报「不是目录」，不能说成「不存在」。
set -u
. "$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/test_helper.sh"

ENTRY="$TEST_ROOT/bin/vmtoolbox"

BK="$TEST_TMP_ROOT/bk"
mkdir -p "$BK/backup-20261213/vms/vm-a" "$BK/backup-20261213/disks"
printf '<domain/>\n' >"$BK/backup-20261213/vms/vm-a/domain.xml"
printf 'fakedisk\n' >"$BK/backup-20261213/disks/vm-a.qcow2"

# 生成 SHA256SUMS（排除自身；先写临时文件再挪进去，避免 find 把它自己算进去）
if command -v shasum >/dev/null 2>&1; then
  _sum() { shasum -a 256 "$@"; }
else
  _sum() { sha256sum "$@"; }
fi
(cd "$BK/backup-20261213" && find . -type f ! -name SHA256SUMS | while IFS= read -r f; do _sum "$f"; done >"$TEST_TMP_ROOT/sums")
mv "$TEST_TMP_ROOT/sums" "$BK/backup-20261213/SHA256SUMS"

# CASE: 根目录有比备份更新的散文件时，verify 仍校验真正的备份目录（rc=0）
touch "$BK/stray-file.txt"
out=$(BACKUP_DIR="$BK" "$ENTRY" backup verify 2>&1)
assert_contains "$out" "校验和全部通过" "verify must check the real backup dir, not the stray file"
assert_exit_code 0 env BACKUP_DIR="$BK" "$ENTRY" backup verify

# CASE: 根目录只有散文件、没有任何备份目录 → 明确说「没有可用备份」（rc=3）
BK2="$TEST_TMP_ROOT/bk2"
mkdir -p "$BK2"
touch "$BK2/only-a-file.txt"
out=$(BACKUP_DIR="$BK2" "$ENTRY" backup verify 2>&1)
assert_contains "$out" "没有可用备份" "no backup dirs must be reported as such"
assert_exit_code 3 env BACKUP_DIR="$BK2" "$ENTRY" backup verify

# CASE: BACKUP_DIR 指向普通文件 → clean 报「不是目录」而不是「不存在」（rc=3）
NOTDIR="$TEST_TMP_ROOT/not-a-dir"
printf 'x\n' >"$NOTDIR"
out=$(BACKUP_DIR="$NOTDIR" "$ENTRY" clean backups 2>&1)
assert_contains "$out" "不是目录" "a regular file must be reported as not-a-directory"
assert_exit_code 3 env BACKUP_DIR="$NOTDIR" "$ENTRY" clean backups

# CASE: backup list 同样区分（lib 层 vm_backup_list）
out=$(BACKUP_DIR="$NOTDIR" "$ENTRY" backup list 2>&1)
assert_contains "$out" "不是目录" "backup list must distinguish not-a-directory"
assert_exit_code 3 env BACKUP_DIR="$NOTDIR" "$ENTRY" backup list

# CASE: 回归——真不存在时仍是「不存在」且 clean 正常返回 0
out=$(BACKUP_DIR="$TEST_TMP_ROOT/no-such-root" "$ENTRY" clean backups 2>&1)
assert_contains "$out" "不存在" "missing root keeps the old message"
assert_exit_code 0 env BACKUP_DIR="$TEST_TMP_ROOT/no-such-root" "$ENTRY" clean backups
