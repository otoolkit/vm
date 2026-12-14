#!/usr/bin/env bash
# 回归 issue #7：backup vm 对**运行中**的 VM 失败（convert 缺 --force-share）。
#
# 根因：lib/vm.sh 的 convert 调用点没带 --force-share ⇒ qemu 持锁时拿不到写锁
# ⇒ 直接失败；而同一个文件的 info 路径早修了（vm_qemu_virtual_bytes）。
#
# 判据怎么做到「运行中的 VM」：桩 qemu-img 模拟真机的两种行为 ——
#   · 镜像被锁时，不带 --force-share 的 convert 报 "Failed to get shared write lock" 退 1；
#     带 --force-share 的 convert 成功；
#   · 老 qemu（不认这个旗标）时，带旗标的 convert 报 unknown option 退 1，裸 convert 成功。
# ⇒ 两条路径都必须在**回退**后仍然成功，且实际调用的 argv 里必须出现 --force-share。
set -u
. "$(cd "$(dirname "$0")" && pwd)/test_helper.sh"

ENTRY="$TEST_ROOT/bin/vmtoolbox"

STUB="$TEST_TMP_ROOT/stubbin"
mkdir -p "$STUB"

# 假 virsh：认几个子命令，返回固定形状
cat >"$STUB/virsh" <<'EOF'
#!/usr/bin/env bash
case "$1" in
  list)
    if [ "$2" = "--all" ] && [ "$3" = "--name" ]; then
      printf 'vm-a\n'
    elif [ "$2" = "--all" ]; then
      printf ' Id Name State\n-------------------------\n  1 vm-a running\n'
    fi
    ;;
  domstate) printf 'running\n' ;;
  domuuid) printf 'aaaaaaaa-bbbb-cccc-dddd-eeeeeeeeeeee\n' ;;
  dominfo) printf 'Name:           vm-a\nUUID:           x\nState:          running\n' ;;
  domifaddr) printf ' Name       MAC address          Protocol     Address\n vnet0      52:54:00:11:22:33    ipv4         192.168.122.10/24\n' ;;
  domblklist) printf ' Target   Source\n--------------------------------\n vda      %s\n' "$FAKE_DISK" ;;
  dumpxml)
    cat <<XEOF
<domain type='kvm'>
  <name>vm-a</name>
  <uuid>aaaaaaaa-bbbb-cccc-dddd-eeeeeeeeeeee</uuid>
  <memory unit='MiB'>2048</memory>
  <vcpu>2</vcpu>
  <devices>
    <disk type='file' device='disk'>
      <source file='$FAKE_DISK'/>
      <target dev='vda' bus='virtio'/>
    </disk>
  </devices>
</domain>
XEOF
    ;;
  snapshot-list) printf 'snap1\n' ;;
  snapshot-create-as | snapshot-revert | snapshot-delete) exit 0 ;;
  net-list | pool-list) printf ' Name State\n---------\n' ;;
  net-dumpxml | pool-dumpxml) printf '<network/>' ;;
  net-info | pool-info) exit 0 ;;
  uri) printf 'qemu:///system\n' ;;
  *) exit 0 ;;
esac
EOF
chmod +x "$STUB/virsh"

# 假 qemu-img：按 QEMU_IMG_MODE 模拟两种世界
cat >"$STUB/qemu-img" <<'EOF'
#!/usr/bin/env bash
printf '%s\n' "$*" >>"$QEMU_IMG_LOG"
__share=0
for __a in "$@"; do
  [ "$__a" = "--force-share" ] && __share=1
done
case "$1" in
  info)
    printf 'image: %s\nfile format: qcow2\nvirtual size: 20 GiB (21474836480 bytes)\n' "$2"
    ;;
  convert)
    while [ "$#" -gt 1 ]; do shift; done
    dst="$1"
    if [ "$QEMU_IMG_MODE" = "locked" ] && [ "$__share" -eq 0 ]; then
      printf 'qemu-img: Could not open image: Failed to get shared "write" lock\n' >&2
      exit 1
    fi
    if [ "$QEMU_IMG_MODE" = "old" ] && [ "$__share" -eq 1 ]; then
      printf 'qemu-img: unknown option --force-share\n' >&2
      exit 1
    fi
    : >"$dst"
    ;;
  create)
    while [ "$#" -gt 1 ]; do shift; done
    dst="$1"
    : >"$dst"
    ;;
esac
EOF
chmod +x "$STUB/qemu-img"

export PATH="$STUB:$PATH"

DISKDIR="$TEST_TMP_ROOT/disks"
mkdir -p "$DISKDIR"
FAKE_DISK="$DISKDIR/vm-a.qcow2"
: >"$FAKE_DISK"
export FAKE_DISK
export BACKUP_DIR="$TEST_TMP_ROOT/backups" VM_DISK_DIR="$DISKDIR" VM_IMAGES_DIR="$TEST_TMP_ROOT/images"
export COLLECT_DIR="$TEST_TMP_ROOT/collect" VM_STATE_DIR="$TEST_TMP_ROOT/state"

# CASE: 运行中的 VM —— backup vm 必须成功（convert 带 --force-share）
BK1="$TEST_TMP_ROOT/bk-locked"
LOG1="$TEST_TMP_ROOT/qemu-locked.log"
: >"$LOG1"
QEMU_IMG_MODE=locked QEMU_IMG_LOG="$LOG1" "$ENTRY" backup vm -n vm-a -o "$BK1" >/dev/null 2>&1
assert_eq "0" "$?" "backup vm of a running VM must succeed when convert carries --force-share"
assert_true test -f "$BK1/vms/vm-a/vm-a.qcow2"
assert_contains "$(cat "$LOG1")" "--force-share" "convert must be called with --force-share"

# CASE: 老 qemu 不认 --force-share —— 回退裸 convert 后仍然成功
BK2="$TEST_TMP_ROOT/bk-old"
LOG2="$TEST_TMP_ROOT/qemu-old.log"
: >"$LOG2"
QEMU_IMG_MODE=old QEMU_IMG_LOG="$LOG2" "$ENTRY" backup vm -n vm-a -o "$BK2" >/dev/null 2>&1
assert_eq "0" "$?" "backup vm must fall back to a plain convert on qemu without --force-share"
assert_true test -f "$BK2/vms/vm-a/vm-a.qcow2"
