#!/usr/bin/env bash
#
# restore 子命令：从备份目录恢复虚拟机 / 宿主配置。
# 动作：vm | config | list
# 默认演练（打印将要恢复什么），--apply 才动手。

cmd_restore() {
  local __name="" __from="" __apply="" __force=""
  local __action="" __dir="" __rc=0 __root=""

  cli_opt_init
  cli_opt __name --name -n 1
  cli_opt __from --from -f 1
  cli_opt __apply --apply
  cli_opt __force --force
  cli_opts "$@" || return $?

  app_conf_load || return $?

  __action=${SK_OPTS_LEFT[0]:-vm}
  case "$__action" in
    vm | config | list) ;;
    *)
      vm_suggest_action "$__action" vm config list
      return "$SK_USAGE"
      ;;
  esac

  # 备份目录：-f > 位置参数 > 交互 > 最新备份
  vm_backup_root __root
  if [ -n "$__from" ]; then
    __dir="$__from"
  elif [ -n "${SK_OPTS_LEFT[1]:-}" ]; then
    __dir="${SK_OPTS_LEFT[1]}"
  elif [ -t 0 ]; then
    local __list="" __pick=""
    __list=$(ls -1 "$__root" 2>/dev/null)
    if [ -z "$__list" ]; then
      log_error "没有可用备份（先跑 backup all）"
      return "$SK_PRECOND"
    fi
    # 不能写 if ! ask; then return $? —— `!` 之后 $? 是 0，取消会被当成成功
    ask __pick "选择备份目录（备份根目录下的名字或完整路径）" "" "" || return $?
    case "$__pick" in
      /*) __dir="$__pick" ;;
      *) __dir="$__root/$__pick" ;;
    esac
  fi
  if [ -z "$__dir" ]; then
    log_error "需要 --from <备份目录>（或在交互终端里运行）"
    return "$SK_USAGE"
  fi
  vm_req_out_dir "--from" "$__dir" || return $?
  if [ -n "$__apply" ]; then
    lock_acquire vmtoolbox-restore 10 || return $?
  fi
  if [ ! -d "$__dir" ]; then
    log_error "备份目录不存在: $__dir"
    return "$SK_PRECOND"
  fi

  vm_backup_verify "$__dir" || return $?

  case "$__action" in
    list)
      cmd_restore_list "$__dir"
      return $?
      ;;
    vm)
      cmd_restore_vm "$__dir" "$__name" "$__apply" "$__force"
      return $?
      ;;
    config)
      cmd_restore_config "$__dir" "$__apply"
      return $?
      ;;
  esac
}

# cmd_restore_list DIR —— 列出备份里的 VM 与宿主配置
cmd_restore_list() {
  local __dir=${1:-} __v="" __n=""
  printf '=== 备份内容: %s ===\n' "$__dir"
  if [ -d "$__dir/vms" ]; then
    printf '%s\n' "VMs:"
    while IFS= read -r __v || [ -n "$__v" ]; do
      [ -n "$__v" ] || continue
      printf '  %s\n' "$__v"
    done <<EOF
$(ls -1 "$__dir/vms" 2>/dev/null)
EOF
  fi
  if [ -d "$__dir/host" ]; then
    printf '%s\n' "Host config:"
    while IFS= read -r __n || [ -n "$__n" ]; do
      [ -n "$__n" ] || continue
      printf '  %s\n' "$__n"
    done <<EOF
$(ls -1 "$__dir/host" 2>/dev/null)
EOF
  fi
  return 0
}

# cmd_restore_vm DIR NAME APPLY FORCE —— 恢复单台虚拟机
cmd_restore_vm() {
  local __dir=${1:-} __name=${2:-} __apply=${3:-} __force=${4:-}
  local __xml="" __disks="" __s="" __path="" __base="" __size=0
  local __src="" __dst="" __n=""

  if [ -z "$__name" ]; then
    if [ -t 0 ]; then
      # 从备份清单交互选
      local __list="" __pick=""
      __list=$(ls -1 "$__dir/vms" 2>/dev/null)
      if [ -z "$__list" ]; then
        log_error "备份里没有虚拟机: $__dir/vms"
        return "$SK_PRECOND"
      fi
      printf '%s\n' "可恢复的虚拟机:"
      __n=0
      while IFS= read -r __v || [ -n "$__v" ]; do
        [ -n "$__v" ] || continue
        __n=$((__n + 1))
        printf '  %2d) %s\n' "$__n" "$__v"
      done <<EOF
$__list
EOF
      if ask __pick "选择要恢复的虚拟机" "" ""; then
        __name=$(printf '%s\n' "$__list" | sed -n "${__pick}p")
        case "$__pick" in
          [0-9]*) ;;
          *) __name="$__pick" ;;
        esac
      fi
    fi
    if [ -z "$__name" ]; then
      log_error "需要 --name <虚拟机>（或在交互终端里运行）"
      return "$SK_USAGE"
    fi
  fi

  __xml="$__dir/vms/$__name/domain.xml"
  if [ ! -f "$__xml" ]; then
    log_error "备份里没有虚拟机: ${__name}（${__xml}）"
    return "$SK_PRECOND"
  fi

  # 目标状态检查
  if vm_exists "$__name" 2>/dev/null; then
    if [ -z "$__force" ]; then
      log_error "虚拟机已存在: ${__name}（--force 才覆盖）"
      return "$SK_PRECOND"
    fi
    if vm_is_running "$__name" 2>/dev/null; then
      log_error "虚拟机在运行，拒绝覆盖: ${__name}（先关机）"
      return "$SK_PRECOND"
    fi
    log_warn "将先删除现有定义: $__name"
  fi

  # 从 XML 提取磁盘目标路径
  __disks=$(sed -n 's/.*<source file="\([^"]*\)".*/\1/p' "$__xml")

  printf '=== 恢复计划: %s ===\n' "$__name"
  printf '  域定义: %s\n' "$__xml"
  if [ -n "$__disks" ]; then
    while IFS= read -r __src || [ -n "$__src" ]; do
      [ -n "$__src" ] || continue
      __base=$(basename "$__src")
      __dst="$__src"
      if [ ! -d "$(dirname "$__src")" ]; then
        __dst="$(vm_conf VM_DISK_DIR /var/lib/libvirt/images)/$__base"
      fi
      printf '  磁盘: %s → %s\n' "$__dir/vms/$__name/$__base" "$__dst"
    done <<EOF
$__disks
EOF
  fi

  if [ -z "$__apply" ]; then
    log_warn "演练模式（未恢复）；加 --apply 才真恢复"
    return 0
  fi
  vm_confirm_dangerous "将用备份覆盖恢复 ${__name}（见上方计划，现有同名定义会被处理）" || return 0

  # 真恢复
  if [ -n "$__force" ] && vm_exists "$__name" 2>/dev/null; then
    vm_undefine "$__name" || return $?
  fi

  if [ -n "$__disks" ]; then
    while IFS= read -r __src || [ -n "$__src" ]; do
      [ -n "$__src" ] || continue
      __base=$(basename "$__src")
      __dst="$__src"
      if [ ! -d "$(dirname "$__src")" ]; then
        __dst="$(vm_conf VM_DISK_DIR /var/lib/libvirt/images)/$__base"
      fi
      fs_ensure_dir "$(dirname "$__dst")" 755 || return "$SK_ERR"
      log_info "恢复磁盘: $__base"
      if [ -f "$__dir/vms/$__name/$__base" ]; then
        if os_has_cmd qemu-img; then
          run --no-die qemu-img convert -O qcow2 "$__dir/vms/$__name/$__base" "$__dst" ||
            return "$SK_ERR"
        else
          run --no-die cp "$__dir/vms/$__name/$__base" "$__dst" || return "$SK_ERR"
        fi
      else
        log_warn "备份里没有磁盘文件: $__base"
      fi
    done <<EOF
$__disks
EOF
  fi

  vm_define_file "$__xml" || return $?
  vm_history_add "restore" "$__name" "$__dir"
  log_ok "虚拟机已恢复: $__name"
  log_info "下一步: vmtoolbox vm info -n ${__name}（确认后可 vm start）"
  return 0
}

# cmd_restore_config DIR APPLY —— 恢复网络/存储池定义
cmd_restore_config() {
  local __dir=${1:-} __apply=${2:-} __f="" __name=""
  local __net_done=0 __pool_done=0

  printf '=== 恢复宿主配置: %s ===\n' "$__dir"

  for __f in "$__dir/host"/net-*.xml; do
    [ -f "$__f" ] || continue
    __name=$(basename "$__f")
    __name=${__name#net-}
    __name=${__name%.xml}
    printf '  网络: %s\n' "$__name"
    if [ -n "$__apply" ]; then
      if vm_virsh net-info "$__name" >/dev/null 2>&1; then
        log_warn "网络已存在，跳过: $__name"
      else
        run --no-die vm_virsh net-define "$__f" || return "$SK_ERR"
        run --no-die vm_virsh net-start "$__name" || true
        __net_done=$((__net_done + 1))
      fi
    fi
  done

  for __f in "$__dir/host"/pool-*.xml; do
    [ -f "$__f" ] || continue
    __name=$(basename "$__f")
    __name=${__name#pool-}
    __name=${__name%.xml}
    printf '  存储池: %s\n' "$__name"
    if [ -n "$__apply" ]; then
      if vm_virsh pool-info "$__name" >/dev/null 2>&1; then
        log_warn "存储池已存在，跳过: $__name"
      else
        run --no-die vm_virsh pool-define "$__f" || return "$SK_ERR"
        run --no-die vm_virsh pool-start "$__name" || true
        __pool_done=$((__pool_done + 1))
      fi
    fi
  done

  if [ -n "$__apply" ]; then
    log_ok "宿主配置恢复完成（网络 $__net_done 个，存储池 $__pool_done 个）"
  else
    log_warn "演练模式（未恢复）；加 --apply 才真恢复"
  fi
  return 0
}

cli_cmd restore "从备份恢复虚拟机 / 宿主配置（默认演练）" "restore [vm|config|list] [-n NAME] [-f BACKUPDIR] [--apply] [--force]"
