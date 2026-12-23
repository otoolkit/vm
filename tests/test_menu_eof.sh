#!/usr/bin/env bash
# 回归 issue#2：交互菜单在提示符处收到 EOF(Ctrl-D) 必须退出，不许挂死。
set -u
. "$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/test_helper.sh"

ENTRY="$TEST_ROOT/bin/vmtoolbox"

# pty 驱动：起 menu，等到第一个提示符就发一个键（Ctrl-D 或 q），
# 然后**只靠 waitpid 判定退出**——子进程退出后 master 读会抛 EIO，
# 那不是「挂死」，先 break 再报 HANG 会把正常退出误判成挂死（踩过）。
# 输出一行结果：EXIT=<code>（正常退出）或 HANG=<秒>（超时未退）。
if ! command -v python3 >/dev/null 2>&1; then
  echo "SKIP: python3 not available for pty test"
  exit 0
fi

_drive_menu() {
  # $1 = 发送的按键（\x04 = Ctrl-D, q\n = 退出）
  python3 - "$ENTRY" "$1" <<'PY'
import os, pty, select, sys, time, signal

entry, key = sys.argv[1], sys.argv[2].encode().decode('unicode_escape').encode('latin1')
PROMPT = '选择'.encode()

pid, fd = pty.fork()
if pid == 0:
    os.execv('/bin/bash', ['/bin/bash', '-c', entry + ' menu'])

out = b''
sent = False
start = time.time()

def reap(grace):
    """在 grace 秒内靠 waitpid 收割子进程；返回退出码或 None。"""
    deadline = time.time() + grace
    while time.time() < deadline:
        wp, status = os.waitpid(pid, os.WNOHANG)
        if wp != 0:
            if hasattr(os, 'waitstatus_to_exitcode'):
                return os.waitstatus_to_exitcode(status)
            if os.WIFEXITED(status):
                return os.WEXITSTATUS(status)
            if os.WIFSIGNALED(status):
                return -os.WTERMSIG(status)
            return 1
        select.select([fd], [], [], 0.3)
    return None

# 阶段1：等提示符（最多 10s），到了就发按键
while time.time() - start < 10:
    r, _, _ = select.select([fd], [], [], 0.3)
    if r:
        try:
            data = os.read(fd, 4096)
        except OSError:
            data = b''
        if data:
            out += data
    if PROMPT in out and not sent:
        time.sleep(0.3)
        try:
            os.write(fd, key)
            sent = True
        except OSError:
            break

rc = None
if sent:
    rc = reap(8)

if rc is not None:
    try:
        os.close(fd)
    except OSError:
        pass
    print('EXIT=%d' % rc)
    sys.exit(0)

# 没等到提示符、没发出去、或超时未退 —— 统一按失败处理
try:
    os.kill(pid, signal.SIGKILL)
    os.waitpid(pid, 0)
except (ProcessLookupError, ChildProcessError):
    pass
try:
    os.close(fd)
except OSError:
    pass
if sent:
    print('HANG=%d' % int(time.time() - start))
else:
    print('NOPROMPT')
sys.exit(0)
PY
}

# CASE: 菜单收到 EOF 后必须退出（而不是挂死）
result=$(_drive_menu '\x04')
case "$result" in
  EXIT=*) ;;
  *) _fail "menu must exit on EOF, got: $result" ;;
esac

# CASE: 退出码是 1（SK_ERR：输入流关闭是错误，由 _menu_pick/menu_run 逐层透传）
assert_eq "EXIT=1" "$result" "EOF must propagate SK_ERR (1)"

# CASE: 顺带确认 q 退出路径仍然正常（回归保护）
result2=$(_drive_menu 'q\n')
assert_eq "EXIT=0" "$result2" "q must still exit 0"
