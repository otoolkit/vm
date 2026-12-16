#!/usr/bin/env bash
#
# 应用装配层：定配置路径、加载共享库、注册菜单、加载全部命令与插件。
# 命令文件自己在末尾调用 cli_cmd 注册，因此这里不需要任何命令清单。
#
# 扩展点（让别人引用 vmToolbox 时不用改这里的代码）：
#   1. commands/*.sh      —— 新子命令：复制任一命令文件改名字即可
#   2. plugins/*.sh       —— 不改工程源码的扩展：菜单项、额外动作都写在这里
#   3. lib/vm.sh 的 vm_*  —— 当基础库被外部 source 复用

# 显式指定 VTB_HOME 但不可读时要告警：否则静默回落到内置默认值（读不到配置），
# 用户会误以为读的是自己的配置（比如备份写到默认的 /var/backups）。
if [ -n "${VTB_HOME:-}" ] && { [ ! -f "$VTB_HOME" ] || [ ! -r "$VTB_HOME" ]; }; then
  log_warn "VTB_HOME 指向的配置文件不可读: ${VTB_HOME}（使用内置默认值）"
fi

VTB_HOME="${VTB_HOME:-$VTB_ROOT/config}"
export VTB_HOME

# app_conf_load —— 让后续 conf_get / conf_set 都落到 VTB_HOME
app_conf_load() {
  conf_init "$VTB_HOME" || return $?
}

# app_help_cmd NAME —— 子命令级帮助：描述 + 用法 + 退出码约定
# AI/脚本最常要的就是「这条命令怎么用」，总帮助里只有一行描述不够。
app_help_cmd() {
  local _vmx_name=${1:-} _vmx_i=0 _vmx_found=0 _vmx_prog="${SK_PROG:-vmtoolbox}"
  while [ "$_vmx_i" -lt "${#SK_CLI_NAMES[@]}" ]; do
    if [ "${SK_CLI_NAMES[$_vmx_i]}" = "$_vmx_name" ]; then
      printf 'Usage: %s %s\n\n' "$_vmx_prog" \
        "${SK_CLI_USAGES[$_vmx_i]:-$_vmx_name}"
      printf '%s\n' "${SK_CLI_DESCS[$_vmx_i]:-}"
      _vmx_found=1
      break
    fi
    _vmx_i=$((_vmx_i + 1))
  done
  if [ "$_vmx_found" -eq 0 ]; then
    log_error "no such command: $_vmx_name"
    return "$SK_USAGE"
  fi
  printf '\n%s\n' \
    "Exit codes: 0=ok 1=fail 2=usage 3=precondition 4=network 5=verify"
  printf '%s\n' \
    "Notes: stdout=data / logs=stderr; dangerous ops are dry-run (--apply to execute)" \
    "      -y/--yes skips the second confirm (any position before --)"
  printf '%s\n' \
    "More: $_vmx_prog llms (AI reference) · $_vmx_prog --help (all commands)"
  return 0
}

# 共享业务函数（后端、生命周期、快照、备份原语、菜单引擎）
. "$VTB_ROOT/lib/vm.sh"
. "$VTB_ROOT/lib/menu.sh"

for __app_cmd_file in "$VTB_ROOT"/commands/*.sh; do
  if [ -r "$__app_cmd_file" ]; then
    . "$__app_cmd_file"
  fi
done

# 插件：目录不存在时静默跳过（工程可选能力，不是必装件）
if [ -d "$VTB_ROOT/plugins" ]; then
  for __app_cmd_file in "$VTB_ROOT"/plugins/*.sh; do
    if [ -r "$__app_cmd_file" ]; then
      . "$__app_cmd_file"
    fi
  done
fi

if [ -n "${__app_cmd_file:-}" ]; then
  unset __app_cmd_file
fi
