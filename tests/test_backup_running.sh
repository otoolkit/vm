#!/usr/bin/env bash
# 回归 issue#7：运行中 VM 的磁盘被 qemu 持共享写锁，backup vm 调
# qemu-img convert 必须带 --force-share（181 真机实测裸跑报
# "Failed to get shared write lock"，带 flag 成功产 3.9G 备份）。
# 同时守住回退：qemu < 4.0 不认识 --force-share 时要能退回普通 convert。
set -u
. "$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/test_helper.sh"

ENTRY="$TEST_ROOT/bin/vmtoolbox"
STUB="$TEST_TMP_ROOT/stubbin"
mkdir -p "$STUB"

DISK="$TEST_TMP_ROOT/vm-run.qcow2"
printf 'qcow2-fake-content\n' >"$DISK"
LOCKED="$TEST_TMP_ROOT/locked.list"
printf '%s\n' "$DISK" >"$LOCKED"
CALLS="$TEST_TMP_ROOT/qemu.calls"

# ---- 假 virsh：VM 处于运行态，一块盘指向 DISK ----
cat >"$STUB/virsh" <<'EOF'
#!/usr/bin/env bash
case "${1:-}" in
  domstate) printf '%s\n' "${VMSTATE:-running}" ;;
  domblklist)
    printf ' Target   Source\n--------------------------------\n vda      %s\n' "${FAKE_DISK:?}"
    ;;
  dumpxml) printf '<domain><name>vm-run</name></domain>\n' ;;
  list)
    if [ "${2:-}" = "--all" ] && [ "${3:-}" = "--name" ]; then
      printf 'vm-run\n'
    fi
    ;;
  *) : ;;
esac
exit 0
EOF
chmod +x "$STUB/virsh"

# ---- 假 qemu-img：复刻真实锁语义 ----
#   * 源盘在 LOCKED 清单里（= 被 qemu 持共享写锁）且没带 --force-share
#     → stderr "Failed to get shared write lock" + rc=1；
#   * QEMU_OLD=1 时带 --force-share 报 unrecognized option（qemu < 4.0）。
cat >"$STUB/qemu-img" <<'EOF'
#!/usr/bin/env bash
printf '%s\n' "$*" >>"${QEMU_CALLS:?}"
sub=${1:-}
case "$sub" in
  info)
    printf 'image: %s\nfile format: qcow2\nvirtual size: 1 GiB (1073741824 bytes)\n' "${2:-}"
    ;;
  convert)
    shift
    has_fs=0 keep=0
    positionals=()
    for a in "$@"; do
      if [ "$keep" = 1 ]; then keep=0; continue; fi
      case "$a" in
        --force-share) has_fs=1 ;;
        -O | -o | -f | -l | -S | -T | -U) keep=1 ;;
        -*) ;;
        *) positionals=("${positionals[@]}" "$a") ;;
      esac
    done
    src=${positionals[0]:-}
    dst=${positionals[1]:-}
    if [ "$has_fs" = 1 ] && [ "${QEMU_OLD:-0}" = 1 ]; then
      printf "qemu-img: unrecognized option '--force-share'\n" >&2
      exit 1
    fi
    if [ "$has_fs" != 1 ] && grep -qxF "$src" "$LOCKED" 2>/dev/null; then
      printf 'qemu-img: Failed to get shared write lock: %s\n' "$src" >&2
      exit 1
    fi
    cp "$src" "$dst" || exit 1
    ;;
  *) : ;;
esac
exit 0
EOF
chmod +x "$STUB/qemu-img"

export PATH="$STUB:$PATH"
export FAKE_DISK="$DISK" LOCKED QEMU_CALLS="$CALLS"
export BACKUP_DIR="$TEST_TMP_ROOT/backups"
export VM_STATE_DIR="$TEST_TMP_ROOT/state"

# CASE: 运行中 VM 的备份必须成功，且 convert 真的带上了 --force-share
OUT="$TEST_TMP_ROOT/out-running"
rc=0
"$ENTRY" backup vm --name vm-run --output-dir "$OUT" \
  >/dev/null 2>"$TEST_TMP_ROOT/err-running.log" || rc=$?
if [ "$rc" != 0 ]; then
  _fail "backup of running VM must succeed, got rc=$rc: $(tail -2 "$TEST_TMP_ROOT/err-running.log" | tr '\n' ' ')"
fi
assert_true test -f "$OUT/vms/vm-run/domain.xml"
assert_true test -f "$OUT/vms/vm-run/$(basename "$DISK")"
if ! grep -q -- "convert .*--force-share" "$CALLS"; then
  _fail "qemu-img convert must use --force-share for running VM, calls: $(tr '\n' ';' <"$CALLS")"
fi

# CASE: 旧 qemu-img（不认识 --force-share）退回普通 convert，备份仍然成功
cat >"$TEST_TMP_ROOT/unlocked.qcow2" <<'XEOF'
unlocked-content
XEOF
: >"$LOCKED"
CALLS="$TEST_TMP_ROOT/qemu.calls.old"
export QEMU_CALLS="$CALLS" QEMU_OLD=1
OUT2="$TEST_TMP_ROOT/out-old-qemu"
rc=0
"$ENTRY" backup vm --name vm-run --output-dir "$OUT2" \
  >/dev/null 2>"$TEST_TMP_ROOT/err-old.log" || rc=$?
if [ "$rc" != 0 ]; then
  _fail "backup must fall back for old qemu-img, got rc=$rc: $(tail -2 "$TEST_TMP_ROOT/err-old.log" | tr '\n' ' ')"
fi
if ! grep -q -- "convert .*--force-share" "$CALLS"; then
  _fail "first attempt should try --force-share, calls: $(tr '\n' ';' <"$CALLS")"
fi
if ! grep -q -- "convert -O qcow2" "$CALLS"; then
  _fail "old qemu-img should fall back to plain convert, calls: $(tr '\n' ';' <"$CALLS")"
fi
assert_true test -f "$OUT2/vms/vm-run/$(basename "$DISK")"
