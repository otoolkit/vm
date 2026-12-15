#!/usr/bin/env bash
# 演示环境：假 virsh/qemu-img + 假磁盘 + 演示配置，让 vmtoolbox 在没有虚拟化的
# 机器上也能跑出真实感的输出（给文档截图用，不进产品路径）。
# 用法： source tools/demo-env.sh   （会 export PATH/VTB_HOME/BACKUP_DIR 等）
set -euo pipefail

DEMO_DIR=${DEMO_DIR:-/tmp/vmtoolbox-demo}
FAKE_DISK_DIR="$DEMO_DIR/disks"
export FAKE_DISK_DIR

mkdir -p "$DEMO_DIR/bin" "$FAKE_DISK_DIR" "$DEMO_DIR/backups" "$DEMO_DIR/images"

# ---- 假 virsh：三台演示虚机 ----
#   web-01    running  192.168.122.10
#   db-01     shut off
#   cache-01  running  192.168.122.31
cat >"$DEMO_DIR/bin/virsh" <<'STUB'
#!/usr/bin/env bash
cmd=${1:-}
shift || true
case "$cmd" in
  list)
    if [ "${1:-}" = "--all" ] && [ "${2:-}" = "--name" ]; then
      printf 'web-01\ndb-01\ncache-01\n'
    elif [ "${1:-}" = "--all" ]; then
      printf ' Id   Name       State\n-----------------------------\n  2   web-01     running\n  -   db-01      shut off\n  3   cache-01   running\n'
    fi
    ;;
  domstate)
    case "${1:-}" in
      db-01) printf 'shut off\n' ;;
      *) printf 'running\n' ;;
    esac
    ;;
  domuuid)
    case "${1:-}" in
      web-01) printf 'a1b2c3d4-0001-4a00-9000-web00000001\n' ;;
      db-01) printf 'a1b2c3d4-0002-4a00-9000-db000000002\n' ;;
      *) printf 'a1b2c3d4-0003-4a00-9000-cache000003\n' ;;
    esac
    ;;
  dominfo)
    n=${1:-web-01}
    case "$n" in
      web-01 | db-01 | cache-01) ;;
      *) exit 1 ;;
    esac
    printf 'Id:             2\nName:           %s\nUUID:           a1b2c3d4-0001-4a00-9000-web00000001\nOS Type:        hvm\nState:          running\nCPU(s):         2\nCPU time:       12.4s\nMemory:         2048 MiB\nMax memory:     2048 MiB\n' "$n"
    ;;
  domifaddr)
    case "${1:-}" in
      web-01) printf ' Name       MAC address          Protocol     Address\n vnet0      52:54:00:12:34:56    ipv4         192.168.122.10/24\n' ;;
      cache-01) printf ' Name       MAC address          Protocol     Address\n vnet2      52:54:00:aa:bb:cc    ipv4         192.168.122.31/24\n' ;;
      *) printf ' Name       MAC address          Protocol     Address\n' ;;
    esac
    ;;
  domblklist)
    n=${1:-web-01}
    printf ' Target   Source\n----------------------------------\n vda      %s/%s.qcow2\n' "${FAKE_DISK_DIR:?}" "$n"
    ;;
  dumpxml)
    n=${1:-web-01}
    cat <<XML
<domain type='kvm'>
  <name>$n</name>
  <uuid>a1b2c3d4-0001-4a00-9000-web00000001</uuid>
  <memory unit='MiB'>2048</memory>
  <vcpu placement='static'>2</vcpu>
  <devices>
    <disk type='file' device='disk'>
      <driver name='qemu' type='qcow2'/>
      <source file='${FAKE_DISK_DIR}/$n.qcow2'/>
      <target dev='vda' bus='virtio'/>
    </disk>
    <interface type='network'>
      <source network='default'/>
      <model type='virtio'/>
    </interface>
  </devices>
</domain>
XML
    ;;
  snapshot-list)
    if [ "${2:-}" = "--name" ] || [ "${1:-}" = "--name" ]; then
      printf 'pre-upgrade\n'
    else
      printf ' Name          Creation Time             State\n--------------------------------------------------\n pre-upgrade   2026-01-01 10:00:00 +0800  shutoff\n'
    fi
    ;;
  snapshot-create-as | snapshot-revert | snapshot-delete | start | shutdown | destroy | reboot)
    exit 0
    ;;
  net-list | pool-list)
    printf ' Name      State\n-----------------\n default   active\n'
    ;;
  net-dumpxml | pool-dumpxml) printf '<network/>' ;;
  net-info | pool-info) exit 0 ;;
  uri) printf 'qemu:///system\n' ;;
  *) exit 0 ;;
esac
STUB

# ---- 假 qemu-img ----
cat >"$DEMO_DIR/bin/qemu-img" <<'STUB'
#!/usr/bin/env bash
case "${1:-}" in
  info)
    printf 'image: %s\nfile format: qcow2\nvirtual size: 20 GiB (21474836480 bytes)\nimage size: 512 MiB (536870912 bytes)\n' "${2:-}"
    ;;
  convert)
    eval "dst=\${$#}"
    : >"$dst"
    ;;
  create)
    # qemu-img create [-f fmt] [-b backing] DST [SIZE] —— 目标倒数第二/一个非尺寸参数
    eval "last=\${$#}"
    case "$last" in
      *G | *M | *g | *m | *B | *b)
        eval "dst=\${$(( $# - 1 ))}"
        ;;
      *)
        eval "dst=$last"
        ;;
    esac
    : >"$dst"
    ;;
esac
STUB

chmod +x "$DEMO_DIR/bin/virsh" "$DEMO_DIR/bin/qemu-img"

# ---- 假磁盘（稀疏小文件，够 du/stat 演示）----
for n in web-01 db-01 cache-01; do
  [ -f "$FAKE_DISK_DIR/$n.qcow2" ] || dd if=/dev/zero of="$FAKE_DISK_DIR/$n.qcow2" bs=1m count=3 2>/dev/null
done

# ---- 演示配置 + 演示备份（一个新鲜、一个过期，喂给 clean/space）----
DEMO_CONF="$DEMO_DIR/demo.conf"
cat >"$DEMO_CONF" <<CONF
BACKUP_DIR=$DEMO_DIR/backups
VM_IMAGES_DIR=$DEMO_DIR/images
VM_DISK_DIR=$FAKE_DISK_DIR
HEALTH_DISK_THRESHOLD=85
CONF

# 新鲜备份（今天）与过期备份（40 天前）
TS=$(date +%Y%m%d%H%M%S)
mkdir -p "$DEMO_DIR/backups/backup-$TS/vms/web-01"
printf 'action=vm\ncreated=demo\n' >"$DEMO_DIR/backups/backup-$TS/MANIFEST.txt"
printf 'demo\n' >"$DEMO_DIR/backups/backup-$TS/vms/web-01/domain.xml"
cp "$FAKE_DISK_DIR/web-01.qcow2" "$DEMO_DIR/backups/backup-$TS/vms/web-01/web-01.qcow2" 2>/dev/null || true
OLD="$DEMO_DIR/backups/backup-20250101000000"
mkdir -p "$OLD/vms/db-01"
printf 'action=vm\n' >"$OLD/MANIFEST.txt"
touch -t 202501010000 "$OLD" 2>/dev/null || touch -d '40 days ago' "$OLD" 2>/dev/null || true

# 镜像库里放一个基镜像
[ -f "$DEMO_DIR/images/base.qcow2" ] || dd if=/dev/zero of="$DEMO_DIR/images/base.qcow2" bs=1m count=2 2>/dev/null

export PATH="$DEMO_DIR/bin:$PATH"
export VTB_HOME="$DEMO_CONF"
export BACKUP_DIR="$DEMO_DIR/backups"
export VM_DISK_DIR="$FAKE_DISK_DIR"
export VM_IMAGES_DIR="$DEMO_DIR/images"
export VM_STATE_DIR="$DEMO_DIR/state"

# 离线升级包目录（喂给 upgrade apply 的前置检查，菜单演示要走到二次确认）
export UPGRADE_PKG_DIR="$DEMO_DIR/upgrade-pkgs"
mkdir -p "$UPGRADE_PKG_DIR"
[ -f "$UPGRADE_PKG_DIR/demo-pkg.deb" ] || printf 'demo\n' >"$UPGRADE_PKG_DIR/demo-pkg.deb"

# 预置演示历史（只在空时写，避免每次叠加）
mkdir -p "$DEMO_DIR/state"
if [ ! -f "$DEMO_DIR/state/history.log" ]; then
  cat >"$DEMO_DIR/state/history.log" <<'HIST'
2026-01-05 09:12:44|deploy.create|web-01|cpu=2 mem=2048 disk=20 image=base.qcow2
2026-01-05 09:13:02|snapshot.create|web-01|pre-upgrade
2026-01-05 09:15:10|vm.start|web-01|
2026-01-06 14:02:21|backup|vm|/var/backups/vmtoolbox/backup-20260106140221
HIST
fi

# ---- 假 qemu 日志（喂给 logs/diag）----
QEMU_LOG_DIR="$DEMO_DIR/qemu-logs"
mkdir -p "$QEMU_LOG_DIR"
if [ ! -f "$QEMU_LOG_DIR/web-01.log" ]; then
  cat >"$QEMU_LOG_DIR/web-01.log" <<'LOG'
2026-01-10 09:12:01.101+0800: starting QEMU 8.2.0
2026-01-10 09:12:01.210+0800: -incoming defer: waiting for process to start
2026-01-10 09:12:02.004+0800: domain is running
2026-01-10 11:30:44.881+0800: guest agent opened channel
2026-01-10 14:02:10.552+0800: WARNING: guest disk vda I/O latency 85ms
2026-01-10 14:02:11.019+0800: guest agent ping timeout (1st)
2026-01-10 14:02:16.020+0800: guest agent ping timeout (2nd)
2026-01-10 14:02:21.021+0800: guest agent ping recovered
2026-01-10 16:44:03.774+0800: spice client closed
LOG
fi
export LIBVIRT_LOG_DIR="$QEMU_LOG_DIR"
