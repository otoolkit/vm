#!/usr/bin/env bash
#
# doctor 子命令：工具链与环境自检（只读）。
# 退出码：0=一切可用（可有 WARN），1=有 FAIL 项。

cmd_doctor() {
  cli_opt_init
  cli_opts "$@" || return $?
  app_conf_load || return $?

  local __be="" __p="" __d="" __w=""

  vm_check_begin "工具链自检"

  # 后端
  vm_backend __be
  case "$__be" in
    libvirt)
      vm_check_ok "虚拟化后端: libvirt（$(vm_tool_version virsh)）"
      ;;
    qemu)
      vm_check_warn "虚拟化后端: qemu（无 virsh，域管理类动作不可用）"
      ;;
    *)
      vm_check_fail "虚拟化后端: none（缺 virsh 与 qemu-img）"
      ;;
  esac

  # 工具
  local __t=""
  for __t in virsh qemu-img tar; do
    if os_has_cmd "$__t"; then
      vm_check_ok "工具可用: $__t"
    else
      case "$__t" in
        virsh | qemu-img)
          vm_check_fail "工具缺失: $__t"
          ;;
        *)
          vm_check_warn "工具缺失: $__t"
          ;;
      esac
    fi
  done
  for __t in ssh shasum sha256sum; do
    if os_has_cmd "$__t"; then
      vm_check_ok "工具可用: $__t"
    else
      vm_check_skip "工具缺失: ${__t}（相关能力降级）"
    fi
  done

  # 硬件虚拟化
  if [ -e /dev/kvm ]; then
    vm_check_ok "/dev/kvm 存在（硬件加速可用）"
  else
    vm_check_warn "/dev/kvm 不存在（嵌套/裸机虚拟化不可用或未加载 kvm 模块）"
  fi

  # libvirt 服务
  if os_has_cmd virsh; then
    if vm_virsh list --all >/dev/null 2>&1; then
      vm_check_ok "libvirt 可连接（$(vm_virsh uri 2>/dev/null | head -1)）"
    else
      vm_check_fail "libvirt 连不上（libvirtd 没起来或没权限）"
    fi
  fi

  # 目录可写性（doctor 保持只读：只看父目录可写性，不真正建目录）
  vm_backup_root __d
  # 最近的已存在祖先目录：只判 dirname 一层在父链缺失时（如全新机器还没有
  # /var/backups）会把“能 mkdir -p 成功”误报成不可创建，还错怪没用 root。
  __w=$__d
  while [ ! -d "$__w" ] && [ "$__w" != "/" ]; do
    __w=$(dirname "$__w")
  done
  if [ -d "$__d" ]; then
    if [ -w "$__d" ]; then
      vm_check_ok "备份目录可写: $__d"
    else
      vm_check_fail "备份目录不可写: $__d"
    fi
  elif [ -w "$__w" ]; then
    vm_check_ok "备份目录可创建: $__d"
  else
    vm_check_warn "备份目录不可创建: ${__d}（改 BACKUP_DIR 或用 root 运行）"
  fi

  vm_collect_root __d
  # 最近的已存在祖先目录：只判 dirname 一层在父链缺失时（如全新机器还没有
  # /var/backups）会把“能 mkdir -p 成功”误报成不可创建，还错怪没用 root。
  __w=$__d
  while [ ! -d "$__w" ] && [ "$__w" != "/" ]; do
    __w=$(dirname "$__w")
  done
  if [ -d "$__d" ]; then
    if [ -w "$__d" ]; then
      vm_check_ok "收集目录可写: $__d"
    else
      vm_check_fail "收集目录不可写: $__d"
    fi
  elif [ -w "$__w" ]; then
    vm_check_ok "收集目录可创建: $__d"
  else
    vm_check_warn "收集目录不可创建: ${__d}（改 COLLECT_DIR 或用 root 运行）"
  fi

  # 配置文件
  if [ -f "$APP_CONF" ]; then
    vm_check_ok "配置文件: $APP_CONF"
  else
    vm_check_skip "无配置文件（用内置默认值；可 cp config.example config）"
  fi

  # 备份新鲜度（有备份目录才看）
  vm_backup_root __d
  if [ -d "$__d" ]; then
    local __newest="" __age_h="" __max=48
    __max=$(vm_conf HEALTH_BACKUP_MAX_AGE_HOURS 48)
    __newest=$(ls -1t "$__d" 2>/dev/null | head -1)
    if [ -n "$__newest" ]; then
      __age_h=$((($(date +%s) - $(stat -c '%Y' "$__d/$__newest" 2>/dev/null || stat -f '%m' "$__d/$__newest" 2>/dev/null || date +%s)) / 3600))
      if [ "$__age_h" -le "$__max" ]; then
        vm_check_ok "最近备份: ${__newest}（${__age_h}h 前）"
      else
        vm_check_warn "最近备份太旧: ${__newest}（${__age_h}h 前 > ${__max}h）"
      fi
    else
      vm_check_warn "备份目录是空的: $__d"
    fi
  else
    vm_check_skip "还没有备份目录"
  fi

  vm_check_end
}

cli_cmd doctor "工具链与环境自检（只读）" "doctor"
