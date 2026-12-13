#!/usr/bin/env bash
#
# collect 子命令：打包运维现场（tar.gz，可直接拷走）。
# 动作：bundle | list

cmd_collect() {
  local __outdir="" __keep="" __action=""

  cli_opt_init
  cli_opt __outdir --output-dir -o 1
  cli_opt __keep --keep "" 1
  cli_opts "$@" || return $?

  app_conf_load || return $?

  __action=${SK_OPTS_LEFT[0]:-bundle}
  case "$__action" in
    bundle | list) ;;
    *)
      vm_suggest_action "$__action" bundle list
      return "$SK_USAGE"
      ;;
  esac

  case "$__action" in
    bundle)
      cmd_collect_bundle "$__outdir" "$__keep"
      ;;
    list)
      cmd_collect_list
      ;;
  esac
}

# cmd_collect_bundle OUTDIR KEEP —— 打包现场
cmd_collect_bundle() {
  local __outdir=${1:-} __keep=${2:-} __dir="" __croot="" __tar="" __rc=0

  if [ -n "$__outdir" ]; then
    vm_req_out_dir "--output-dir" "$__outdir" || return $?
    __dir="$__outdir"
  else
    vm_collect_root __croot
    __dir="$__croot"
  fi
  fs_ensure_dir "$__dir" 700 || return "$SK_ERR"
  __keep=${__keep:-$(vm_conf COLLECT_KEEP 7)}

  local __ts=""
  __ts=$(vm_ts)
  local __work="$__dir/incident-$__ts"
  __tar="$__dir/incident-$__ts.tar.gz"
  fs_ensure_dir "$__work" 700 || return "$SK_ERR"
  log_info "收集目录: $__work"

  # 1. 版本
  printf '%s\n' "vmtoolbox $SK_VERSION" >"$__work/version.txt" 2>/dev/null || true

  # 2. 健康巡检（有 virsh 就 health，没有就 doctor）
  if os_has_cmd virsh; then
    "$APP_ROOT/bin/vmtoolbox" health all >"$__work/health.txt" 2>&1 || true
  else
    "$APP_ROOT/bin/vmtoolbox" doctor >"$__work/health.txt" 2>&1 || true
  fi

  # 3. 虚拟机清单
  vm_list >"$__work/vm-list.txt" 2>/dev/null || true

  # 4. 空间报告
  "$APP_ROOT/bin/vmtoolbox" space report >"$__work/space.txt" 2>&1 || true

  # 5. 备份清单
  vm_backup_list >"$__work/backup-list.txt" 2>&1 || true

  # 6. 配置（敏感行打码）
  if [ -f "$APP_CONF" ]; then
    sed 's/\(PASSWORD\|SECRET\|KEY\|TOKEN\)=.*/\1=***/I' "$APP_CONF" >"$__work/config.txt" 2>/dev/null || true
  fi

  # 7. 环境
  {
    printf 'date=%s\n' "$(date '+%F %T')"
    printf 'host=%s\n' "$(hostname 2>/dev/null || echo unknown)"
    printf 'uname=%s\n' "$(uname -a 2>/dev/null)"
    printf '\n# df\n'
    df -h 2>/dev/null
    printf '\n# tool versions\n'
    vm_tool_version virsh 2>/dev/null
    vm_tool_version qemu-img 2>/dev/null
  } >"$__work/env.txt" 2>/dev/null || true

  # 打包
  if ! run --no-die tar -czf "$__tar" -C "$__dir" "incident-$__ts"; then
    rm -rf "$__work"
    log_error "打包失败"
    return "$SK_ERR"
  fi
  rm -rf "$__work"

  # 清理旧包（只删自己的 incident-*.tar.gz）
  local __n=0 __f=""
  __n=$(ls -1t "$__dir"/incident-*.tar.gz 2>/dev/null | vm_count_lines)
  while IFS= read -r __f || [ -n "$__f" ]; do
    [ -n "$__f" ] || continue
    __n=$((__n - 1))
    if [ "$__n" -ge "$__keep" ]; then
      rm -f "$__f" 2>/dev/null || true
    fi
  done <<EOF
$(ls -1t "$__dir"/incident-*.tar.gz 2>/dev/null)
EOF

  log_ok "现场包已生成: $__tar"
  printf '%s\n' "$__tar"
  return "$__rc"
}

# cmd_collect_list —— 列出现场包
cmd_collect_list() {
  local __croot="" __f="" __sz=0
  vm_collect_root __croot
  if [ ! -d "$__croot" ]; then
    log_info "收集目录不存在: $__croot"
    printf 'total=0\n'
    return 0
  fi
  printf '%-40s %10s %s\n' "NAME" "SIZE" "CREATED"
  local __n=0
  while IFS= read -r __f || [ -n "$__f" ]; do
    [ -n "$__f" ] || continue
    [ -f "$__f" ] || continue
    vm_file_size __sz "$__f"
    printf '%-40s %10s %s\n' \
      "$(basename "$__f")" "$(vm_human_size "$__sz")" \
      "$(stat -c '%y' "$__f" 2>/dev/null | cut -d. -f1 || stat -f '%Sm' "$__f" 2>/dev/null)"
    __n=$((__n + 1))
  done <<EOF
$(ls -1t "$__croot"/incident-*.tar.gz 2>/dev/null)
EOF
  printf 'total=%s\n' "$__n"
  return 0
}

cli_cmd collect "打包运维现场 / 列出现场包" "collect [bundle|list] [-o DIR] [--keep N]"
