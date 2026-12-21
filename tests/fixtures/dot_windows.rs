//! 供 Windows HTTP 合同测试独立编译的模拟 Codex。只通过 ConPTY 交换预设文字，
//! 不启动真实 CLI，不读用户配置或凭据，也不连接网络。消息内容与 macOS 夹具保持一致。
use std::{
    ffi::c_void,
    io::{self, Read, Write},
    os::windows::io::AsRawHandle,
    thread,
    time::Duration,
};

#[link(name = "kernel32")]
extern "system" {
    fn SetConsoleMode(handle: *mut c_void, mode: u32) -> i32;
    fn SetConsoleCP(code_page: u32) -> i32;
    fn SetConsoleOutputCP(code_page: u32) -> i32;
}

fn configure_console() {
    const ENABLE_VIRTUAL_TERMINAL_INPUT: u32 = 0x0200;
    const ENABLE_PROCESSED_OUTPUT: u32 = 0x0001;
    const ENABLE_WRAP_AT_EOL_OUTPUT: u32 = 0x0002;
    const ENABLE_VIRTUAL_TERMINAL_PROCESSING: u32 = 0x0004;
    let output =
        ENABLE_PROCESSED_OUTPUT | ENABLE_WRAP_AT_EOL_OUTPUT | ENABLE_VIRTUAL_TERMINAL_PROCESSING;
    // SAFETY: 标准句柄仅借用到本次调用返回。测试进程位于独立伪控制台，关闭回显、
    // 逐行输入和系统快捷键处理后，逐字核对主机写入的斜杠命令、粘贴块与回车顺序。
    unsafe {
        assert_ne!(SetConsoleCP(65001), 0);
        assert_ne!(SetConsoleOutputCP(65001), 0);
        assert_ne!(
            SetConsoleMode(io::stdin().as_raw_handle(), ENABLE_VIRTUAL_TERMINAL_INPUT),
            0
        );
        assert_ne!(SetConsoleMode(io::stdout().as_raw_handle(), output), 0);
    }
}

/// 每段重绘主动刷新，既不依赖换行，也不假设 ConPTY 会原样转发控制序列或数据块边界。
pub(crate) fn draw(text: &str) {
    let mut out = io::stdout().lock();
    out.write_all(text.as_bytes()).unwrap();
    out.flush().unwrap();
}

pub(crate) fn expect_input(expected: &[u8]) {
    let mut input = io::stdin().lock();
    let mut byte = [0];
    for &next in expected {
        input.read_exact(&mut byte).unwrap();
        assert_eq!(byte[0], next);
    }
}

/// 不同 Windows 版本可能把失焦转成控制台事件，或让启用 VT 输入的程序读到原始序列。
/// 只允许固定失焦通知缺席，绝不忽略额外字符或提前到达的回车。
fn expect_after_blur(expected: &[u8]) {
    let mut first = [0];
    io::stdin().read_exact(&mut first).unwrap();
    if first[0] == 0x1b {
        expect_input(b"[O");
        expect_input(expected);
    } else {
        assert_eq!(first[0], expected[0]);
        expect_input(&expected[1..]);
    }
}

pub(crate) fn empty_composer() {
    draw(concat!(
        "\x1b[191;1H  Dot\x1b[192;1H\x1b[2K  ? for shortcuts  ctrl+/ to switch · ctrl+c to close",
        "\x1b[189;1H\x1b[2K» Ask Codex to do anything\x1b[189;3H"
    ));
}

/// 普通收发与动态调宽测试使用同一套程序参数、输入模式和斜杠菜单。
/// 每个夹具都只能在启动时协商一次括号粘贴，重绘不能偷偷重新协商。
pub(crate) fn enter_room() {
    let args: Vec<_> = std::env::args().skip(1).collect();
    if args == ["features", "list"] {
        println!("tui_dots   under development  false");
        std::process::exit(0);
    }
    assert_eq!(
        args,
        [
            "--enable",
            "tui_dots",
            "--no-daemon",
            "--sandbox",
            "read-only",
            "-c",
            "check_for_update_on_startup=false",
        ]
    );
    configure_console();
    // 即使测试中途失败，也不给模拟终端留下永久阻塞的读操作。
    thread::spawn(|| {
        thread::sleep(Duration::from_secs(60));
        std::process::exit(1);
    });

    draw("\x1b[?2004h\x1b[?10");
    thread::sleep(Duration::from_millis(25));
    draw("04h\x1b[192;1H? for shortcuts  gpt-5\x1b[189;1H» Type\x1b[189;3H");
    expect_after_blur(b"/dot");
    draw("\x1b[2J\x1b[191;1Hopen your Dot conversation\x1b[189;1H» /dot");
    expect_after_blur(b"\r");
}

fn main() {
    enter_room();

    // 重绘相同的一条消息，再拆开页脚和第二条消息的绘制，覆盖增量更新和宽字符。
    draw("\x1b[2J\x1b[180;1H    09:41 you │ 你好");
    empty_composer();
    thread::sleep(Duration::from_millis(700));
    draw("\x1b[180;1H    09:41 you │ 你好");
    thread::sleep(Duration::from_millis(500));
    draw("\x1b[?2026h\x1b[192;1H\x1b[2K");
    thread::sleep(Duration::from_millis(250));
    draw("\x1b[181;1H    09:42 dot │ 收到消息");
    empty_composer();
    draw("\x1b[?2026l");

    // 只有实际收到完整粘贴和单次确认，才显示本人回显、送达提示和模拟回复。
    expect_input(b"\x1b[200~123\x1b[201~");
    draw("\x1b[192;1H\x1b[2K  Dot · idle · ctrl+/ to switch · ctrl+c to close\x1b[189;1H\x1b[2K» 123");
    expect_input(b"\r");
    draw("\x1b[182;1H    09:43 you │ 123\x1b[183;1H              │ Sending…");
    empty_composer();
    thread::sleep(Duration::from_millis(700));
    draw("\x1b[183;1H\x1b[2K              │ Delivered");
    empty_composer();
    thread::sleep(Duration::from_millis(550));
    draw("\x1b[184;1H    09:44 dot │ 测试回复");
    empty_composer();

    // 第二条草稿故意显示成另一个数字。主机必须在回车之前取消并关闭此终端。
    expect_input(b"\x1b[200~987\x1b[201~");
    draw("\x1b[192;1H\x1b[2K  Dot · idle · ctrl+/ to switch · ctrl+c to close\x1b[189;1H\x1b[2K» 984");
    assert_eq!(io::stdin().read(&mut [0]).unwrap_or(0), 0);
}
