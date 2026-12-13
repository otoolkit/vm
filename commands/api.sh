#!/usr/bin/env bash
#
# api 子命令 —— 打印公开 API（给写扩展/嵌入的人）。
# 就是 embed api 的别名，好找。

cmd_api() {
  cli_opt_init
  cli_opts "$@" || return $?
  embed_api_doc
  return 0
}

cli_cmd api "打印公开 API 文档" "api"
