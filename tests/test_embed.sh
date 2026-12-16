#!/usr/bin/env bash
# embed 基础库嵌出：基本可用 + 路径被文件占用时的友好报错
set -u
. "$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/test_helper.sh"

ENTRY="$TEST_ROOT/bin/vmtoolbox"

# CASE: embed to 基本可用 + 另一进程 source 后 API 可用
TGT="$TEST_TMP_ROOT/consumer"
rm -rf "$TGT"
mkdir -p "$TGT"
"$ENTRY" embed to "$TGT" >/dev/null 2>&1
assert_true test -f "$TGT/vendor/vmtoolbox/lib/bootstrap.sh"
assert_true test -f "$TGT/vendor/shellkit/lib/bootstrap.sh"
out=$(bash -c "set -euo pipefail
  . '$TGT/vendor/vmtoolbox/lib/bootstrap.sh'
  declare -F vm_is_number >/dev/null
  vm_is_number 42 && echo vm-api-ok")
assert_contains "$out" "vm-api-ok" "embedded library API works"

# CASE: 目标路径是普通文件 → 友好报错 rc=3（不是裸 mkdir 错）
FT="$TEST_TMP_ROOT/fileproj"
rm -rf "$FT"
mkdir -p "$FT/vendor"
: >"$FT/vendor/vmtoolbox"
out=$("$ENTRY" embed to "$FT" 2>&1)
rc=$?
assert_eq 3 "$rc" "embed onto a file must be precondition error"
assert_contains "$out" "不是目录" "embed onto a file explains the conflict"
assert_not_contains "$out" "mkdir:" "no raw mkdir error"

# CASE: vendor 路径是普通文件 → 友好报错
VF="$TEST_TMP_ROOT/vendorfile"
rm -rf "$VF"
mkdir -p "$VF"
: >"$VF/vendor"
out=$("$ENTRY" embed to "$VF" 2>&1)
rc=$?
assert_eq 3 "$rc" "embed with vendor-as-file is precondition error"
assert_contains "$out" "不是目录" "vendor-as-file explained"

# CASE: 共享槽是普通文件 → 友好报错
SF="$TEST_TMP_ROOT/slotfile"
rm -rf "$SF"
mkdir -p "$SF/vendor"
: >"$SF/vendor/shellkit"
out=$("$ENTRY" embed to "$SF" 2>&1)
rc=$?
assert_eq 3 "$rc" "embed with shellkit-slot-as-file is precondition error"
assert_contains "$out" "不是目录" "shellkit-slot-as-file explained"
