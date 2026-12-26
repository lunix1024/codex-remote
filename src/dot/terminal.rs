//! 在独立的本地伪终端中运行桌面自带的 Codex。只允许固定 /dot 操作和经核对的正文。
//! 既不读取凭据，也不把房间内容、控制序列或终端报错写入日志、文件和普通事件流。
use super::{outbound, reflow::Review, screen, Access};
use serde_json::{json, Value};
#[cfg(target_os = "macos")]
use std::{
    fs::File,
    io::Read,
    os::{
        fd::{AsRawFd, FromRawFd},
        unix::process::CommandExt,
    },
    process::Child,
};
use std::{
    io::{self, Write},
    path::Path,
    process::{Command, Stdio},
    time::{Duration, Instant},
};
use tokio::sync::watch;

// 两个平台只替换伪终端的生命周期和管道。输入核对、授权、回显与消息提取共用同一套逻辑。
#[cfg(windows)]
#[path = "terminal_windows.rs"]
mod windows;
#[cfg(windows)]
use windows::Pty;

const ROWS: u16 = 192;
const COLUMNS: u16 = 140;
const WIDE: u16 = 200;
const REDRAW_TIMEOUT: Duration = Duration::from_millis(1500);
const IO_ERROR: &str = "本机 Dot 终端已断开，请重新打开。";
const START_ERROR: &str = "无法启动内置 Codex，请检查主机上的 ChatGPT 应用。";

/// 环境采用白名单，CLI 自行使用本机账号。排除主机口令、API 密钥和桌面适配器变量。
fn command(binary: &Path) -> Command {
    let mut cmd = Command::new(binary);
    cmd.env_clear();
    for (key, val) in std::env::vars_os() {
        match key.to_string_lossy().to_ascii_uppercase().as_str() {
            "HOME" | "PATH" | "LOGNAME" | "USER" | "TMPDIR" | "SHELL" | "CODEX_HOME"
            | "HTTPS_PROXY" | "HTTP_PROXY" | "ALL_PROXY" | "NO_PROXY" | "SSL_CERT_FILE"
            | "SSL_CERT_DIR" => {
                cmd.env(key, val);
            }
            // Windows 在清空继承环境后仍需能找到用户配置、系统组件和临时目录。
            // 只允许本地路径和用户标识，避免将服务口令和其他进程的启动参数传入 TUI。
            #[cfg(windows)]
            "SYSTEMROOT" | "WINDIR" | "SYSTEMDRIVE" | "COMSPEC" | "PATHEXT" | "TEMP" | "TMP"
            | "USERPROFILE" | "HOMEDRIVE" | "HOMEPATH" | "USERNAME" | "APPDATA"
            | "LOCALAPPDATA" | "PROGRAMDATA" | "PROGRAMFILES" | "PROGRAMFILES(X86)"
            | "PROGRAMW6432" => {
                cmd.env(key, val);
            }
            _ => {}
        }
    }
    cmd.env("LANG", "en_US.UTF-8")
        .env("LC_ALL", "en_US.UTF-8")
        .env("TERM", "xterm-256color")
        .env("COLORTERM", "truecolor");
    cmd
}

pub(super) async fn supports_dot(binary: &Path) -> bool {
    let mut cmd = tokio::process::Command::from(command(binary));
    #[cfg(windows)]
    {
        // 从 GUI 查询功能清单时禁止闪出控制台，也不要继承用户当前打开的项目。
        cmd.creation_flags(windows_sys::Win32::System::Threading::CREATE_NO_WINDOW);
        cmd.current_dir(std::env::temp_dir());
    }
    #[cfg(target_os = "macos")]
    cmd.current_dir("/");
    cmd.args(["features", "list"])
        .stdin(Stdio::null())
        .stderr(Stdio::null())
        .kill_on_drop(true);
    matches!(tokio::time::timeout(Duration::from_secs(4), cmd.output()).await,
        Ok(Ok(out)) if out.status.success() && String::from_utf8_lossy(&out.stdout).lines()
            .any(|line| line.split_whitespace().next() == Some("tui_dots")))
}

pub(super) fn run(
    binary: &Path,
    tx: &watch::Sender<Option<Value>>,
    enabled: &watch::Receiver<Access>,
    inbox: outbound::Inbox,
) -> Result<(), &'static str> {
    // 不使用手机传入的目录，不选中任何用户项目，更不替用户接受信任提示。
    let workspace = tempfile::tempdir().map_err(|_| START_ERROR)?;
    let mut cmd = command(binary);
    cmd.current_dir(workspace.path()).args([
        "--enable",
        "tui_dots",
        "--no-daemon",
        "--sandbox",
        "read-only",
        "-c",
        "check_for_update_on_startup=false",
    ]);
    drive(&mut cmd, tx, enabled, inbox)
}

#[cfg(target_os = "macos")]
struct Pty {
    // Rust 按声明顺序析构字段。macOS 在从端退出时可能等最后一批输出排空，
    // 必须先关主端再等待子进程，否则回复恰好到达时关闭页面可能卡在 wait4。
    master: File,
    _process: Process,
}

#[cfg(target_os = "macos")]
struct Process {
    child: Child,
}

#[cfg(target_os = "macos")]
impl Pty {
    fn start(cmd: &mut Command) -> io::Result<Self> {
        let mut master = -1;
        let mut slave = -1;
        let mut size = libc::winsize {
            ws_row: ROWS,
            ws_col: COLUMNS,
            ws_xpixel: 0,
            ws_ypixel: 0,
        };
        // SAFETY: openpty 成功后两个新描述符立即分别交给唯一 File 持有，失败时不使用。
        let (master, slave) = unsafe {
            if libc::openpty(
                &mut master,
                &mut slave,
                std::ptr::null_mut(),
                std::ptr::null_mut(),
                &mut size,
            ) != 0
            {
                return Err(io::Error::last_os_error());
            }
            (File::from_raw_fd(master), File::from_raw_fd(slave))
        };
        for fd in [master.as_raw_fd(), slave.as_raw_fd()] {
            // SAFETY: 两个 File 在本作用域内存活。禁用继承，标准流由 Command 显式复制。
            if unsafe { libc::fcntl(fd, libc::F_SETFD, libc::FD_CLOEXEC) } == -1 {
                return Err(io::Error::last_os_error());
            }
        }
        // 遇到终端异常或缓冲区饱和也要能及时取消，不能让阻塞写入拖住主机退出。
        if unsafe { libc::fcntl(master.as_raw_fd(), libc::F_SETFL, libc::O_NONBLOCK) } == -1 {
            return Err(io::Error::last_os_error());
        }
        cmd.stdin(slave.try_clone()?)
            .stdout(slave.try_clone()?)
            .stderr(slave);
        // SAFETY: 子进程在 exec 前仅调用异步信号安全的系统调用。新会话与桌面完全独立，
        // 退出时仅对这个进程组发信号，原有桌面后端和用户终端都不受影响。
        unsafe {
            cmd.pre_exec(|| {
                if libc::setsid() < 0 || libc::ioctl(0, libc::TIOCSCTTY.into(), 0) < 0 {
                    return Err(io::Error::last_os_error());
                }
                Ok(())
            });
        }
        let child = cmd.spawn()?;
        // 父进程不应持有从端，否则子进程退出时主端无法收到 EOF。
        cmd.stdin(Stdio::null())
            .stdout(Stdio::null())
            .stderr(Stdio::null());
        Ok(Self {
            master,
            _process: Process { child },
        })
    }

    /// 只改变当前私有 PTY 的宽度，不写入按键。
    fn resize(&self, columns: u16) -> io::Result<()> {
        let size = libc::winsize {
            ws_row: ROWS,
            ws_col: columns,
            ws_xpixel: 0,
            ws_ypixel: 0,
        };
        // SAFETY: master 在调用期间由 self 持有，size 是有效且只读的窗口尺寸。
        if unsafe { libc::ioctl(self.master.as_raw_fd(), libc::TIOCSWINSZ, &size) } < 0 {
            return Err(io::Error::last_os_error());
        }
        Ok(())
    }

    fn read(&mut self, buf: &mut [u8]) -> io::Result<usize> {
        let mut fd = libc::pollfd {
            fd: self.master.as_raw_fd(),
            events: libc::POLLIN,
            revents: 0,
        };
        // SAFETY: 传入一个有效 pollfd，在阻塞线程中最多等待 100ms 以便检查关闭信号。
        let n = unsafe { libc::poll(&mut fd, 1, 100) };
        if n < 0 {
            return Err(io::Error::last_os_error());
        }
        if n == 0 {
            return Ok(0);
        }
        match self.master.read(buf) {
            Ok(0) => Err(io::ErrorKind::UnexpectedEof.into()),
            result => result,
        }
    }
}

#[cfg(target_os = "macos")]
impl Drop for Process {
    fn drop(&mut self) {
        // 先结束进程组再 wait，避免已回收进程号被重用。关闭时绝不模拟键盘命令。
        let group = -(self.child.id() as libc::pid_t);
        // SAFETY: 仅由以上 setsid 后的子进程创建该组，Child 所有权仍归本对象。
        unsafe {
            libc::kill(group, libc::SIGTERM);
        }
        for _ in 0..10 {
            if matches!(self.child.try_wait(), Ok(Some(_))) {
                return;
            }
            std::thread::sleep(Duration::from_millis(20));
        }
        unsafe {
            libc::kill(group, libc::SIGKILL);
        }
        let _ = self.child.wait();
    }
}

/// 终端查询可跨任意多个 PTY 数据块。由 vt100 的解析器在收到完整查询后回复，
/// 严禁回显标题、剪贴板、未知序列，以及任何来自屏幕正文的字符串。
#[derive(Default)]
struct Replies {
    bytes: Vec<u8>,
    blur: bool,
    #[cfg(windows)]
    win32_keys: bool,
    // Ratatui 的一次同步重绘可能分多次到达。清屏与重新绘制之间不能取消息。
    drawing: Option<Instant>,
}

impl vt100::Callbacks for Replies {
    fn unhandled_csi(
        &mut self,
        screen: &mut vt100::Screen,
        first: Option<u8>,
        intermediate: Option<u8>,
        params: &[&[u16]],
        c: char,
    ) {
        // Windows 的 Codex 探测括号粘贴及 Win32 按键报告后才切换到分帧输入。
        // 某些 ConPTY 版本自行处理查询。只应答实际透传到这里的两种 DECRQM，
        // 严格区分带 $ 的查询和普通控制序列，不把任意终端参数拼成回复。
        if intermediate.is_some() {
            #[cfg(windows)]
            match (first, intermediate, params, c) {
                (Some(b'?'), Some(b'$'), [[2004]], 'p') => {
                    self.bytes.extend_from_slice(if screen.bracketed_paste() {
                        b"\x1b[?2004;1$y"
                    } else {
                        b"\x1b[?2004;2$y"
                    });
                }
                (Some(b'?'), Some(b'$'), [[9001]], 'p') => {
                    self.bytes.extend_from_slice(if self.win32_keys {
                        b"\x1b[?9001;1$y"
                    } else {
                        b"\x1b[?9001;2$y"
                    });
                }
                _ => {}
            }
            return;
        }
        match (first, params, c) {
            #[cfg(windows)]
            (Some(b'?'), [[9001]], 'h' | 'l') => self.win32_keys = c == 'h',
            (None, [[6]], 'n') => {
                let (row, col) = screen.cursor_position();
                let _ = write!(self.bytes, "\x1b[{};{}R", row + 1, col + 1);
            }
            (None, [[5]], 'n') => self.bytes.extend_from_slice(b"\x1b[0n"),
            (None, [[0]] | [], 'c') => self.bytes.extend_from_slice(b"\x1b[?6c"),
            (Some(b'?'), [[1004]], 'h') => {
                // ConPTY 自己就可能请求焦点报告，Windows CLI 又会关闭它。
                // 此时写入失焦序列可能被解析为用户按键，不能当作通用握手。
                if !cfg!(windows) {
                    self.bytes.extend_from_slice(b"\x1b[O");
                }
                self.blur = true;
            }
            (Some(b'?'), [[2026]], 'h') => {
                self.drawing.get_or_insert_with(Instant::now);
            }
            (Some(b'?'), [[2026]], 'l') => self.drawing = None,
            _ => {}
        }
    }

    fn unhandled_osc(&mut self, _: &mut vt100::Screen, params: &[&[u8]]) {
        if params == [b"11".as_slice(), b"?".as_slice()] {
            self.bytes
                .extend_from_slice(b"\x1b]11;rgb:0000/0000/0000\x1b\\");
        }
    }
}

enum Phase {
    Ready,
    Typing(usize),
    Menu,
    Confirm,
    Opening,
    Live,
    Wide,
    // 等确认恢复后再采信宽屏。保留两份物理排版，识别 ConPTY 的旧画面回放。
    Restoring(Vec<screen::Block>),
}

/// 尺寸变更成功后丢弃上一宽度的画面，等待 CLI 重新画出消息和底栏。失败时
/// 保留原解析器。vt100 不记录 Windows 专用的 9001 模式，需要单独沿用，
/// 否则一次调宽后就不能再通过安全按键报告输入换行。
fn resize(pty: &Pty, vt: &mut vt100::Parser<Replies>, columns: u16) -> io::Result<()> {
    pty.resize(columns)?;
    let modes = vt.screen().input_mode_formatted();
    let replies = Replies {
        blur: vt.callbacks().blur,
        #[cfg(windows)]
        win32_keys: vt.callbacks().win32_keys,
        ..Replies::default()
    };
    *vt = vt100::Parser::new_with_callbacks(ROWS, columns, 0, replies);
    vt.process(&modes);
    Ok(())
}

/// 授权核对与写入放在同一个线程连续执行。macOS 直接写入主端，Windows 必须
/// 把核对动作也交给管道写线程，避免排队期间撤销权限后仍补写回车。
trait TerminalInput: Write {
    fn write_checked(
        &mut self,
        bytes: &[u8],
        valid: impl FnOnce() -> bool + Send + 'static,
    ) -> io::Result<()>;
}

#[cfg(any(target_os = "macos", test))]
impl TerminalInput for std::fs::File {
    fn write_checked(
        &mut self,
        bytes: &[u8],
        valid: impl FnOnce() -> bool + Send + 'static,
    ) -> io::Result<()> {
        if !valid() {
            return Err(io::ErrorKind::PermissionDenied.into());
        }
        self.write_all(bytes)
    }
}

fn drive(
    cmd: &mut Command,
    tx: &watch::Sender<Option<Value>>,
    enabled: &watch::Receiver<Access>,
    mut inbox: outbound::Inbox,
) -> Result<(), &'static str> {
    let mut pty = Pty::start(cmd).map_err(|_| START_ERROR)?;
    let mut vt = vt100::Parser::new_with_callbacks(ROWS, COLUMNS, 0, Replies::default());
    let mut buf = [0u8; 32 * 1024];
    let mut phase = Phase::Ready;
    let mut deadline = Instant::now() + Duration::from_secs(25);
    let mut next = Instant::now();
    let mut dirty = false;
    let mut missing_footer = None;
    let mut previous = None;
    let mut sending = None;
    let mut review = Review::default();
    while !tx.is_closed() && !enabled.has_changed().unwrap_or(true) && enabled.borrow().enabled {
        match pty.read(&mut buf) {
            Ok(0) => {}
            Ok(n) => {
                vt.process(&buf[..n]);
                let replies = vt.callbacks_mut();
                if !replies.bytes.is_empty() {
                    pty.master.write_all(&replies.bytes).map_err(|_| IO_ERROR)?;
                    replies.bytes.clear();
                }
                dirty = true;
            }
            Err(e)
                if matches!(
                    e.kind(),
                    io::ErrorKind::WouldBlock | io::ErrorKind::Interrupted
                ) =>
            {
                continue
            }
            Err(_) => return Err(IO_ERROR),
        }
        // 只对本地重绘合并更新。没有终端输出时不再重建屏幕，也不向云端轮询。
        let now = Instant::now();
        if let Some(started) = vt.callbacks().drawing {
            if started.elapsed() >= Duration::from_secs(3) {
                return Err("Dot 界面更新未完成，请刷新重试。");
            }
            continue;
        }
        if now < next
            || (!dirty
                && matches!(phase, Phase::Live)
                && sending.is_none()
                && !inbox.pending()
                && !review.due(now))
        {
            continue;
        }
        // 阻塞等待终端输出期间可能已切到后台或撤销授权，不能再确认 /dot 命令。
        if tx.is_closed() || enabled.has_changed().unwrap_or(true) {
            break;
        }
        next = now + Duration::from_millis(120);
        let lines: Vec<String> = vt.screen().rows(0, vt.screen().size().1).collect();
        let cursor = vt.screen().cursor_position();
        // 调宽时绝不消费发送请求或外发临时快照。宽屏没有及时重绘就放弃复核，
        // 恢复后重新核对原宽度和输入框，排队的请求仍须经过原有的时效与权限检查。
        if matches!(phase, Phase::Wide) {
            let wide = screen::blocks(&lines);
            // Windows 可能先完整回放 140 列的旧画面。如果两次排版确实相同
            // （例如全部是手动换行），等待到期后仍可用相同的断点核对。
            #[cfg(windows)]
            if now < deadline && !review.wide_ready(&wide) {
                continue;
            }
            #[cfg(target_os = "macos")]
            if wide.is_empty() && now < deadline {
                continue;
            }
            resize(&pty, &mut vt, COLUMNS).map_err(|_| IO_ERROR)?;
            phase = Phase::Restoring(wide);
            deadline = now + REDRAW_TIMEOUT;
            dirty = false;
            continue;
        }
        if let Phase::Restoring(wide) = &phase {
            let restored = screen::blocks(&lines);
            let ready = dirty && !restored.is_empty();
            #[cfg(windows)]
            let ready = ready && review.restored(&restored, wide, now >= deadline);
            if !ready {
                if now < deadline {
                    continue;
                }
                return Err("Dot 窗口未能恢复，请刷新后重试。");
            }
            review.finish(wide);
            phase = Phase::Live;
        }
        if now >= deadline && !matches!(phase, Phase::Live) {
            return Err(match phase {
                Phase::Ready => "Codex 未就绪，请在电脑上检查登录状态、信任提示和终端版本。",
                Phase::Opening => "无法加载 Dot，请检查当前账号是否已启用 Dot。",
                _ => "未能确认 /dot 菜单，已停止操作。请检查内置 Codex 版本。",
            });
        }
        match phase {
            Phase::Ready
                if screen::ready(&lines, cursor)
                    && (vt.callbacks().blur
                        || (cfg!(windows) && vt.screen().bracketed_paste())) =>
            {
                deadline = now + Duration::from_secs(6);
                phase = Phase::Typing(0);
            }
            Phase::Typing(index) => {
                // 分次输入以便 TUI 识别斜杠命令。未知弹窗即使截走按键，也不能收到回车。
                pty.master
                    .write_all(&b"/dot"[index..index + 1])
                    .map_err(|_| IO_ERROR)?;
                phase = if index == 3 {
                    Phase::Menu
                } else {
                    Phase::Typing(index + 1)
                };
            }
            // 弹窗可能保留旧的输入行和光标坐标，但隐藏了真实光标。失焦前后
            // 均须看到可编辑的输入框和目标菜单，避免把回车交给尚未识别的弹窗。
            Phase::Menu if !vt.screen().hide_cursor() && screen::dot_menu(&lines, cursor) => {
                #[cfg(target_os = "macos")]
                pty.master.write_all(b"\x1b[O").map_err(|_| IO_ERROR)?;
                phase = Phase::Confirm;
            }
            Phase::Confirm => {
                if vt.screen().hide_cursor() || !screen::dot_menu(&lines, cursor) {
                    return Err("Dot 菜单已变化，已停止操作。");
                }
                // 确认菜单也可能改变已读状态，撤销查看或关页后不可继续进入。
                let access = enabled.clone();
                let frames = tx.clone();
                pty.master
                    .write_checked(b"\r", move || {
                        !frames.is_closed() && !access.has_changed().unwrap_or(true)
                    })
                    .map_err(|_| IO_ERROR)?;
                phase = Phase::Opening;
                deadline = now + Duration::from_secs(35);
            }
            Phase::Opening if screen::in_room(&lines) => {
                // 切换视图与首批历史可能分两次绘制，等下一帧再读取。
                phase = Phase::Live;
                dirty = true;
                next = now + Duration::from_millis(320);
            }
            Phase::Live => {
                if !screen::in_room(&lines) {
                    // ConPTY 会独立合并终端重绘，可能先交付清屏或同步结束标志，
                    // 下一批才恢复页脚。这期间不发布快照、不取发送请求、不确认回车。
                    // 若始终无法确认仍在目标界面，按原有逻辑停止同步。
                    if cfg!(windows)
                        && missing_footer.get_or_insert(now).elapsed() < Duration::from_millis(500)
                    {
                        dirty = true;
                        continue;
                    }
                    return Err("已离开 Dot 或无法识别当前界面，已停止同步。");
                }
                missing_footer = None;
                let blocks = screen::blocks(&lines);
                let (mut current, uncertain) = {
                    let mut uncertain = Vec::new();
                    let current: Vec<_> = blocks
                        .iter()
                        .enumerate()
                        .map(|(i, block)| {
                            let (message, check) = block.display();
                            if !check.is_empty() {
                                uncertain.push(i);
                            }
                            message
                        })
                        .collect();
                    (current, uncertain)
                };
                inbox.set_ready();
                if enabled.borrow().send {
                    let frame = Composer {
                        vt: vt.screen(),
                        #[cfg(windows)]
                        win32_keys: vt.callbacks().win32_keys,
                        lines: &lines,
                        current: &current,
                    };
                    match process_send(
                        &mut pty.master,
                        &mut inbox,
                        &mut sending,
                        frame,
                        enabled,
                        tx,
                    )? {
                        SendStep::Snapshot => {}
                        // 输入区会临时挤占历史空间，粘贴中间帧不能冒充会话更新。
                        SendStep::Draft => continue,
                        SendStep::Cancelled(id) => {
                            // 最后一帧携带确切的未提交编号，避免 SSE 抢在 HTTP 409
                            // 前断开时被误报成发送结果未知。关闭终端，丢弃无法核对的草稿。
                            tx.send_replace(Some(json!({
                                "kind":"error",
                                "message":DRAFT_MISMATCH,
                                "notSubmittedRequestId":id.to_string(),
                            })));
                            return Ok(());
                        }
                    }
                }
                let check = review.present(blocks, &mut current, &uncertain, now);
                if previous.as_ref() != Some(&current) {
                    tx.send_replace(Some(json!({"kind":"snapshot","messages":current})));
                    previous = Some(current);
                }
                dirty = false;
                // 首屏先发。粘贴、确认回车、等待本人回显期间都保持 140 列不变。
                if check && sending.is_none() && !inbox.pending() {
                    if !screen::sending(&lines)
                        && screen::empty_composer(&lines, cursor)
                        && resize(&pty, &mut vt, WIDE).is_ok()
                    {
                        phase = Phase::Wide;
                        deadline = now + REDRAW_TIMEOUT;
                    } else {
                        // 输入框忙或系统拒绝调宽时原屏仍可用，不中断查看，也不反复尝试。
                        review.finish(&[]);
                    }
                }
            }
            _ => {}
        }
    }
    Ok(())
}

struct Composer<'a> {
    vt: &'a vt100::Screen,
    #[cfg(windows)]
    win32_keys: bool,
    lines: &'a [String],
    current: &'a [screen::Message],
}

enum Sending {
    Pasted(outbound::Request, Instant),
    Submitted(outbound::Request, Instant, Vec<screen::Message>),
}

/// 一次显式粘贴有可能被 Codex 当作本地图片路径。将路径分隔符和 URL 编码前缀单独
/// 作为一字符的粘贴事件，防止任一粘贴块指向本机文件。终端工作目录本身是空目录。
/// 只有前面严格拒绝控制码、且终端确认开启 bracketed paste 后才能调用。
fn paste(text: &str) -> Vec<u8> {
    fn block(data: &mut Vec<u8>, chunk: &str) {
        if !chunk.is_empty() {
            data.extend_from_slice(b"\x1b[200~");
            #[cfg(target_os = "macos")]
            data.extend_from_slice(chunk.as_bytes());
            #[cfg(windows)]
            for &byte in chunk.as_bytes() {
                // 原始 LF 在部分 ConPTY 输入模式下等同于 Ctrl+Enter，可能绕过
                // 草稿核对提前提交。以虚拟键码为 0 的固定 Win32 报告表示换行。
                // 接收端若没有启用分帧粘贴，不会得到回车键，草稿不匹配则取消。
                if byte == b'\n' {
                    data.extend_from_slice(WINDOWS_LINE_BREAK);
                } else {
                    data.push(byte);
                }
            }
            data.extend_from_slice(b"\x1b[201~");
        }
    }
    let mut data = Vec::new();
    let mut offset = 0;
    for (i, _) in text.match_indices(['/', '\\', '%']) {
        block(&mut data, &text[offset..i]);
        block(&mut data, &text[i..i + 1]);
        offset = i + 1;
    }
    block(&mut data, &text[offset..]);
    data
}

#[cfg(windows)]
const WINDOWS_LINE_BREAK: &[u8] = b"\x1b[0;0;10;1;0;1_";

const DRAFT_MISMATCH: &str = "无法核对 Dot 输入框，已取消发送。请刷新后重试。";

enum SendStep {
    Snapshot,
    Draft,
    Cancelled(uuid::Uuid),
}

/// 只有 Snapshot 可以作为消息广播。所有状态均在同一 PTY 线程中推进，
/// HTTP 请求不能直接操作主端。一旦进入 Submitted 再无回车或确认取消的路径。
fn process_send(
    writer: &mut impl TerminalInput,
    inbox: &mut outbound::Inbox,
    sending: &mut Option<Sending>,
    frame: Composer<'_>,
    access: &watch::Receiver<Access>,
    tx: &watch::Sender<Option<Value>>,
) -> Result<SendStep, &'static str> {
    let now = Instant::now();
    let cursor = frame.vt.cursor_position();
    let editable = frame.vt.bracketed_paste() && !frame.vt.hide_cursor();
    let write_check = |inbox: &outbound::Inbox, request: &outbound::Request| {
        let allowed = inbox.write_check(request);
        let access = access.clone();
        let frames = tx.clone();
        move || allowed() && !frames.is_closed() && !access.has_changed().unwrap_or(true)
    };
    match sending.take() {
        None => {
            let Some(request) = inbox.next() else {
                return Ok(SendStep::Snapshot);
            };
            #[cfg(windows)]
            if request.text.contains('\n') && !frame.win32_keys {
                request.reject("当前 Windows 终端无法安全输入换行，请发送单行文字。");
                return Ok(SendStep::Snapshot);
            }
            if !editable || !screen::empty_composer(frame.lines, cursor) {
                request.reject("未确认 Dot 主对话的空输入框，未发送。请刷新后重试。");
                return Ok(SendStep::Snapshot);
            }
            writer
                .write_checked(&paste(&request.text), write_check(inbox, &request))
                .map_err(|_| IO_ERROR)?;
            *sending = Some(Sending::Pasted(request, now));
            Ok(SendStep::Draft)
        }
        Some(Sending::Pasted(mut request, start)) => {
            // 必须经重绘看到本人本次完整正文和光标。不能凭粘贴成功就按回车。
            if start.elapsed() >= Duration::from_secs(3) {
                let id = request.id;
                request.reject(DRAFT_MISMATCH);
                return Ok(SendStep::Cancelled(id));
            }
            if start.elapsed() < Duration::from_millis(250)
                || !editable
                || !screen::matches_composer(frame.lines, cursor, &request.text)
            {
                *sending = Some(Sending::Pasted(request, start));
                return Ok(SendStep::Draft);
            }
            // 先标记再写入，部分写入、进程退出和网络断开均按结果未知处理。
            request.mark_submitted();
            if let Err(error) = writer.write_checked(b"\r", write_check(inbox, &request)) {
                if error.kind() == io::ErrorKind::PermissionDenied {
                    // 写线程明确拒绝执行，回车从未写出，可向客户端确认未发送。
                    request.reject("Dot 连接已失效，已取消发送。");
                }
                return Err(IO_ERROR);
            }
            *sending = Some(Sending::Submitted(request, now, frame.current.to_vec()));
            Ok(SendStep::Draft)
        }
        Some(Sending::Submitted(request, start, before)) => {
            // 最新本人气泡在网络确认前可能仍为 Sending…。只报告已观察到回显，
            // 不承诺送达或已读。屏幕识别不出时交给客户端人工核对。
            if start.elapsed() >= Duration::from_millis(350)
                && !screen::sending(frame.lines)
                && screen::empty_composer(frame.lines, cursor)
                && outbound::has_echo(&before, frame.current, &request.text)
            {
                request.echoed();
            } else if start.elapsed() < Duration::from_secs(12) {
                *sending = Some(Sending::Submitted(request, start, before));
            }
            Ok(SendStep::Snapshot)
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn paste_separates_file_paths_and_preserves_line_breaks() {
        let text = "查看 file:///tmp/a.png 和 C:\\test.png\n进度 80%";
        let bytes = paste(text);
        let encoded = std::str::from_utf8(&bytes).unwrap();
        let mut plain = String::new();
        for block in encoded.split_terminator("\x1b[201~") {
            let payload = block.strip_prefix("\x1b[200~").unwrap();
            assert!(!payload.contains(['/', '\\', '%']) || payload.len() == 1);
            #[cfg(windows)]
            {
                assert!(!payload.contains('\n'));
                plain.push_str(
                    &payload.replace(std::str::from_utf8(WINDOWS_LINE_BREAK).unwrap(), "\n"),
                );
            }
            #[cfg(target_os = "macos")]
            plain.push_str(payload);
        }
        assert_eq!(plain, text);
        assert!(!bytes.contains(&b'\r'));
    }

    #[tokio::test]
    async fn permission_revoked_while_pasted_never_sends_enter() {
        // 即使正文和光标都完全匹配，只要用户撤销了发送，主机也必须取消提交。
        let mut screen = vt100::Parser::new(ROWS, COLUMNS, 0);
        screen.process(
            "\x1b[?2004h\x1b[191;1H  Dot\x1b[192;1H  ⌃/ to switch · ⌃c to close\x1b[189;1H› 你好"
                .as_bytes(),
        );
        let lines: Vec<_> = screen.screen().rows(0, COLUMNS).collect();
        assert!(screen::matches_composer(
            &lines,
            screen.screen().cursor_position(),
            "你好"
        ));
        let (mut outbox, mut inbox) = outbound::channel(|| true);
        inbox.set_ready();
        let receipt = outbox
            .submit(uuid::Uuid::new_v4(), "你好".into(), || true)
            .unwrap();
        let mut sending = Some(Sending::Pasted(
            inbox.next().unwrap(),
            Instant::now() - Duration::from_secs(1),
        ));
        let (switch, enabled) = watch::channel(Access {
            enabled: true,
            send: true,
        });
        let (tx, _rx) = watch::channel(None);
        switch.send_replace(Access {
            enabled: true,
            send: false,
        });
        let mut writer = tempfile::tempfile().unwrap();
        let frame = Composer {
            vt: screen.screen(),
            #[cfg(windows)]
            win32_keys: true,
            lines: &lines,
            current: &[],
        };
        assert!(process_send(&mut writer, &mut inbox, &mut sending, frame, &enabled, &tx).is_err());
        assert_eq!(writer.metadata().unwrap().len(), 0);
        assert_eq!(outbound::wait(receipt).await.unwrap_err().status, 409);
    }

    #[test]
    fn closing_with_unread_output_releases_the_pty() {
        // 模拟回复刚到时立即关闭。子进程持续写，父进程特意不排空现有输出。
        let (done, finished) = std::sync::mpsc::channel();
        let worker = std::thread::spawn(move || {
            #[cfg(target_os = "macos")]
            let mut cmd = {
                let mut cmd = Command::new("/usr/bin/yes");
                cmd.arg("simulated Dot update");
                cmd
            };
            #[cfg(windows)]
            let mut cmd = {
                // 仅启动本测试程序中指定的输出夹具，验证大于管道容量的重绘不会卡住关闭。
                let mut cmd = command(&std::env::current_exe().unwrap());
                cmd.current_dir(std::env::temp_dir())
                    .env("CODEX_REMOTE_DOT_TEST_OUTPUT", "1")
                    .args(["--ignored", "--nocapture", "windows_dot_output_fixture"]);
                cmd
            };
            let mut pty = Pty::start(&mut cmd).unwrap();
            let mut first = [0; 32 * 1024];
            let start = Instant::now();
            while pty.read(&mut first).unwrap() == 0 {
                assert!(start.elapsed() < Duration::from_secs(2));
            }
            std::thread::sleep(Duration::from_millis(80));
            drop(pty);
            done.send(()).unwrap();
        });
        finished
            .recv_timeout(Duration::from_secs(3))
            .expect("终端未按时释放");
        worker.join().unwrap();
    }

    #[cfg(windows)]
    #[test]
    #[ignore = "仅供 ConPTY 关闭测试启动的隔离子进程"]
    fn windows_dot_output_fixture() {
        if std::env::var("CODEX_REMOTE_DOT_TEST_OUTPUT").as_deref() != Ok("1") {
            return;
        }
        let mut out = io::stdout().lock();
        let start = Instant::now();
        let batch = "simulated Dot update\r\n".repeat(256);
        while start.elapsed() < Duration::from_secs(5) && out.write_all(batch.as_bytes()).is_ok() {}
    }

    #[test]
    fn terminal_queries_are_fragment_safe_and_never_echo_payloads() {
        let mut vt = vt100::Parser::new_with_callbacks(ROWS, COLUMNS, 0, Replies::default());
        // 只回复明确支持的光标、背景和失焦请求。剪贴板读取和窗口标题没有回显。
        for byte in
            b"\x1b[?1004h\x1b[3;7H\x1b[6n\x1b]52;c;?\x07\x1b]0;PRIVATE\x07\x1b]11;?\x07\x1b[?2026h"
        {
            vt.process(&[*byte]);
        }
        let mut expected = Vec::new();
        #[cfg(target_os = "macos")]
        expected.extend_from_slice(b"\x1b[O");
        expected.extend_from_slice(b"\x1b[3;7R\x1b]11;rgb:0000/0000/0000\x1b\\");
        assert_eq!(vt.callbacks().bytes, expected);
        assert!(vt.callbacks().drawing.is_some());
        vt.process(b"\x1b[?2026l");
        assert!(vt.callbacks().drawing.is_none());
    }

    #[cfg(windows)]
    #[tokio::test]
    async fn windows_rechecks_list_url_and_manual_break_before_resuming_send() {
        // 独立测试程序只从真实 ConPTY 尺寸读出重排时机，不连接真实账号。
        // 它在宽屏会多显示一条旧记录，恢复后才追加新回复并接受一次发送。
        let dir = tempfile::tempdir().unwrap();
        let binary = dir.path().join("dot resize.exe");
        let rustc = std::env::var_os("RUSTC").unwrap_or_else(|| "rustc".into());
        assert!(Command::new(rustc)
            .args([
                "--edition=2021",
                "tests/fixtures/dot_resize_windows.rs",
                "-o"
            ])
            .arg(&binary)
            .status()
            .unwrap()
            .success());
        let (tx, mut rx) = watch::channel(None);
        let (_switch, enabled) = watch::channel(Access {
            enabled: true,
            send: true,
        });
        let (mut outbox, inbox) = outbound::channel(|| true);
        let task = tokio::task::spawn_blocking(move || run(&binary, &tx, &enabled, inbox));
        let expected = [
            format!(
                "1. {}end next\n\n{}\n新段落",
                "a ".repeat(57),
                "x".repeat(120)
            ),
            format!(
                "看 https://example.org/{}{}",
                "a".repeat(97),
                "b".repeat(40)
            ),
            format!("下载链接：\nhttps://example.org/{} 详情", "a".repeat(92)),
        ];
        // 先有常规宽度的首屏。后续只允许原消息的分段得到修正或新增回复，
        // 不允许把临时宽屏、重绘中的空消息或额外的旧历史发布给客户端。
        let mut corrected = false;
        let mut initial = true;
        let received = tokio::time::timeout(Duration::from_secs(10), async {
            loop {
                rx.changed().await.expect("伪终端提前退出");
                let frame = rx.borrow_and_update();
                let rows = frame.as_ref().unwrap()["messages"].as_array().unwrap();
                assert!(matches!(rows.len(), 3 | 4));
                assert_eq!(rows[0]["time"], "09:41");
                if initial {
                    assert_eq!(rows[0]["text"], expected[0].replace("\n新段落", "新段落"));
                    initial = false;
                }
                let exact = rows
                    .iter()
                    .zip(&expected)
                    .all(|(row, text)| row["text"] == *text);
                if rows.len() == 4 {
                    assert_eq!(rows[3]["text"], "新回复");
                    assert!(corrected && exact, "新回复到达后仍须保留复核结果");
                    break;
                }
                assert!(!corrected || exact, "不能重新发布未经核对的旧排版");
                corrected = exact;
            }
        })
        .await;
        // 失败时也关闭查看，避免测试超时后仍有后台线程等候终端。
        if received.is_err() {
            drop(rx);
            let _ = task.await;
            panic!("没有在同一 Windows 终端完成调宽、复核和恢复");
        }
        let receipt = outbox
            .submit(uuid::Uuid::new_v4(), "123".into(), || true)
            .unwrap();
        assert_eq!(outbound::wait(receipt).await.unwrap(), "echoed");
        // 发送回执与快照是两条独立通道，收到回执时快照可能尚未发布。
        tokio::time::timeout(Duration::from_secs(2), rx.changed())
            .await
            .unwrap()
            .unwrap();
        assert_eq!(rx.borrow().as_ref().unwrap()["messages"][4]["text"], "123");
        drop(rx);
        task.await.unwrap().unwrap();
    }

    #[cfg(target_os = "macos")]
    #[tokio::test]
    async fn resize_only_on_ambiguous_breaks_and_never_publish_wide_history() {
        // 真实伪终端配合虚构历史。夹具只响应窗口尺寸变化，收到额外按键、重复
        // 调宽都会自行退出，因而也能发现只修正字符串但未实际切换窗口的错误。
        let dir = tempfile::tempdir().unwrap();
        let binary = dir.path().join("dot-resize");
        assert!(Command::new("cc")
            .args(["tests/fixtures/dot_resize.c", "-o"])
            .arg(&binary)
            .status()
            .unwrap()
            .success());
        let (tx, mut rx) = watch::channel(None);
        let (_switch, enabled) = watch::channel(Access {
            enabled: true,
            send: true,
        });
        let (mut outbox, inbox) = outbound::channel(|| true);
        let task = tokio::task::spawn_blocking(move || run(&binary, &tx, &enabled, inbox));
        let full = "x".repeat(120);
        for (count, expected) in [
            (1, format!("{full}新段落")),
            (1, format!("{full}\n新段落")),
            (2, format!("{full}\n新段落")),
        ] {
            tokio::time::timeout(Duration::from_secs(8), rx.changed())
                .await
                .unwrap()
                .unwrap();
            let frame = rx.borrow_and_update();
            let rows = frame.as_ref().unwrap()["messages"].as_array().unwrap();
            assert_eq!(rows.len(), count);
            assert_eq!(rows[0]["text"], expected);
            if count == 2 {
                assert_eq!(rows[1]["text"], "新回复");
            }
        }
        assert!(tokio::time::timeout(Duration::from_secs(1), rx.changed())
            .await
            .is_err());
        // 只发送给编译出来的 C 夹具，确认核对完成后能继续粘贴、回车并识别回显。
        let receipt = outbox
            .submit(uuid::Uuid::new_v4(), "123".into(), || true)
            .unwrap();
        assert_eq!(outbound::wait(receipt).await.unwrap(), "echoed");
        let frame = rx.borrow().clone().unwrap();
        assert_eq!(frame["messages"][0]["text"], format!("{full}\n新段落"));
        assert_eq!(frame["messages"][2]["text"], "123");
        drop(rx);
        task.await.unwrap().unwrap();
    }

    #[cfg(windows)]
    #[test]
    fn windows_paste_queries_follow_negotiated_modes() {
        let mut vt = vt100::Parser::new_with_callbacks(ROWS, COLUMNS, 0, Replies::default());
        // 模拟控制台拆包、切换模式及无关查询。只有两个已知模式允许产生固定响应。
        for byte in b"\x1b[?2004h\x1b[?2004$p\x1b[?9001$p\x1b[?9001h\x1b[?9001$p\x1b[?9999$p" {
            vt.process(&[*byte]);
        }
        assert_eq!(
            vt.callbacks().bytes,
            b"\x1b[?2004;1$y\x1b[?9001;2$y\x1b[?9001;1$y"
        );
    }

    /// 仅供手动验收。该测试会打开真实 Dot，可能更新已读状态；绝不输出原文或请求发送。
    #[tokio::test]
    #[ignore]
    async fn local_dot_visible_messages() {
        // 与正式主机使用相同的桌面安装发现逻辑，不自动转向全局命令行安装。
        let binary = crate::desktop::check().await.unwrap().binary;
        assert!(supports_dot(&binary).await, "内置 CLI 无 tui_dots");
        let (tx, mut rx) = watch::channel(None);
        let (_switch, enabled) = watch::channel(Access {
            enabled: true,
            send: false,
        });
        let (_outbox, inbox) = outbound::channel(|| true);
        let task = tokio::task::spawn_blocking(move || run(&binary, &tx, &enabled, inbox));
        let result = tokio::time::timeout(Duration::from_secs(70), async {
            while rx.changed().await.is_ok() {
                let count = rx
                    .borrow_and_update()
                    .as_ref()
                    .and_then(|v| v["messages"].as_array())
                    .map_or(0, Vec::len);
                if count > 0 {
                    return count;
                }
            }
            0
        })
        .await
        .unwrap_or(0);
        drop(rx);
        task.await.unwrap().unwrap();
        assert!(result > 0, "没有识别到可见正文");
        eprintln!("已读取 {result} 条可见消息，终端已关闭。");
    }
}
