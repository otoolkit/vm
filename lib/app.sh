#!/usr/bin/env bash
#
# 应用装配层：定配置路径、加载共享库、注册菜单、加载全部命令与插件。
# 命令文件自己在末尾调用 cli_cmd 注册，因此这里不需要任何命令清单。
#
# 扩展点（让别人引用 vmToolbox 时不用改这里的代码）：
#   1. commands/*.sh      —— 新子命令：复制任一命令文件改名字即可
#   2. plugins/*.sh       —— 不改工程源码的扩展：菜单项、额外动作都写在这里
#   3. lib/vm.sh 的 vm_*  —— 当基础库被外部 source 复用

APP_CONF="${APP_CONF:-$APP_ROOT/config}"
export APP_CONF

# app_conf_load —— 让后续 conf_get / conf_set 都落到 APP_CONF
app_conf_load() {
  conf_init "$APP_CONF" || return $?
}

# 共享业务函数（后端、生命周期、快照、备份原语、菜单引擎）
. "$APP_ROOT/lib/vm.sh"
. "$APP_ROOT/lib/menu.sh"

for __app_cmd_file in "$APP_ROOT"/commands/*.sh; do
  if [ -r "$__app_cmd_file" ]; then
    . "$__app_cmd_file"
  fi
done

# 插件：目录不存在时静默跳过（工程可选能力，不是必装件）
if [ -d "$APP_ROOT/plugins" ]; then
  for __app_cmd_file in "$APP_ROOT"/plugins/*.sh; do
    if [ -r "$__app_cmd_file" ]; then
      . "$__app_cmd_file"
    fi
  done
fi

if [ -n "${__app_cmd_file:-}" ]; then
  unset __app_cmd_file
fi
