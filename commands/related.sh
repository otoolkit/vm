#!/usr/bin/env bash
#
# related 子命令：OToolkit 生态联动提示（只读）。

_rel_escape() {
  local __s=${1:-}
  __s=$(printf '%s' "$__s" | sed -e 's/\\/\\\\/g' -e 's/"/\\"/g' | tr '\n\t' '  ')
  printf '%s' "$__s"
}

cmd_related() {
  local __json=0 __first=1
  cli_opt_init
  cli_opt __json --json
  cli_opts "$@" || return $?
  if [ "$__json" = "1" ]; then
    printf '{"toolbox":"vmtoolbox","related":['
  else
    printf '相关工具箱（OToolkit 生态）：\n'
  fi
  _rel_item() {
    local __name=${1:-} __cli=${2:-} __desc=${3:-} __url=${4:-} __installed=false
    if [ -n "$__cli" ]; then
      if command -v "$__cli" >/dev/null 2>&1; then __installed=true; fi
    else
      if [ -n "${OTOOLKIT_DEPS_DIR:-}" ] && [ -d "${OTOOLKIT_DEPS_DIR}/bin" ]; then __installed=true
      elif [ -d "${HOME}/.local/share/otoolkit-deps" ]; then __installed=true
      fi
    fi
    if [ "$__json" = "1" ]; then
      if [ "$__first" = "1" ]; then __first=0; else printf ','; fi
      printf '{"name":"%s","cli":"%s","installed":%s,"description":"%s","url":"%s"}' \
        "$(_rel_escape "$__name")" "$(_rel_escape "$__cli")" "$__installed" "$(_rel_escape "$__desc")" "$(_rel_escape "$__url")"
    else
      if [ "$__installed" = "true" ]; then
        printf '  [已安装] %s (%s) — %s\n' "$__name" "${__cli:-deps}" "$__desc"
      else
        printf '  [未安装] %s (%s) — %s\n' "$__name" "${__cli:-deps}" "$__desc"
      fi
      printf '            %s\n' "$__url"
    fi
  }
  _rel_item "linux" "linuxtoolbox" "宿主机系统/磁盘/网络巡检" "https://github.com/otoolkit/linux"
  _rel_item "deps" "" "离线依赖包（jq/curl 等）" "https://github.com/otoolkit/deps/releases/tag/v0.1.0"
  _rel_item "k8s" "k8stoolbox" "Kubernetes 集群与节点运维" "https://github.com/otoolkit/k8s"
  _rel_item "img" "imgtoolbox" "容器镜像管理" "https://github.com/otoolkit/img"
  if [ "$__json" = "1" ]; then printf ']}\n'; fi
  return 0
}

cli_cmd related "OToolkit 生态相关工具箱与联动提示" "related [--json]"
