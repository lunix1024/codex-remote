//! Windows GUI 现场验收：关闭/最小化到托盘后，服务仍然在线，双击恢复原窗口。
//! 由调用者明确提供窗口句柄、进程 ID、HTTP 端口和 EXE 路径，不依赖个人安装目录。
//! 不结束进程、不读取配置口令、不发送模型任务；每次操作前核对窗口所属进程。

use std::{
    ffi::c_void,
    io::{Read, Write},
    net::TcpStream,
    path::Path,
    ptr::null,
    time::{Duration, Instant},
};

type Hwnd = *mut c_void;

#[link(name = "user32")]
extern "system" {
    fn GetWindowThreadProcessId(hwnd: Hwnd, pid: *mut u32) -> u32;
    fn IsWindow(hwnd: Hwnd) -> i32;
    fn IsWindowVisible(hwnd: Hwnd) -> i32;
    fn SendMessageTimeoutW(
        hwnd: Hwnd,
        message: u32,
        wparam: usize,
        lparam: isize,
        flags: u32,
        timeout: u32,
        result: *mut usize,
    ) -> isize;
}

#[link(name = "shell32")]
extern "system" {
    fn ShellExecuteW(
        hwnd: Hwnd,
        verb: *const u16,
        file: *const u16,
        args: *const u16,
        directory: *const u16,
        show: i32,
    ) -> Hwnd;
}

fn wide(value: &str) -> Vec<u16> {
    value.encode_utf16().chain(Some(0)).collect()
}

fn window_matches(hwnd: Hwnd, expected_pid: u32) -> bool {
    // 句柄可能因进程退出而失效，不能只靠最初取得的窗口信息继续发送消息。
    unsafe {
        let mut pid = 0;
        GetWindowThreadProcessId(hwnd, &mut pid);
        IsWindow(hwnd) != 0 && pid == expected_pid
    }
}

fn wait_visibility(hwnd: Hwnd, expected_pid: u32, visible: bool) {
    let deadline = Instant::now() + Duration::from_secs(5);
    loop {
        assert!(
            window_matches(hwnd, expected_pid),
            "托盘宿主窗口被销毁或进程发生变化"
        );
        if unsafe { IsWindowVisible(hwnd) != 0 } == visible {
            return;
        }
        assert!(Instant::now() < deadline, "窗口可见状态未按预期变化");
        std::thread::sleep(Duration::from_millis(20));
    }
}

fn http_works(port: u16) {
    // 只读取本机已有会话接口的状态码，不读取或输出响应体中的连接信息。
    let address = format!("127.0.0.1:{port}").parse().expect("HTTP 地址无效");
    let mut stream =
        TcpStream::connect_timeout(&address, Duration::from_secs(1)).expect("无法连接本机主机服务");
    stream
        .set_read_timeout(Some(Duration::from_secs(1)))
        .expect("无法设置 HTTP 读取超时");
    stream
        .set_write_timeout(Some(Duration::from_secs(1)))
        .expect("无法设置 HTTP 写入超时");
    stream
        .write_all(b"GET /api/session HTTP/1.1\r\nHost: localhost\r\nConnection: close\r\n\r\n")
        .expect("无法发送 HTTP 验收请求");
    let mut status = [0u8; 12];
    stream
        .read_exact(&mut status)
        .expect("无法读取 HTTP 状态码");
    assert_eq!(&status, b"HTTP/1.1 200", "主机服务未返回正常状态");
}

fn main() {
    let args: Vec<String> = std::env::args().collect();
    if args.len() == 2 && args[1] == "--help" {
        println!("用法：verify-running-window.exe <窗口句柄> <进程ID> <HTTP端口> <EXE完整路径>");
        return;
    }
    if args.len() != 5 {
        eprintln!("需要 4 个参数；使用 --help 查看用法。参数不完整时不会操作窗口。");
        std::process::exit(2);
    }
    let hwnd = args[1].parse::<usize>().expect("窗口句柄必须是十进制整数") as Hwnd;
    let pid = args[2].parse::<u32>().expect("进程 ID 必须是整数");
    let port = args[3].parse::<u16>().expect("HTTP 端口必须是 1 至 65535");
    assert!(pid != 0 && port != 0, "进程 ID 和 HTTP 端口不能为 0");
    assert!(Path::new(&args[4]).is_file(), "EXE 路径不存在");
    let exe = wide(&args[4]);
    let verb = wide("open");

    // 先确认窗口可见、服务正常，避免把既有连接故障误判为托盘功能回归。
    assert!(window_matches(hwnd, pid), "目标窗口不属于指定的主机进程");
    wait_visibility(hwnd, pid, true);
    http_works(port);
    for (name, command) in [("关闭按钮", 0xF060usize), ("最小化按钮", 0xF020usize)] {
        assert!(window_matches(hwnd, pid), "目标窗口不属于已核验的主机进程");
        // WM_SYSCOMMAND 模拟系统按钮，SMTO_ABORTIFHUNG 防止验收工具被挂起窗口卡住。
        unsafe {
            let mut result = 0;
            assert_ne!(
                SendMessageTimeoutW(hwnd, 0x0112, command, 0, 2, 1000, &mut result),
                0,
                "目标窗口未响应"
            );
        }
        wait_visibility(hwnd, pid, false);
        http_works(port);
        // 与双击相同的 Shell 打开方式；成功后仍需确认原窗口、原 PID 恢复可见。
        unsafe {
            assert!(
                ShellExecuteW(
                    std::ptr::null_mut(),
                    verb.as_ptr(),
                    exe.as_ptr(),
                    null(),
                    null(),
                    1
                ) as isize
                    > 32,
                "双击方式启动失败"
            );
        }
        wait_visibility(hwnd, pid, true);
        http_works(port);
        println!("{name} → 收起到托盘 → 服务保持在线 → 双击恢复原窗口：通过（PID {pid} 未变化）");
    }
}
