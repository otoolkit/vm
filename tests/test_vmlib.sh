#!/usr/bin/env bash
# lib/vm.sh 纯函数与守卫：不碰虚拟化后端、不写盘。
set -u
# shellcheck disable=SC2154  # 出参由 vm_*/_vm_out 写入，shellcheck 看不到
. "$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/test_helper.sh"

# shellcheck source=../lib/vm.sh
. "$TEST_ROOT/vendor/shellkit/lib/bootstrap.sh"
. "$TEST_ROOT/lib/vm.sh"

# CASE: vm_is_number
assert_true vm_is_number 0
assert_true vm_is_number 42
assert_false vm_is_number ""
assert_false vm_is_number abc
assert_false vm_is_number "-1"
assert_false vm_is_number "4a"

# CASE: vm_human_size
assert_eq "512B" "$(vm_human_size 512)" "bytes"
assert_eq "2K" "$(vm_human_size 2048)" "kilobytes"
assert_eq "3M" "$(vm_human_size 3145728)" "megabytes"

# CASE: vm_json_escape
assert_eq 'a\"b' "$(vm_json_escape 'a"b')" "escape quotes"
assert_eq 'a\\\\b' "$(vm_json_escape 'a\\b')" "escape backslash"

# CASE: vm_count_lines / vm_have_line
assert_eq "3" "$(printf 'a\nb\nc\n' | vm_count_lines)" "count 3 lines"
assert_eq "0" "$(printf '' | vm_count_lines)" "empty input is 0"
got=0
if printf 'a\nb\n' | vm_have_line b; then got=1; fi
assert_eq "1" "$got" "finds existing line"
got=0
if printf 'a\nb\n' | vm_have_line z; then got=1; fi
assert_eq "0" "$got" "missing line returns nonzero"

# CASE: _vm_out 写进调用方变量
__t_out=""
_vm_out __t_out "hello"
assert_eq "hello" "$__t_out" "_vm_out writes the value"

# CASE: _vm_out 拒绝保留名（空 / _vmx_tgt / _vmx_v / _vmx_t）
assert_exit_code 2 _vm_out "" "v"
assert_exit_code 2 _vm_out _vmx_tgt "v"
assert_exit_code 2 _vm_out _vmx_v "v"

# CASE: 出参名与被调函数局部变量同名不再静默失效（当年的 bug 回归）
# vm_backup_root 内部局部叫 _vmx_*；调用方用 __d 作为出参名必须写对
__d=""
vm_backup_root __d
assert_contains "$__d" "backups" "out-param with common local name still works"
assert_ne "" "$__d" "vm_backup_root filled the caller variable"

# CASE: vm_check_note 记账与退出码
vm_check_begin "unit"
vm_check_ok "fine"
vm_check_warn "careful"
assert_eq "1" "$VM_CHK_OK" "ok counter"
assert_eq "1" "$VM_CHK_WARN" "warn counter"
vm_check_end >/dev/null
assert_eq "0" "$?" "warn only still exits 0"

vm_check_begin "unit"
vm_check_fail "bad"
out=$(vm_check_end)
rc=$?
assert_eq "1" "$rc" "fail makes check_end return SK_ERR"
assert_contains "$out" "fail=1" "summary reports the fail count"

# CASE: vm_check_summary_json
vm_check_begin "t"
vm_check_ok "x"
out=$(vm_check_summary_json)
assert_contains "$out" '"ok":1' "json has ok count"
assert_contains "$out" '"title":"t"' "json has title"

# CASE: vm_backend 在没有 virsh/qemu-img 时是 none（或按 VM_BACKEND 强制）
__be=""
VM_BACKEND=none vm_backend __be 2>/dev/null
assert_eq "none" "$__be" "VM_BACKEND=none forces none"
VM_BACKEND=libvirt vm_backend __be 2>/dev/null
assert_eq "libvirt" "$__be" "VM_BACKEND=libvirt forces libvirt"

# CASE: vm_need_backend 不满足时返回 SK_PRECOND(3)（强制 none 后端）
VM_BACKEND=none assert_exit_code 3 vm_need_backend libvirt

# CASE: vm_new_backup_dir 生成 <root>/<tag>-<ts> 结构
__nb=""
__bdir=$(mktemp -d "${TEST_TMP_ROOT}/backup-root.XXXXXX")
BACKUP_DIR="$__bdir" vm_new_backup_dir __nb test 2>/dev/null || true
case "$__nb" in
  "$__bdir"/test-*) assert_true test -d "$__nb" ;;
  *) _fail "backup dir path unexpected: $__nb" ;;
esac
