#!/usr/bin/env bash
#
# version 子命令：工程与依赖库版本。

cmd_version() {
  cli_opt_init
  cli_opts "$@" || return $?
  printf 'vmtoolbox %s\n' "${SK_VERSION:-dev}"
  if [ -r "$APP_ROOT/vendor/shellkit/VERSION" ]; then
    printf 'shellkit %s\n' "$(tr -d '[:space:]' <"$APP_ROOT/vendor/shellkit/VERSION")"
  fi
  local __be=""
  vm_backend __be 2>/dev/null || __be=unknown
  printf 'backend %s\n' "$__be"
  return 0
}

cli_cmd version "版本信息" "version"
