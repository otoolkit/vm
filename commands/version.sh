#!/usr/bin/env bash
#
# version 子命令：工程与依赖库版本。

cmd_version() {
  cli_opt_init
  cli_opts "$@" || return $?
  printf 'vmtoolbox %s\n' "${SK_VERSION:-dev}"
  local __lib=""
  __lib=$(tr -d '[:space:]' <"${SHELLKIT_ROOT:-$VTB_ROOT/vendor/shellkit}/VERSION" 2>/dev/null || true)
  if [ -n "$__lib" ]; then
    printf 'shellkit %s\n' "$__lib"
  fi
  local __be=""
  vm_backend __be 2>/dev/null || __be=unknown
  printf 'backend %s\n' "$__be"
  return 0
}

cli_cmd version "版本信息" "version"
