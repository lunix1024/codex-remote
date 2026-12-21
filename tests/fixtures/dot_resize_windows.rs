//! 独立编译的 Windows 调宽夹具。三个断行样本共用一次真实 ConPTY 调宽和恢复，
//! 不读取主机标记文件、不启动其他程序，也不接触真实账号。
#[path = "dot_windows.rs"]
#[allow(dead_code)]
mod shared;

use shared::{draw, empty_composer, expect_input};
use std::{
    ffi::c_void,
    io::{self, Read},
    os::windows::io::AsRawHandle,
    sync::mpsc,
    thread,
    time::Duration,
};

// 与 Win32 的 CONSOLE_SCREEN_BUFFER_INFO 布局一致。测试程序只依赖标准库，
// 不能因引入额外依赖而需要网络或另一轮 Cargo 构建。
#[derive(Default)]
#[repr(C)]
struct BufferInfo {
    size: [i16; 2],
    cursor: [i16; 2],
    attributes: u16,
    window: [i16; 4],
    max_window: [i16; 2],
}

#[link(name = "kernel32")]
extern "system" {
    fn GetConsoleScreenBufferInfo(handle: *mut c_void, info: *mut BufferInfo) -> i32;
}

fn columns() -> i16 {
    let mut info = BufferInfo::default();
    // SAFETY: 查询期间仅借用标准输出句柄，结果写入完整的本地结构体。
    let ok = unsafe { GetConsoleScreenBufferInfo(io::stdout().as_raw_handle(), &mut info) };
    assert_ne!(ok, 0);
    let [left, top, right, bottom] = info.window;
    assert_eq!(bottom - top + 1, 192);
    right - left + 1
}

fn wait_resize(from: i16, to: i16) {
    while columns() == from {
        thread::sleep(Duration::from_millis(10));
    }
    assert_eq!(columns(), to);
}

fn redraw(width: i16, split: bool) {
    if split {
        // 调整缓冲区后，ConPTY 会先重放仍带完整页脚的旧画面。模拟程序稍后才
        // 得到尺寸事件，此前不能把旧宽度当作新排版，也不能把宽屏历史推给客户端。
        thread::sleep(Duration::from_millis(280));
        assert_eq!(columns(), width);
    }
    let numbered = format!("1. {}end", "a ".repeat(57));
    let url = format!("看 https://example.org/{}", "a".repeat(97));
    let tail = "b".repeat(40);
    let link = format!("https://example.org/{} 详情", "a".repeat(92));
    draw("\x1b[?2026h\x1b[?25l\x1b[2J\x1b[H");
    if width == 200 {
        // 宽屏的额外历史不能推到客户端。列表的英文单词需要空格，网址内部则没有空格。
        draw(&format!(
            "\x1b[2;1H    09:40 you │ 宽屏旧消息\x1b[177;1H    09:41 dot │ {numbered} next\x1b[182;1H    09:42 dot │ {url}{tail}"
        ));
    } else {
        draw(&format!(
            "\x1b[176;1H    09:41 dot │ {numbered}\x1b[177;1H              │    next\x1b[182;1H    09:42 dot │ {url}\x1b[183;1H              │ {tail}"
        ));
    }
    if split {
        // 故意晚于一次主机采样才画出余下的消息和输入框。不能把半帧当作已恢复。
        thread::sleep(Duration::from_millis(180));
    }
    assert_eq!(columns(), width);
    // 普通正文恰好占满 120 列时，首屏只能按自动折行处理。宽屏仍换行才有
    // 证据修正它，让测试能区分真正的重排复核和仅仅修改了首次拼接规则。
    draw(&format!(
        "\x1b[178;1H              │\x1b[179;1H              │ {}\x1b[180;1H              │ 新段落",
        "x".repeat(120)
    ));
    // 这两行在宽屏上仍然分开，说明标题和链接之间是手动换行。
    draw(&format!(
        "\x1b[184;1H    09:43 dot │ 下载链接：\x1b[185;1H              │ {link}"
    ));
    empty_composer();
    draw("\x1b[?25h\x1b[?2026l");
}

fn main() {
    shared::enter_room();
    assert_eq!(columns(), 140);
    // 在调宽前就开始监听输入。只等恢复后再读会漏掉提前写入管道的粘贴或回车。
    let (sender, first_byte) = mpsc::channel();
    thread::spawn(move || {
        let mut byte = [0];
        io::stdin().read_exact(&mut byte).unwrap();
        sender.send((columns(), byte[0])).unwrap();
    });
    redraw(140, false);
    wait_resize(140, 200);
    redraw(200, true);
    wait_resize(200, 140);
    redraw(140, true);

    // 相同的可见历史不应反复调宽。恢复后追加短回复不能让已复核的文本回退。
    for _ in 0..90 {
        assert_eq!(columns(), 140);
        assert!(matches!(
            first_byte.try_recv(),
            Err(mpsc::TryRecvError::Empty)
        ));
        thread::sleep(Duration::from_millis(10));
    }
    draw("\x1b[186;1H    09:44 dot │ 新回复");
    empty_composer();

    // 检查首次协商的括号粘贴仍有效，且只在原宽度下提交一次。
    assert_eq!(first_byte.recv().unwrap(), (140, 0x1b));
    expect_input(b"[200~123\x1b[201~");
    assert_eq!(columns(), 140);
    draw("\x1b[192;1H\x1b[2K  Dot · idle · ctrl+/ to switch · ctrl+c to close\x1b[189;1H\x1b[2K» 123");
    expect_input(b"\r");
    assert_eq!(columns(), 140);
    draw("\x1b[187;1H    09:45 you │ 123");
    empty_composer();
    assert_eq!(io::stdin().read(&mut [0]).unwrap_or(0), 0);
}
