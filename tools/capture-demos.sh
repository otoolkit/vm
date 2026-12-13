#!/usr/bin/env bash
# 捕获演示场景输出（带 ANSI 彩色）→ tools/demo-out/*.txt
# 用法： bash tools/capture-demos.sh
# 依赖：tools/demo-env.sh 提供的假后端；不碰真实虚拟化环境。
set -euo pipefail

ROOT=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)
OUT="$ROOT/tools/demo-out"
rm -rf "$OUT"
mkdir -p "$OUT"

# shellcheck source=tools/demo-env.sh
. "$ROOT/tools/demo-env.sh"

# 强制彩色（日志层）；vm_check 的 [ OK ] 等是明文，由渲染器按标记上色
export SHELLKIT_COLOR=always

# run NAME ARGS... —— 捕获一条命令（stdout+stderr 合并，保留交错顺序）
run() {
  local __name=$1
  shift
  {
    printf '\033[1;32m$ vmtoolbox %s\033[0m\n' "$*"
    "$ROOT/bin/vmtoolbox" "$@" 2>&1 || true
  } >"$OUT/$__name.txt"
  echo "  captured: $__name"
}

run doctor        doctor
run vm-list       vm list
run vm-info       vm info -n web-01
run health        health all
run health-json   health all --json
run backup        backup vm -n web-01
run history       history
run network       network all
run delete        vm delete -n db-01
run diag          diag vm -n web-01
run logs          logs vm -n web-01 -t 8
run clean         clean backups --older-than 30
run space         space report
run cheat         cheat troubleshoot

# 交互菜单：伪终端捕获（选分组 → 返回 → 退出）
if command -v script >/dev/null 2>&1; then
  # 延时喂入：stdin 一 EOF，script 就挂断 pty，ask 会读到「Input closed」
  (
    printf '5\n'; sleep 0.4   # 进「升级」
    printf '3\n'; sleep 0.4   # 执行升级（离线包）
    printf '1\n'; sleep 0.4   # vm_ask_name 选第一台（web-01）
    printf 'n\n'; sleep 0.5   # 二次确认答否
    printf 'q\n'; sleep 0.6   # 退出
  ) | script -q /dev/null "$ROOT/bin/vmtoolbox" >"$OUT/menu.txt" 2>&1 || true
  # script 会写 \r，渲染器会剥
  echo "  captured: menu (pty)"
fi

echo "done -> $OUT"
