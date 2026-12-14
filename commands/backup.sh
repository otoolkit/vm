#!/usr/bin/env bash
#
# backup 子命令：离线环境下把虚拟机落成可搬运的备份目录。
# 动作：all | vm | config | list | verify | prune
# 数据走 stdout，进度走 log_*。

cmd_backup() {
  local __name="" __outdir="" __apply="" __action=""
  local __dir="" __rc=0

  cli_opt_init
  cli_opt __name --name -n 1
  cli_opt __outdir --output-dir -o 1
  cli_opt __apply --apply
  cli_opt __json --json -j
  cli_opts "$@" || return $?

  app_conf_load || return $?

  __action=${SK_OPTS_LEFT[0]:-all}

  case "$__action" in
    list)
      if [ -n "$__json" ]; then
        cmd_backup_list_json
      else
        cmd_backup_list
      fi
      return $?
      ;;
    verify)
      cmd_backup_verify "${SK_OPTS_LEFT[1]:-}"
      return $?
      ;;
    info)
      cmd_backup_info "${SK_OPTS_LEFT[1]:-}"
      return $?
      ;;
    prune)
      cmd_backup_prune "$__apply"
      return $?
      ;;
    all | vm | config) ;;
    *)
      vm_suggest_action "$__action" all vm config list verify prune info
      return "$SK_USAGE"
      ;;
  esac

  vm_need_backend libvirt || return $?

  if [ -n "$__outdir" ]; then
    vm_req_out_dir "--output-dir" "$__outdir" || return $?
    __dir="$__outdir"
  else
    vm_new_backup_dir __dir "backup" || return $?
  fi
  lock_acquire vmtoolbox-backup 10 || return $?
  fs_ensure_dir "$__dir" 700 || return "$SK_ERR"

  log_info "备份目录: $__dir"

  case "$__action" in
    vm)
      if [ -z "$__name" ]; then
        if ! vm_ask_name __name "选择虚拟机"; then
          log_error "需要 --name <虚拟机>（或在交互终端里运行）"
          return "$SK_USAGE"
        fi
      fi
      vm_backup_vm "$__name" "$__dir" || return $?
      ;;
    config)
      vm_backup_config "$__dir" || return $?
      ;;
    all)
      vm_backup_config "$__dir" || __rc=$?
      local __n=""
      while IFS= read -r __n || [ -n "$__n" ]; do
        [ -n "$__n" ] || continue
        log_info "备份虚拟机: $__n"
        if ! vm_backup_vm "$__n" "$__dir"; then
          log_warn "「${__n}」备份失败，继续其余虚拟机"
          __rc=$SK_ERR
        fi
      done <<EOF
$(vm_list)
EOF
      ;;
  esac

  vm_backup_write_manifest "$__dir" "$__action" || true
  vm_history_add "backup" "$__action" "$__dir"
  log_ok "备份完成: $__dir"
  log_info "下一步: vmtoolbox backup verify $__dir"
  printf '%s\n' "$__dir"
  return "$__rc"
}

# cmd_backup_list —— 列出备份根目录下所有备份
cmd_backup_list() {
  vm_backup_list
  return $?
}

# cmd_backup_list_json —— 机器可读备份清单（stdout 单行 JSON）
cmd_backup_list_json() {
  local __root="" __d="" __arr="[" __first=1 __size=0 __vms=0 __mtime=""
  vm_backup_root __root
  if [ -d "$__root" ]; then
    while IFS= read -r __d || [ -n "$__d" ]; do
      [ -n "$__d" ] || continue
      [ -d "$__d" ] || continue
      __size=$(vm_dir_size_bytes "$__d")
      __vms=$(ls -1 "$__d/vms" 2>/dev/null | vm_count_lines)
      __mtime=$(stat -c '%Y' "$__d" 2>/dev/null || stat -f '%m' "$__d" 2>/dev/null || echo 0)
      if [ "$__first" -eq 1 ]; then
        __first=0
      else
        __arr="$__arr,"
      fi
      __arr="$__arr$(printf '{"name":"%s","size":%s,"vms":%s,"mtime":%s}' \
        "$(vm_json_escape "$(basename "$__d")")" "$__size" "$__vms" "$__mtime")"
    done <<EOF
$(ls -1d "$__root"/* 2>/dev/null)
EOF
  fi
  __arr="$__arr]"
  printf '%s\n' "$__arr"
  return 0
}

# cmd_backup_info [SRC] —— 备份内容一览（重部署前先看清里面有什么）
# SRC 支持备份目录或 .tar.gz；缺省取最新备份。
cmd_backup_info() {
  local __dir=${1:-} __root="" __latest="" __c="" __staged="" __n=""
  local __xml="" __mem="" __unit="" __vcpu="" __sz=0 __dcnt=0 __dsz=0 __d="" __x=0
  if [ -z "$__dir" ]; then
    vm_backup_root __root
    if [ -d "$__root" ]; then
      while IFS= read -r __c || [ -n "$__c" ]; do
        [ -n "$__c" ] || continue
        [ -d "$__root/$__c" ] || continue
        __latest=$__c
      done <<EOF
$(ls -1t "$__root" 2>/dev/null)
EOF
    fi
    if [ -z "$__latest" ]; then
      log_error "没有可用备份（先跑 backup all）"
      return "$SK_PRECOND"
    fi
    __dir="$__root/$__latest"
    log_info "默认查看最新备份: $__dir"
  fi
  if [ -f "$__dir" ]; then
    vm_stage_backup "$__dir" __staged || return $?
    __dir="$__staged"
  fi
  if [ ! -d "$__dir" ]; then
    log_error "目录不存在: $__dir"
    return "$SK_PRECOND"
  fi

  __sz=$(vm_dir_size_bytes "$__dir")
  printf '=== 备份: %s ===\n' "$(basename "$__dir")"
  printf '  %-10s %s\n' "路径" "$__dir"
  printf '  %-10s %s\n' "大小" "$(vm_human_size "$__sz")"
  if [ -f "$__dir/MANIFEST.txt" ]; then
    while IFS= read -r __c || [ -n "$__c" ]; do
      [ -n "$__c" ] || continue
      printf '  %-10s %s\n' "${__c%%=*}" "${__c#*=}"
    done <"$__dir/MANIFEST.txt"
  fi

  printf '\n虚拟机:\n'
  if ! vm_backup_list_vms "$__dir" 2>/dev/null | grep -q .; then
    printf '  (无)\n'
    return 0
  fi
  while IFS= read -r __n || [ -n "$__n" ]; do
    [ -n "$__n" ] || continue
    __xml="$__dir/vms/$__n/domain.xml"
    __mem="?" ; __unit="" ; __vcpu="?"
    if [ -f "$__xml" ]; then
      __mem=$(sed -n "s/.*<memory unit='\([^']*\)'>\([0-9]*\)<.*/\2/p" "$__xml" | head -1)
      __unit=$(sed -n "s/.*<memory unit='\([^']*\)'>\([0-9]*\)<.*/\1/p" "$__xml" | head -1)
      __vcpu=$(sed -n "s/.*<vcpu[^>]*>\([0-9]*\)<.*/\1/p" "$__xml" | head -1)
    fi
    __dcnt=0 ; __dsz=0
    for __d in "$__dir/vms/$__n"/*; do
      [ -f "$__d" ] || continue
      case "$__d" in
        *.xml) continue ;;
      esac
      __dcnt=$((__dcnt + 1))
      __dsz=$((__dsz + $(vm_file_size __x "$__d"; printf '%s' "$__x")))
    done
    printf '  %s\n' "$__n"
    printf '    %-8s %s %s · %s vCPU · %s 块磁盘（%s）\n' \
      "规格" "${__mem:-?}" "${__unit:-}" "${__vcpu:-?}" "$__dcnt" "$(vm_human_size "$__dsz")"
  done <<EOF
$(vm_backup_list_vms "$__dir")
EOF
  printf '\n完整校验: vmtoolbox backup verify %s\n' "$__dir"
  printf '重新部署: vmtoolbox deploy from-backup -b %s --name <新名>\n' "$__dir"
  return 0
}

# cmd_backup_verify [DIR] —— 校验备份完整性（没给目录就取最新的）
cmd_backup_verify() {
  local __dir=${1:-} __root="" __latest="" __c=""
  if [ -z "$__dir" ]; then
    vm_backup_root __root
    if [ -e "$__root" ] && [ ! -d "$__root" ]; then
      log_error "备份根目录不是目录: $__root"
      return "$SK_PRECOND"
    fi
  # 只认目录：根下可能有散文件（ls -1t 混排文件与目录，挑中文件就会报「目录不存在」）
    while IFS= read -r __c || [ -n "$__c" ]; do
      [ -n "$__c" ] || continue
      [ -d "$__root/$__c" ] || continue
      __latest=$__c
      break
    done <<EOF
$(ls -1t "$__root" 2>/dev/null)
EOF
    if [ -z "$__latest" ]; then
      log_error "没有可用备份（先跑 backup all）"
      return "$SK_PRECOND"
    fi
    __dir="$__root/$__latest"
    log_info "默认校验最新备份: $__dir"
  fi
  # .tar.gz / .tgz 备份包：先摆渡成目录（跨机搬运的就是这种）
  if [ -f "$__dir" ]; then
    vm_stage_backup "$__dir" __c || return $?
    __dir="$__c"
    __c=""
  fi
  if [ ! -d "$__dir" ]; then
    log_error "目录不存在: $__dir"
    return "$SK_PRECOND"
  fi
  vm_backup_verify "$__dir"
}

# cmd_backup_prune APPLY —— 清理过期备份（默认演练，--apply 真删）
cmd_backup_prune() {
  local __apply=${1:-} __root="" __days="" __d="" __age_h="" __mtime="" __rc=0
  vm_backup_root __root
  if [ ! -d "$__root" ]; then
    if [ -e "$__root" ]; then
      log_error "备份根目录不是目录: $__root"
      return "$SK_PRECOND"
    fi
    log_info "备份根目录不存在: $__root"
    printf 'deleted=0\n'
    return 0
  fi
  __days=$(vm_conf BACKUP_KEEP_DAYS 14)

  log_info "保留最近 $__days 天的备份（${__root}）"

  # 第一趟：只列清单（真删前必须让用户看到删什么）
  local __cand="" __cnt=0
  while IFS= read -r __d || [ -n "$__d" ]; do
    [ -n "$__d" ] || continue
    [ -d "$__d" ] || continue
    __mtime=$(stat -c '%Y' "$__d" 2>/dev/null || stat -f '%m' "$__d" 2>/dev/null)
    if [ -z "$__mtime" ]; then
      continue
    fi
    __age_h=$((($(date +%s) - __mtime) / 3600))
    if [ "$__age_h" -gt $((__days * 24)) ]; then
      printf '过期: %s（%sh 前）\n' "$(basename "$__d")" "$__age_h"
      __cand="$__cand $__d"
      __cnt=$((__cnt + 1))
    fi
  done <<EOF
$(ls -1d "$__root"/* 2>/dev/null)
EOF

  if [ -z "$__apply" ]; then
    log_warn "演练模式（未删除）；加 --apply 才真删"
    return 0
  fi
  if [ "$__cnt" -eq 0 ]; then
    log_info "没有过期备份，无需清理"
    return 0
  fi
  vm_confirm_dangerous "将永久删除以上过期备份（共 $__cnt 个）" || return 0

  # 第二趟：真删
  for __d in $__cand; do
    rm -rf "$__d" || __rc=$SK_ERR
  done
  log_ok "过期备份已清理"
  return "$__rc"
}

cli_cmd backup "离线备份虚拟机（定义+磁盘+宿主配置）" "backup [all|vm|config|list|verify|prune|info] [-n NAME] [-o DIR] [--json] [--apply]"
