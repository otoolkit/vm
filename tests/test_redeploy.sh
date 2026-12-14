#!/usr/bin/env bash
# 灾备弧线：备份 → backup info → deploy from-backup（目录与 tar.gz）→ 校验闸拦截损坏备份。
set -u
. "$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/test_helper.sh"

ENTRY="$TEST_ROOT/bin/vmtoolbox"

# ---- 假后端 ----
STUB="$TEST_TMP_ROOT/vstub"
mkdir -p "$STUB" "$TEST_TMP_ROOT/disks"
cat >"$STUB/virsh" <<'EOF'
#!/usr/bin/env bash
case "${1:-}" in
  list) printf 'vm-a\n' ;;
  domstate) printf 'shut off\n' ;;
  dominfo) [ "${2:-}" = "vm-a" ] && exit 0 || exit 1 ;;  # 只有 vm-a 存在
  domblklist) printf ' Target Source\n---- ---\n vda %s\n' "${FAKE_DISK:?}" ;;
  dumpxml)
    cat <<XEOF
<domain type='kvm'>
  <name>vm-a</name>
  <uuid>aaaa-bbbb</uuid>
  <memory unit='KiB'>2097152</memory>
  <vcpu placement='static'>2</vcpu>
  <devices>
    <disk type='file' device='disk'>
      <source file='${FAKE_DISK}'/>
      <target dev='vda' bus='virtio'/>
    </disk>
    <interface type='network'><source network='default'/></interface>
  </devices>
</domain>
XEOF
    ;;
  *) exit 0 ;;
esac
EOF
chmod +x "$STUB/virsh"
export PATH="$STUB:$PATH"
export FAKE_DISK="$TEST_TMP_ROOT/disks/vm-a.qcow2"
: >"$FAKE_DISK"
echo diskdata >"$FAKE_DISK"
export BACKUP_DIR="$TEST_TMP_ROOT/backups" VM_STATE_DIR="$TEST_TMP_ROOT/state" \
  VM_DISK_DIR="$TEST_TMP_ROOT/disks" VM_IMAGES_DIR="$TEST_TMP_ROOT/images" \
  SHELLKIT_LOCK_DIR="$TEST_TMP_ROOT/locks"
mkdir -p "$SHELLKIT_LOCK_DIR"

# ---- 建一份备份 ----
out=$("$ENTRY" backup vm -n vm-a 2>/dev/null)
BK="$out"
assert_ne "" "$BK" "backup produced a dir"
assert_true test -f "$BK/vms/vm-a/domain.xml"
assert_true test -f "$BK/SHA256SUMS"

# CASE: backup info 目录
out=$("$ENTRY" backup info "$BK" 2>/dev/null)
assert_contains "$out" "vm-a" "info lists the vm"
assert_contains "$out" "vCPU" "info shows specs"
assert_contains "$out" "from-backup" "info hints the redeploy command"

# CASE: backup info 缺省取最新
out=$("$ENTRY" backup info 2>/dev/null)
assert_contains "$out" "vm-a" "info defaults to latest backup"

# CASE: 打成 tar.gz 后 info / verify 仍可用
TARP="$TEST_TMP_ROOT/bk.tar.gz"
tar -czf "$TARP" -C "$(dirname "$BK")" "$(basename "$BK")"
assert_exit_code 0 "$ENTRY" backup verify "$TARP"
out=$("$ENTRY" backup info "$TARP" 2>/dev/null)
assert_contains "$out" "vm-a" "info accepts tarball"

# CASE: 从备份重新部署（目录）
out=$("$ENTRY" deploy from-backup -b "$BK" --from-vm vm-a --name vm-reborn 2>/dev/null)
assert_contains "$out" "vm-reborn" "from-backup prints the new name"
assert_true test -f "$VM_DISK_DIR/vm-reborn-vm-a.qcow2"
out=$("$ENTRY" history -n vm-reborn --json 2>/dev/null)
assert_contains "$out" "deploy.from-backup" "history records redeploy"

# CASE: tar.gz 直接部署（跨机搬运形态）+ 只有一台时自动选
out=$("$ENTRY" deploy from-backup -b "$TARP" --name vm-fromtar 2>/dev/null)
assert_contains "$out" "vm-fromtar" "tarball redeploy works"
assert_true test -f "$VM_DISK_DIR/vm-fromtar-vm-a.qcow2"

# CASE: --cpu/--mem 规格改写
out=$("$ENTRY" deploy from-backup -b "$BK" --from-vm vm-a --name vm-respec --cpu 4 --mem 4096 2>/dev/null)
assert_contains "$out" "vm-respec" "redeploy with specs"
# stub define 吃掉 XML，规格写入通过即不报错即可

# CASE: 校验闸——损坏备份必须 rc=5，不得部署
BAD="$TEST_TMP_ROOT/bad-backup"
cp -R "$BK" "$BAD"
echo corrupted >>"$BAD/vms/vm-a/domain.xml"
out=$("$ENTRY" deploy from-backup -b "$BAD" --from-vm vm-a --name vm-evil 2>&1)
rc=$?
assert_eq "5" "$rc" "corrupt backup rejected with verify code (got rc=$rc)"
assert_false test -e "$VM_DISK_DIR/vm-evil-vm-a.qcow2"
