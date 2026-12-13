#!/usr/bin/env bash
# 冒烟：CLI 基本面。离线可跑，不连虚拟化后端。
set -u
. "$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/test_helper.sh"

ENTRY="$TEST_ROOT/bin/vmtoolbox"

# CASE: --version 打印工程版本（来自 VERSION 文件，不是库版本）
want=$(tr -d '[:space:]' <"$TEST_ROOT/VERSION")
out=$("$ENTRY" --version 2>/dev/null)
assert_eq "$want" "$out" "--version prints the project version"

# CASE: --help 退出码 0 且列出全部子命令
assert_exit_code 0 "$ENTRY" --help
out=$("$ENTRY" --help 2>/dev/null)
for c in menu vm snapshot backup restore deploy upgrade health diag logs clean space collect exec cheat doctor version api embed llms history network; do
  assert_contains "$out" "$c" "help lists command $c"
done

# CASE: 未知命令返回 SK_USAGE(2)
assert_exit_code 2 "$ENTRY" definitely-not-a-command

# CASE: 日志不能污染 stdout
out=$("$ENTRY" cheat deploy 2>/dev/null)
assert_not_contains "$out" "[INFO]" "logs must not pollute stdout"
assert_not_contains "$out" "[WARN]" "logs must not pollute stdout"
assert_not_contains "$out" "[ERROR]" "logs must not pollute stdout"

# CASE: 无参数/菜单在非 TTY 下返回 SK_PRECOND(3)，不挂死
assert_exit_code 3 "$ENTRY" menu

# CASE: version 子命令带 backend 字段
out=$("$ENTRY" version 2>/dev/null)
assert_contains "$out" "vmtoolbox" "version prints tool name"
assert_contains "$out" "shellkit" "version prints library name"
assert_contains "$out" "backend" "version prints backend"

# CASE: 未知子命令给出的错误不带栈
out=$("$ENTRY" bogus 2>&1)
assert_contains "$out" "no such command" "unknown command message is clear"

# CASE: 子命令级帮助（AI 最常用入口）
assert_exit_code 0 "$ENTRY" backup -h
out=$("$ENTRY" backup -h 2>/dev/null)
assert_contains "$out" "Usage: vmtoolbox backup" "cmd help prints usage line"
assert_contains "$out" "Exit codes:" "cmd help prints exit code contract"

assert_exit_code 0 "$ENTRY" help health
out=$("$ENTRY" help health 2>/dev/null)
assert_contains "$out" "健康巡检" "help <cmd> prints description"

# CASE: 未知子命令帮助返回 SK_USAGE(2)
assert_exit_code 2 "$ENTRY" help definitely-not-a-command

# CASE: llms 打印 AI 参考
assert_exit_code 0 "$ENTRY" llms
out=$("$ENTRY" llms 2>/dev/null)
assert_contains "$out" "vmToolbox llms.txt" "llms prints document title"
assert_contains "$out" "退出码即接口" "llms contains AI conventions"
assert_contains "$out" "常见任务" "llms contains task map"
