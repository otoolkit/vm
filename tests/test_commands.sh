#!/usr/bin/env bash
# 命令级：用假 virsh/qemu-img 走通备份/快照/健康/清理等主路径。
set -u
. "$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/test_helper.sh"

ENTRY="$TEST_ROOT/bin/vmtoolbox"

# ---- 假后端：放在 PATH 最前面 ----
STUB="$TEST_TMP_ROOT/stubbin"
mkdir -p "$STUB"

# 假 virsh：认几个子命令，返回固定形状
cat >"$STUB/virsh" <<'EOF'
#!/usr/bin/env bash
case "${1:-}" in
  list)
    if [ "${2:-}" = "--all" ] && [ "${3:-}" = "--name" ]; then
      printf 'vm-a\nvm-b\n'
    elif [ "${2:-}" = "--all" ]; then
      printf ' Id Name State\n-------------------------\n  1 vm-a running\n  - vm-b shut off\n'
    fi
    ;;
  domstate)
    case "${2:-}" in
      db-01) printf 'shut off\n' ;;
      *) printf 'running\n' ;;
    esac
    ;;
  domuuid) printf 'aaaaaaaa-bbbb-cccc-dddd-eeeeeeeeeeee\n' ;;
  dominfo)
    printf 'Name:           vm-a\nUUID:           x\nState:          running\n'
    ;;
  domifaddr)
    printf ' Name       MAC address          Protocol     Address\n vnet0      52:54:00:11:22:33    ipv4         192.168.122.10/24\n'
    ;;
  domblklist)
    printf ' Target   Source\n--------------------------------\n vda      %s\n' "${FAKE_DISK:-/tmp/fake-disk.qcow2}"
    ;;
  dumpxml)
    cat <<XEOF
<domain type='kvm'>
  <name>vm-a</name>
  <uuid>aaaaaaaa-bbbb-cccc-dddd-eeeeeeeeeeee</uuid>
  <memory unit='MiB'>2048</memory>
  <vcpu>2</vcpu>
  <devices>
    <disk type='file' device='disk'>
      <source file='${FAKE_DISK:-/tmp/fake-disk.qcow2}'/>
      <target dev='vda' bus='virtio'/>
    </disk>
  </devices>
</domain>
XEOF
    ;;
  snapshot-list)
    if [ "${3:-}" = "--name" ] || [ "${2:-}" = "--name" ]; then
      printf 'snap1\n'
    else
      printf ' Name Creation Time State\n-------------------------------------\n snap1 2024-01-01 00:00:00 +0000 running\n'
    fi
    ;;
  snapshot-create-as | snapshot-revert | snapshot-delete) exit 0 ;;
  net-list | pool-list) printf ' Name State\n---------\n' ;;
  net-dumpxml | pool-dumpxml) printf '<network/>' ;;
  net-info | pool-info) exit 0 ;;
  uri) printf 'qemu:///system\n' ;;
  *) exit 0 ;;
esac
EOF
chmod +x "$STUB/virsh"

# 假 qemu-img —— 输出格式必须与线上真实 qemu-img 一致：
#   virtual size: 20 GiB (21474836480 bytes)
# （旧 mock 写成 "virtual size:20G (...)"，与真实格式差一个空格和单位，
#   导致 VIRTUAL 列解析 bug——真机上取到单位 "GiB"——测试却全绿。）
cat >"$STUB/qemu-img" <<'EOF'
#!/usr/bin/env bash
case "${1:-}" in
  info)
    printf 'image: %s\nfile format: qcow2\nvirtual size: 20 GiB (21474836480 bytes)\n' "${2:-}"
    ;;
  convert)
    # convert -O qcow2 SRC DST
    eval "src=\${$(( $# - 1 ))}"; eval "dst=\${$#}"
    : >"$dst"
    ;;
  create)
    eval "dst=\${$#}"
    : >"$dst"
    ;;
esac
EOF
chmod +x "$STUB/qemu-img"

export PATH="$STUB:$PATH"

# 测试用的临时目录（都写到测试临时区）
BK="$TEST_TMP_ROOT/backups"
DISKDIR="$TEST_TMP_ROOT/disks"
IMGDIR="$TEST_TMP_ROOT/images"
COLL="$TEST_TMP_ROOT/collect"
mkdir -p "$DISKDIR" "$IMGDIR"
FAKE_DISK="$DISKDIR/vm-a.qcow2"
: >"$FAKE_DISK"
export FAKE_DISK
export BACKUP_DIR="$BK" VM_DISK_DIR="$DISKDIR" VM_IMAGES_DIR="$IMGDIR" COLLECT_DIR="$COLL"
export VM_STATE_DIR="$TEST_TMP_ROOT/state"

# CASE: vm list 输出表格
out=$("$ENTRY" vm list 2>/dev/null)
assert_contains "$out" "vm-a" "vm list shows vm-a"
assert_contains "$out" "vm-b" "vm list shows vm-b"
assert_contains "$out" "192.168.122.10" "vm list shows IP"

# CASE: vm info 输出磁盘与快照
out=$("$ENTRY" vm info -n vm-a 2>/dev/null)
assert_contains "$out" "vm-a" "vm info shows name"
assert_contains "$out" "SNAPSHOTS" "vm info shows snapshots"

# CASE: backup vm 产出目录 + MANIFEST + SHA256SUMS
out=$("$ENTRY" backup vm -n vm-a 2>/dev/null)
assert_ne "" "$out" "backup prints the backup dir"
assert_contains "$out" "backup-" "backup dir name has tag"
assert_file_mode "$(printf '%s' "$out")/MANIFEST.txt" 600 "manifest is 600"
assert_true test -f "$out/SHA256SUMS"
assert_true test -f "$out/vms/vm-a/domain.xml"

# CASE: backup list 显示刚才的备份
out=$("$ENTRY" backup list 2>/dev/null)
assert_contains "$out" "total=" "backup list prints total"

# CASE: backup verify 对刚生成的备份通过
_bdir=$(ls -1t "$BK" | head -1)
assert_exit_code 0 "$ENTRY" backup verify "$BK/$_bdir"

# CASE: snapshot create/list
assert_exit_code 0 "$ENTRY" snapshot create -n vm-a -s snap-test
out=$("$ENTRY" snapshot list -n vm-a 2>/dev/null)
assert_contains "$out" "snap1" "snapshot list shows name"

# CASE: snapshot revert 默认演练不真执行（退出 0）
out=$("$ENTRY" snapshot revert -n vm-a -s snap1 2>&1)
assert_contains "$out" "演练" "revert is dry-run by default"

# CASE: health vms 记账输出
out=$("$ENTRY" health vms 2>/dev/null)
assert_contains "$out" "运行中" "health reports running state"
assert_contains "$out" "汇总" "health prints summary"

# CASE: space report 有虚拟机磁盘行
out=$("$ENTRY" space report 2>/dev/null)
assert_contains "$out" "vm-a" "space report lists vm disks"
# VIRTUAL 列必须是解析出的大小（20 GiB ->20G），不是单位残渣（旧 bug 在真机上显示 "GiB"）
assert_contains "$out" "20G" "virtual size parsed from real qemu-img format"

# CASE: clean backups 默认演练（不删）
mkdir -p "$BK/old-backup"
touch -t 202001010000 "$BK/old-backup" 2>/dev/null || touch "$BK/old-backup"
out=$("$ENTRY" clean backups --older-than 1 2>&1)
assert_contains "$out" "过期备份" "clean finds expired backup"
assert_true test -d "$BK/old-backup"

# CASE: clean backups --apply 真删
assert_exit_code 0 "$ENTRY" clean backups --older-than 1 --apply
assert_false test -d "$BK/old-backup"

# CASE: deploy images 列出镜像库
printf 'x' >"$IMGDIR/base.qcow2"
out=$("$ENTRY" deploy images 2>/dev/null)
assert_contains "$out" "base.qcow2" "images list shows image"

# CASE: upgrade status / plan
out=$("$ENTRY" upgrade status 2>/dev/null)
assert_contains "$out" "records=" "upgrade status prints records count"
out=$("$ENTRY" upgrade plan --to v1 2>/dev/null)
assert_contains "$out" "离线升级步骤" "upgrade plan prints steps"

# CASE: cheat 主题可输出
out=$("$ENTRY" cheat vm 2>/dev/null)
assert_contains "$out" "virsh" "cheat vm has virsh commands"

# CASE: diag host 产出目录
out=$("$ENTRY" diag host 2>/dev/null)
assert_ne "" "$out" "diag host prints artifact dir"
assert_true test -d "$out"

# CASE: collect bundle 产出 tar.gz
out=$("$ENTRY" collect bundle 2>/dev/null)
assert_ne "" "$out" "collect bundle prints tar path"
assert_true test -f "$out"

# CASE: exec 在拿不到 IP 时优雅失败（假 domifaddr 有 IP 但 ssh 必然失败）
assert_exit_code 1 "$ENTRY" exec -n vm-a -- true 2>/dev/null

# CASE: 日志不污染 stdout
out=$("$ENTRY" vm list 2>/dev/null)
assert_not_contains "$out" "[INFO]" "no log on stdout"
assert_not_contains "$out" "[ERROR]" "no log on stdout"

# CASE: 操作历史——备份会记账，history 能翻出来
out=$("$ENTRY" backup config 2>/dev/null)
assert_ne "" "$out" "backup config produces a dir"
out=$("$ENTRY" history 2>/dev/null)
assert_contains "$out" "TIME" "history prints table header"
assert_contains "$out" "backup" "history records the backup op"
out=$("$ENTRY" history -n no-such-vm 2>/dev/null)
assert_not_contains "$out" "backup|" "history filters by vm name"

# CASE: vm delete 默认演练——列计划但不动磁盘
out=$("$ENTRY" vm delete -n db-01 2>&1)
assert_contains "$out" "删除计划" "delete shows a plan"
assert_contains "$out" "演练" "delete is dry-run by default"
assert_true test -f "$FAKE_DISK"

# CASE: vm delete --keep-disks 计划里标注保留
out=$("$ENTRY" vm delete -n db-01 --keep-disks 2>&1)
assert_contains "$out" "keep-disks" "keep-disks shown in plan"

# CASE: network 命令出表头
out=$("$ENTRY" network list 2>/dev/null)
assert_contains "$out" "NETWORK" "network list prints header"
out=$("$ENTRY" network vm -n vm-a 2>/dev/null)
assert_contains "$out" "vm-a" "network vm shows the vm"
assert_contains "$out" "IP" "network vm shows ip line"

# CASE: snapshot list --all 全局清单
out=$("$ENTRY" snapshot list --all 2>/dev/null)
assert_contains "$out" "===" "snapshot --all groups by vm"

# CASE: 未知网络动作给建议
out=$("$ENTRY" network lst 2>&1)
assert_contains "$out" "你是想输入" "network suggests near action"

# CASE: --json 机器可读——stdout 必须是合法 JSON（python3 可用时）
json_ok() { printf '%s' "$1" | python3 -c 'import sys, json; json.load(sys.stdin)' 2>/dev/null; }
if command -v python3 >/dev/null 2>&1; then
  out=$("$ENTRY" vm list --json 2>/dev/null)
  assert_true json_ok "$out"
  assert_not_contains "$out" "[INFO]" "json stdout has no logs"
  assert_contains "$out" '"name"' "json has vm names"

  out=$("$ENTRY" backup list --json 2>/dev/null)
  assert_true json_ok "$out"

  out=$("$ENTRY" snapshot list -n vm-a --json 2>/dev/null)
  assert_true json_ok "$out"
  assert_contains "$out" '"snap' "json has snapshot names"

  out=$("$ENTRY" history --json 2>/dev/null)
  assert_true json_ok "$out"
fi
