#!/usr/bin/env bash
#
# upgrade 子命令：离线升级工作流（precheck / plan / apply / status）。
# 客户机升级走 SSH + 本地离线包；状态落 vm_state_dir/upgrade.log。

cmd_upgrade() {
  local __name="" __to="" __pkgdir="" __reboot="" __action=""

  cli_opt_init
  cli_opt __name --name -n 1
  cli_opt __to --to "" 1
  cli_opt __pkgdir --pkg-dir "" 1
  cli_opt __reboot --reboot
  cli_opts "$@" || return $?

  app_conf_load || return $?

  __action=${SK_OPTS_LEFT[0]:-status}
  case "$__action" in
    precheck | plan | apply | status) ;;
    *)
      vm_suggest_action "$__action" precheck plan apply status
      return "$SK_USAGE"
      ;;
  esac

  case "$__action" in
    status)
      cmd_upgrade_status
      ;;
    precheck)
      cmd_upgrade_precheck "$__name"
      ;;
    plan)
      cmd_upgrade_plan "${__to:-}"
      ;;
    apply)
      cmd_upgrade_apply "$__name" "$__to" "$__pkgdir" "$__reboot"
      ;;
  esac
}

# cmd_upgrade_status —— 打印升级记录
cmd_upgrade_status() {
  local __sdir="" __log=""
  vm_state_dir __sdir
  __log="$__sdir/upgrade.log"
  if [ ! -f "$__log" ]; then
    log_info "还没有升级记录（${__log}）"
    printf 'records=0\n'
    return 0
  fi
  printf '%s\n' "# 升级记录（最近 20 条）"
  tail -20 "$__log"
  return 0
}

# cmd_upgrade_precheck NAME —— 升级前检查
cmd_upgrade_precheck() {
  local __name=${1:-} __pkgdir="" __max="" __root="" __latest="" __age_h=""
  local __ip="" __user="" __key="" __opts="" __rc=0
  __pkgdir=$(vm_conf UPGRADE_PKG_DIR "/var/lib/vmtoolbox/upgrade-pkgs")
  __max=$(vm_conf HEALTH_BACKUP_MAX_AGE_HOURS 48)
  __user=$(vm_conf SSH_USER root)
  __key=$(vm_conf SSH_KEY "")
  __opts=$(vm_conf SSH_OPTS "-o BatchMode=yes -o ConnectTimeout=5")

  vm_check_begin "升级预检"

  # 备份新鲜度
  vm_backup_root __root
  if [ -d "$__root" ]; then
    __latest=$(ls -1t "$__root" 2>/dev/null | head -1)
    if [ -n "$__latest" ]; then
      __age_h=$((($(date +%s) - $(stat -c '%Y' "$__root/$__latest" 2>/dev/null || echo 0)) / 3600))
      if [ "$__age_h" -le "$__max" ]; then
        vm_check_ok "备份新鲜: ${__latest}（${__age_h}h 前）"
      else
        vm_check_fail "备份过旧: ${__latest}（${__age_h}h > ${__max}h；先跑 backup all）"
      fi
    else
      vm_check_fail "没有备份（先跑 backup all）"
    fi
  else
    vm_check_fail "备份目录不存在: ${__root}（先跑 backup all）"
  fi

  # 离线包（逐个 glob 判定：ls 遇到不命中的通配会整体失败，只放 .deb 会误判为空）
  local __has_pkg=0 __pf=""
  for __pf in "$__pkgdir"/*.deb "$__pkgdir"/*.rpm; do
    if [ -f "$__pf" ]; then
      __has_pkg=1
      break
    fi
  done
  if [ -d "$__pkgdir" ] && [ "$__has_pkg" -eq 1 ]; then
    local __n=0 __cf=""
    for __cf in "$__pkgdir"/*.deb "$__pkgdir"/*.rpm; do
      if [ -f "$__cf" ]; then
        __n=$((__n + 1))
      fi
    done
    vm_check_ok "离线包目录有 $__n 个包: $__pkgdir"
  else
    vm_check_warn "离线包目录为空或不存在: ${__pkgdir}（升级需要本地 .deb/.rpm）"
  fi

  # 目标 VM
  if [ -n "$__name" ]; then
    vm_need_backend libvirt || __rc=$?
    if [ -n "$__name" ] && vm_exists "$__name" 2>/dev/null; then
      if vm_is_running "$__name" 2>/dev/null; then
        vm_check_ok "虚拟机在运行: $__name"
      else
        vm_check_warn "虚拟机未运行: $__name"
      fi
      vm_ip __ip "$__name"
      if [ -n "$__ip" ]; then
        vm_check_ok "拿得到 IP: $__ip"
        # SSH 可达性
        if [ -n "$__key" ] && [ -f "$__key" ]; then
          __key="-i $__key"
        else
          __key=""
        fi
        # shellcheck disable=SC2086
        if run --no-die ssh $__opts $__key -o ConnectTimeout=5 "$__user@$__ip" true 2>/dev/null; then
          vm_check_ok "SSH 可达: $__user@$__ip"
        else
          vm_check_fail "SSH 不可达: $__user@${__ip}（检查 SSH_USER/SSH_KEY/SSH_OPTS）"
        fi
      else
        vm_check_fail "拿不到 IP: ${__name}（qemu-guest-agent 或 DHCP 租约）"
      fi
    elif [ -n "$__name" ]; then
      vm_check_fail "虚拟机不存在: $__name"
    fi
  else
    vm_check_skip "未指定目标虚拟机（--name），跳过 VM 项"
  fi

  vm_check_end
}

# cmd_upgrade_plan TO —— 打印离线升级步骤
cmd_upgrade_plan() {
  local __to=${1:-} __pkgdir=""
  if [ -n "$__to" ]; then
    vm_req_version "$__to" || return $?
  fi
  __pkgdir=$(vm_conf UPGRADE_PKG_DIR "/var/lib/vmtoolbox/upgrade-pkgs")

  printf '=== 离线升级步骤%s ===\n' "${__to:+（目标 ${__to}）}"
  printf '  0) 预检:      vmtoolbox upgrade precheck -n <vm>\n'
  printf '  1) 备份:      vmtoolbox backup vm -n <vm>\n'
  printf '  2) 快照:      vmtoolbox snapshot create -n <vm>\n'
  printf '  3) 离线包:    放进 %s（.deb/.rpm）\n' "$__pkgdir"
  printf '  4) 分发+安装: vmtoolbox upgrade apply -n <vm>%s\n' "${__to:+ --to $__to}"
  printf '  5) 验证:      vmtoolbox health vms -n <vm> && vmtoolbox exec -n <vm> -- cat /etc/os-release\n'
  printf '  6) 清理:      vmtoolbox clean logs --apply\n'
  printf '  7) 保留记录:  vmtoolbox upgrade status\n'
  return 0
}

# cmd_upgrade_apply NAME TO PKGDIR REBOOT —— 执行升级
cmd_upgrade_apply() {
  local __name=${1:-} __to=${2:-} __pkgdir=${3:-} __reboot=${4:-}
  local __ip="" __user="" __key="" __opts="" __sdir="" __log="" __rc=0

  if [ -z "$__name" ]; then
    if [ -t 0 ]; then
      vm_ask_name __name "选择要升级的虚拟机" || return $?
    fi
  fi
  if [ -z "$__name" ]; then
    log_error "需要 --name <虚拟机>"
    return "$SK_USAGE"
  fi
  if [ -n "$__to" ]; then
    vm_req_version "$__to" || return $?
  fi
  vm_need_backend libvirt || return $?
  lock_acquire vmtoolbox-upgrade 10 || return $?
  if ! vm_exists "$__name" 2>/dev/null; then
    log_error "虚拟机不存在: $__name"
    return "$SK_PRECOND"
  fi
  if [ -z "$__pkgdir" ]; then
    __pkgdir=$(vm_conf UPGRADE_PKG_DIR "/var/lib/vmtoolbox/upgrade-pkgs")
  fi
  local __has_pkg=0 __pf=""
  for __pf in "$__pkgdir"/*.deb "$__pkgdir"/*.rpm; do
    if [ -f "$__pf" ]; then
      __has_pkg=1
      break
    fi
  done
  if [ ! -d "$__pkgdir" ] || [ "$__has_pkg" -eq 0 ]; then
    log_error "离线包目录为空: ${__pkgdir}（先放入 .deb/.rpm）"
    return "$SK_PRECOND"
  fi
  if ! vm_is_running "$__name" 2>/dev/null; then
    log_error "虚拟机未运行: ${__name}（先 start）"
    return "$SK_PRECOND"
  fi
  vm_ip __ip "$__name"
  if [ -z "$__ip" ]; then
    log_error "拿不到 IP: $__name"
    return "$SK_PRECOND"
  fi

  __user=$(vm_conf SSH_USER root)
  __key=$(vm_conf SSH_KEY "")
  __opts=$(vm_conf SSH_OPTS "-o BatchMode=yes -o ConnectTimeout=5")
  if [ -n "$__key" ] && [ -f "$__key" ]; then
    __key="-i $__key"
  else
    __key=""
  fi

  vm_confirm_dangerous "将对 ${__name} 执行离线升级${__to:+ → $__to}（安装包进客户机，不可自动回滚）" || return 0
  log_info "升级目标: $__name @ $__ip${__to:+（→ ${__to}）}"

  # 1. 分发离线包
  log_info "分发离线包: $__pkgdir → /tmp/vmtoolbox-upgrade/"
  # shellcheck disable=SC2086
  run ssh $__opts $__key "$__user@$__ip" -- 'mkdir -p /tmp/vmtoolbox-upgrade' || return $?
  # shellcheck disable=SC2086
  run scp $__opts $__key -r "$__pkgdir"/* "$__user@$__ip:/tmp/vmtoolbox-upgrade/" || return $?

  # 2. 安装（按包扩展名）
  log_info "安装离线包"
  # shellcheck disable=SC2086
  run ssh $__opts $__key "$__user@$__ip" -- bash -s <<'EOS' || __rc=$?
set -e
cd /tmp/vmtoolbox-upgrade
if ls *.deb >/dev/null 2>&1; then
  dpkg -i *.deb || true
fi
if ls *.rpm >/dev/null 2>&1; then
  rpm -Uvh *.rpm || true
fi
ls -la
EOS

  # 3. 可选重启
  if [ -n "$__reboot" ] && [ "$__rc" -eq 0 ]; then
    log_info "重启虚拟机: $__name"
    # shellcheck disable=SC2086
    run ssh $__opts $__key "$__user@$__ip" -- reboot || true
  fi

  # 4. 记录
  vm_state_dir __sdir
  fs_ensure_dir "$__sdir" 755 || true
  __log="$__sdir/upgrade.log"
  {
    printf '%s vm=%s to=%s ip=%s rc=%s\n' \
      "$(date '+%F %T')" "$__name" "${__to:-?}" "$__ip" "$__rc"
  } >>"$__log" 2>/dev/null || true

  if [ "$__rc" -eq 0 ]; then
    vm_history_add "upgrade.apply" "$__name" "to=${__to:-?} rc=$__rc"
    log_ok "升级执行完成: ${__name}（记录见 ${__log}）"
    log_info "下一步: vmtoolbox upgrade status"
  else
    log_error "升级执行有失败步骤: ${__name}（记录见 ${__log}）"
  fi
  return "$__rc"
}

cli_cmd upgrade "离线升级（precheck/plan/apply/status）" "upgrade [precheck|plan|apply|status] [-n NAME] [--to VER] [--pkg-dir DIR] [--reboot]"
