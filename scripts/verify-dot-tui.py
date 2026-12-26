# /// script
# requires-python = ">=3.11"
# dependencies = ["pyte==0.8.2", "wcwidth==0.2.13"]
# ///
"""在 macOS 的后台伪终端验证内置 Codex /dot。运行前注意可能更新已读状态。

在已信任的项目根目录执行 uv run --script scripts/verify-dot-tui.py。
只使用已有登录，不发送聊天消息。脚本不保存终端原文，只输出统计结果。
"""

import errno
import fcntl
import json
import os
import pty
import re
import select
import signal
import struct
import termios
import time
from pathlib import Path

import pyte

CLI = Path("/Applications/ChatGPT.app/Contents/Resources/codex-cli/bin/codex")
ROWS = 192
WIDE, NARROW = 140, 92
# 大于 68 列时，当前版本在消息首行左侧显示时间、发言者与竖线。
# 第一屏开头可能处于长消息中间。忽略缺少首行的片段，不推测消息 ID。
HEADER = re.compile(r"^\s*(?:[01]\d|2[0-3]):[0-5]\d\s+([^│]{0,32})│")


def resize(fd, width):
    fcntl.ioctl(fd, termios.TIOCSWINSZ, struct.pack("HHHH", ROWS, width, 0, 0))


class Terminal(pyte.Screen):
    def __init__(self, fd):
        super().__init__(WIDE, ROWS)
        self.fd = fd
        self.stream = pyte.ByteStream(self)
        self.tail = b""
        self.blur_sent = False
        self.eof = False

    def write_process_input(self, data):
        # 只回应终端设备和光标查询，绝不把屏幕上的字符串作为输入回写。
        if re.fullmatch(r"\x1b\[(?:\d+;\d+R|\?6c|0n)", data):
            os.write(self.fd, data.encode())

    def drain(self, seconds):
        deadline = time.monotonic() + seconds
        while not self.eof and (remaining := deadline - time.monotonic()) > 0:
            if not select.select([self.fd], [], [], remaining)[0]:
                break
            try:
                data = os.read(self.fd, 65536)
            except OSError as exc:
                if exc.errno != errno.EIO:
                    raise
                data = b""
            if not data:
                self.eof = True
                return
            # 控制序列可能跨两次读取。请求失焦以减少已读副作用，不据此断言未读状态。
            joined = self.tail + data
            for query, reply in ((b"\x1b[?1004h", b"\x1b[O"),
                                 (b"\x1b]11;?", b"\x1b]11;rgb:0000/0000/0000\x1b\\")):
                if query in joined and query not in self.tail:
                    os.write(self.fd, reply)
                    if reply == b"\x1b[O":
                        self.blur_sent = True
            self.tail = joined[-16:]
            self.stream.feed(data)

    def wait_for(self, predicate, seconds, error):
        deadline = time.monotonic() + seconds
        while not self.eof and time.monotonic() < deadline:
            self.drain(0.2)
            if predicate():
                return
        raise ProbeError(error)

    def footer(self):
        return "\n".join(self.display[-6:]).lower()

    def ready(self):
        footer = self.footer()
        # 0.180 的 macOS 终端在首次重绘后也会切换为双尖括号，光标列号不变。
        return (self.cursor.x == 2 and self.cursor.y >= self.lines - 6
                and self.display[self.cursor.y].startswith(("› ", "» "))
                and "shortcuts" in footer and "gpt-" in footer and "/dot" not in footer)

    def dot_menu(self):
        # 只有斜杠菜单和输入行同时匹配才允许唯一一次回车。
        # 未登录、信任弹窗、改版或选项缺失时停止，避免将 /dot 送进普通对话。
        row = self.cursor.y
        lines = self.display
        if (self.cursor.x != 6 or row - 2 < len(lines) - 6 or row + 2 >= len(lines)
                or self.cursor.hidden or lines[row].rstrip(" ") not in ("› /dot", "» /dot")
                or lines[row - 1].strip() or lines[row + 1].strip()):
            return False
        # 新版高亮项在输入框上方，中间隔一个空行。旧版说明出现在下方。
        # 不在整屏搜索文案，避免将消息正文或相邻命令的描述误判成选中项。
        description = "open your Dot conversation"
        above = lines[row - 2].strip()
        below = [line.strip() for line in lines[row + 2:]]
        markers = ("›", "»", "/")
        if above:
            return (bool(re.fullmatch(r"› /dot +open your Dot conversation", above))
                    and not any(line.startswith(markers) for line in below))
        hints = [line for line in below if line.startswith(markers) or line == description]
        return len(hints) == 1 and bool(re.fullmatch(r"(?:/dot +)?open your Dot conversation", hints[0]))

    def in_room(self):
        footer = self.footer()
        return ("to switch" in footer and "to close" in footer
                and "dot" in footer and "/dot" not in footer)

    def snapshot(self, width):
        if width != self.columns:
            self.resize(ROWS, width)
            resize(self.fd, width)
        # 等待重排结束后再取样。只在内存中比较正文，既不输出文本也不输出其哈希。
        self.drain(1.6)
        if self.eof or not self.in_room():
            raise ProbeError("dot_view_not_confirmed")
        lines = self.display[:-6]
        starts = [i for i, line in enumerate(lines) if HEADER.match(line)]
        # 保留原始换行用于同宽对照。窄屏只能验证渲染，不能用行号对齐两次历史。
        return [tuple(line.rstrip() for line in lines[start:end])
                for start, end in zip(starts, starts[1:] + [len(lines)])]


class ProbeError(Exception):
    pass


def verify(tui, result):
    tui.wait_for(tui.ready, 25, "composer_not_ready")
    for key in b"/dot":
        os.write(tui.fd, bytes([key]))
        tui.drain(0.13)
    tui.wait_for(tui.dot_menu, 5, "dot_menu_not_confirmed")
    if not tui.blur_sent:
        raise ProbeError("focus_reporting_unavailable")
    os.write(tui.fd, b"\x1b[O")
    tui.drain(0.2)
    if tui.eof or not tui.dot_menu():
        raise ProbeError("menu_changed")
    result["dotMenu"] = True
    os.write(tui.fd, b"\r")
    tui.wait_for(tui.in_room, 35, "dot_view_not_confirmed")
    result["dotView"] = True
    before, narrow, after = (tui.snapshot(width) for width in (WIDE, NARROW, WIDE))
    result["visibleHeaders"] = [len(before), len(narrow), len(after)]
    if not before or not after:
        raise ProbeError("no_visible_message_headers")
    result["sameVisibleBlocksAfterResize"] = before == after
    result["nonemptyBlocks"] = sum(
        bool((block[0].split("│", 1)[1] + "".join(block[1:])).strip(" │"))
        for block in before
    )


def stop(tui, pid):
    # 只关闭本次启动的 CLI，既不发送 /quit 文本，也不操作共享桌面或守护进程。
    try:
        if tui.cursor.x == 2:
            for _ in range(2):
                if tui.eof:
                    break
                os.write(tui.fd, b"\x03")
                tui.drain(0.45)
            tui.drain(1)
    except Exception:
        # 子进程可能在最后一次写入之前自行退出。统一回收并检查退出码。
        pass
    finally:
        os.close(tui.fd)
    for sig in (signal.SIGTERM, signal.SIGKILL):
        done, status = os.waitpid(pid, os.WNOHANG)
        if done:
            return os.waitstatus_to_exitcode(status)
        os.kill(pid, sig)
        time.sleep(0.3)
    return os.waitstatus_to_exitcode(os.waitpid(pid, 0)[1])


def main():
    if not CLI.is_file():
        raise SystemExit("未找到 ChatGPT 内置 Codex")
    # 不继承当前 Codex 线程、桌面工具管道或 API 密钥。登录和账号切换由 CLI 管理。
    keep = {"HOME", "PATH", "LOGNAME", "USER", "TMPDIR", "SHELL", "CODEX_HOME",
            "HTTPS_PROXY", "HTTP_PROXY", "ALL_PROXY", "NO_PROXY", "SSL_CERT_FILE", "SSL_CERT_DIR"}
    env = {k: v for k, v in os.environ.items() if k.upper() in keep}
    env.update(TERM="xterm-256color", COLORTERM="truecolor", LANG="en_US.UTF-8", LC_ALL="en_US.UTF-8")
    pid, fd = pty.fork()
    if not pid:
        resize(0, WIDE)
        os.execve(CLI, [str(CLI), "--enable", "tui_dots", "--no-daemon", "--sandbox",
                        "read-only", "-c", "check_for_update_on_startup=false"], env)
    tui = Terminal(fd)
    result = {"dotMenu": False, "dotView": False, "sizes": [[w, ROWS] for w in (WIDE, NARROW, WIDE)]}
    try:
        verify(tui, result)
    except ProbeError as exc:
        result["error"] = str(exc)
    except Exception:
        # 第三方终端解析异常可能包含原文，禁止打印异常对象或回溯。
        result["error"] = "terminal_error"
    finally:
        result["cliExitCode"] = stop(tui, pid)
    print(json.dumps(result, indent=2))
    return int("error" in result or result["cliExitCode"] != 0 or not result.get("nonemptyBlocks"))


if __name__ == "__main__":
    raise SystemExit(main())
