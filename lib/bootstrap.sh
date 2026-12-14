#!/usr/bin/env bash
#
# bootstrap.sh —— vmToolbox 基础层入口（**给别人引用的唯一入口**）
#
# 只装配「能力」，不装配「界面」：source 它拿到 API，不会注册子命令、
# 不会进交互菜单、不会跑 cli_run。想做自己的虚拟机运维脚本，从这里起步：
#
#     . /path/to/vmtoolbox/lib/bootstrap.sh
#     vm_need_backend libvirt || exit $?
#     vm_list
#
# 分层（由下往上）：
#   shellkit          通用 Bash 能力（日志/配置/原子写/重试/锁/CLI 框架）
#                     落点由 lib/find_shellkit.sh 查找：自带 vendor / 组装根
#                     共享副本 / 同级检出 / 用户·系统安装，任选其一
#   lib/vm.sh         虚拟机领域 API（后端探测、生命周期、快照、备份、记账）
#   ---- 以上是基础层，被引用时就是这些 ----
#   lib/app.sh        应用装配：配置 + 内置命令 + 插件发现
#   lib/menu.sh       交互菜单
#   bin/vmtoolbox     入口：直接执行 / 交互
#
# 稳定性：vm_* 公开名视为稳定接口，改动走版本号升版。

# ---- 定位自身 ----
# 被 source 时 BASH_SOURCE 是本文件；被软链进来时要先解软链。
__vm_self=${BASH_SOURCE[0]}
while [ -L "$__vm_self" ]; do
  __vm_linkdir=$(cd -P "$(dirname "$__vm_self")" &>/dev/null && pwd)
  __vm_self=$(readlink "$__vm_self")
  case "$__vm_self" in
    /*) ;;
    *) __vm_self="$__vm_linkdir/$__vm_self" ;;
  esac
done
APP_ROOT="$(cd -P "$(dirname "$__vm_self")/.." &>/dev/null && pwd)"
export APP_ROOT
unset __vm_self __vm_linkdir

# ---- 依赖：shellkit（查找链 + 进程内只载一次，见 lib/find_shellkit.sh）----
# shellcheck disable=SC1091
. "$APP_ROOT/lib/find_shellkit.sh"
# shellcheck disable=SC1091
if ! load_shellkit "$APP_ROOT"; then
  return 3 2>/dev/null || exit 3
fi

# ---- 领域层 ----
# shellcheck disable=SC1091
. "$APP_ROOT/lib/vm.sh"

# _t 的可用性：shellkit 自带 i18n；这里给个兜底，让基础层不依赖 i18n 也能跑
if ! declare -F _t >/dev/null 2>&1; then
  _t() { printf '%s' "${1:-}"; }
fi
