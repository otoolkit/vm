#!/usr/bin/env bash
#
# cheat 子命令：离线命令速查卡（纯文本）。
# 动作：all | vm | backup | snapshot | deploy | upgrade | troubleshoot

cmd_cheat() {
  local __topic=""

  cli_opt_init
  cli_opts "$@" || return $?
  app_conf_load || return $?

  __topic=${SK_OPTS_LEFT[0]:-all}
  case "$__topic" in
    vm | backup | snapshot | deploy | upgrade | troubleshoot | all) ;;
    *)
      log_error "未知主题: ${__topic}（可用: vm|backup|snapshot|deploy|upgrade|troubleshoot|all）"
      return "$SK_USAGE"
      ;;
  esac

  case "$__topic" in
    vm) cheat_vm ;;
    backup) cheat_backup ;;
    snapshot) cheat_snapshot ;;
    deploy) cheat_deploy ;;
    upgrade) cheat_upgrade ;;
    troubleshoot) cheat_troubleshoot ;;
    all)
      cheat_vm
      cheat_backup
      cheat_snapshot
      cheat_deploy
      cheat_upgrade
      cheat_troubleshoot
      ;;
  esac
  return 0
}

cheat_vm() {
  log_section "虚拟机管理"
  cat <<'EOF'
# ---- virsh 原生 ----
virsh list --all                       # 全部虚拟机（含关机）
virsh start  <vm>                      # 启动
virsh shutdown <vm>                    # 优雅关机（ACPI）
virsh destroy <vm>                     # 强制断电
virsh reboot <vm>                      # 重启
virsh dominfo <vm>                     # 详情
virsh domifaddr <vm>                   # 客户机 IP（需 qemu-guest-agent 或 DHCP）
virsh domblklist <vm>                  # 磁盘列表
virsh dumpxml <vm> > vm.xml            # 导出域定义
virsh define vm.xml                    # 从 XML 定义
virsh undefine <vm>                    # 删除定义（不动磁盘）

# ---- vmtoolbox ----
vmtoolbox vm list                      # 表格：名称/状态/IP
vmtoolbox vm info -n <vm>              # 单台详情
vmtoolbox vm start|shutdown|stop|reboot -n <vm>
vmtoolbox exec -n <vm> -- <命令>       # 在客户机里执行
EOF
}

cheat_backup() {
  log_section "备份与恢复"
  cat <<'EOF'
# ---- 备份 ----
vmtoolbox backup all                   # 备份全部 VM + 宿主配置
vmtoolbox backup vm -n <vm>            # 备份单台（定义+磁盘）
vmtoolbox backup list                  # 备份清单
vmtoolbox backup verify <目录>          # 校验 SHA256
vmtoolbox backup prune --apply         # 清理过期备份

# ---- 恢复（默认演练）----
vmtoolbox restore list -f <备份目录>
vmtoolbox restore vm -n <vm> -f <备份目录>          # 演练
vmtoolbox restore vm -n <vm> -f <备份目录> --apply   # 真恢复
vmtoolbox restore config -f <备份目录> --apply

# ---- 备份目录结构 ----
# <备份根>/<TAG>-<时间戳>/
#   MANIFEST.txt  SHA256SUMS
#   host/         网络与存储池定义
#   vms/<vm>/domain.xml + *.qcow2
EOF
}

cheat_snapshot() {
  log_section "快照"
  cat <<'EOF'
# ---- vmtoolbox ----
vmtoolbox snapshot create -n <vm> -s pre-upgrade   # 建快照
vmtoolbox snapshot list -n <vm>                    # 快照列表
vmtoolbox snapshot revert -n <vm> -s <snap> --apply # 回滚并重启
vmtoolbox snapshot delete -n <vm> -s <snap> --apply

# ---- virsh 原生 ----
virsh snapshot-create-as <vm> <snap> [描述]
virsh snapshot-list <vm>
virsh snapshot-revert <vm> <snap>
virsh snapshot-delete <vm> <snap>
EOF
}

cheat_deploy() {
  log_section "部署"
  cat <<'EOF'
# ---- 前置：把离线镜像放进镜像库 ----
# cp base.qcow2 /var/lib/vmtoolbox/images/
vmtoolbox deploy preflight              # 部署预检
vmtoolbox deploy images                 # 镜像库清单

# ---- 创建 / 克隆 ----
vmtoolbox deploy create -n web1 --image base.qcow2 --cpu 2 --mem 2048 --disk 40
vmtoolbox deploy create -n web2 --image base.qcow2 --full      # 全量拷贝
vmtoolbox deploy create -n web3 --image base.qcow2 --no-start  # 只建不启
vmtoolbox deploy clone --from web1 --name web1-backup           # 克隆（源需关机）

# ---- qemu-img ----
qemu-img info base.qcow2               # 看虚拟/实际大小
qemu-img create -f qcow2 -b base.qcow2 overlay.qcow2 20G    # 链接克隆
qemu-img convert -O qcow2 src.qcow2 dst.qcow2            # 全量转（可压缩）
EOF
}

cheat_upgrade() {
  log_section "升级（离线）"
  cat <<'EOF'
# ---- 工作流 ----
vmtoolbox upgrade precheck -n <vm>     # 备份新鲜度/离线包/SSH 可达
vmtoolbox upgrade plan --to <VER>      # 打印升级步骤
# 把 .deb / .rpm 放进 /var/lib/vmtoolbox/upgrade-pkgs/
vmtoolbox upgrade apply -n <vm> --to <VER> [--reboot]
vmtoolbox upgrade status               # 升级记录

# ---- 升级前先保障 ----
vmtoolbox backup vm -n <vm>
vmtoolbox snapshot create -n <vm> -s pre-upgrade
EOF
}

cheat_troubleshoot() {
  log_section "排障路径"
  cat <<'EOF'
# ---- 顺序 ----
vmtoolbox health all                   # 先看健康（退出码 0=可接受，1=有 FAIL）
vmtoolbox diag vm -n <vm>              # 单台排障取材
vmtoolbox diag host                    # 宿主机取材
vmtoolbox logs vm -n <vm> -t 200       # 看 qemu 日志尾部
vmtoolbox logs host                    # libvirtd 日志
vmtoolbox collect bundle               # 一键打包现场给同事

# ---- 常用排查命令 ----
virsh domblklist <vm>                  # 磁盘是否掉
qemu-img check disk.qcow2              # 镜像一致性
virsh domstate <vm>                    # 域状态
# qemu 日志默认在 /var/log/libvirt/qemu/<vm>.log
EOF
}

cli_cmd cheat "离线命令速查卡" "cheat [all|vm|backup|snapshot|deploy|upgrade|troubleshoot]"
