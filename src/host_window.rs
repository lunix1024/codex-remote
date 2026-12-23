//! Windows 主机控制窗口。网络与桌面准备在后台线程执行，UI 线程只操作原生控件。
//! 托盘、登录自启动及窗口资源均属于当前用户；停止服务只断开远程连接。

#[path = "host_address.rs"]
mod address;
#[path = "host_attachments.rs"]
mod attachments;
#[path = "host_connection.rs"]
mod connection;
#[path = "host_dot.rs"]
mod dot;
#[path = "host_form.rs"]
mod form;
#[path = "host_icons.rs"]
mod icons;
#[path = "host_theme.rs"]
mod theme;
#[path = "host_visual.rs"]
mod visual;

use super::{host_links::preferred_link_index, run_host_worker, HostUi, InitialState};
use codex_remote::{
    desktop::RestartPrompt,
    error::{AppError, Result},
    platform::wide,
    uploads::{UploadManager, UploadStatus},
};
use std::{
    cell::Cell,
    path::{Path, PathBuf},
    ptr::{null, null_mut},
    sync::mpsc,
};
use windows_sys::Win32::{
    Foundation::*,
    Graphics::Gdi::*,
    System::{
        Console::{SetStdHandle, STD_ERROR_HANDLE, STD_OUTPUT_HANDLE},
        LibraryLoader::GetModuleHandleW,
        Registry::*,
        SystemServices::SS_OWNERDRAW,
        Threading::CreateMutexW,
    },
    UI::{
        Controls::*,
        HiDpi::*,
        Input::KeyboardAndMouse::{EnableWindow, SetFocus, VK_ESCAPE, VK_LEFT, VK_RETURN},
        Shell::*,
        WindowsAndMessaging::*,
    },
};

const TRAY_MESSAGE: u32 = WM_APP + 1;
const SHOW_MESSAGE: u32 = WM_APP + 2;
const LAYOUT_MESSAGE: u32 = WM_APP + 3;
const HIDE_MESSAGE: u32 = WM_APP + 4;
const START: usize = 101;
const STOP: usize = 102;
const COPY: usize = 103;
const HIDE: usize = 104;
const RECOVERY: usize = 151;
const RECOVERY_LABEL: &str = "允许远程修复 Codex";
const RECOVERY_FILE: &str = "remote-recovery";

/// 两种权限使用独立记录。仅完整匹配授权内容才能启用，读取异常按关闭处理。
fn restore_recovery(directory: &Path) -> bool {
    let mut bytes = [0; 6];
    let mut input = match std::fs::File::open(directory.join(RECOVERY_FILE)) {
        Ok(file) => file,
        Err(_) => return false,
    };
    use std::io::Read;
    input.read_exact(&mut bytes[..5]).is_ok()
        && &bytes[..5] == b"v1:on"
        && matches!(input.read(&mut bytes[5..]), Ok(0))
}

fn save_access(directory: &Path, name: &str, record: &[u8]) -> std::io::Result<()> {
    use std::io::{self, Write};
    // 写在用户设置目录内的私有临时文件中，完整写入并落盘后再替换旧记录。
    // 不在权限文件中保存连接口令、账号或对话内容。
    // tempfile 最后会直接调用 MoveFileExW，使用 Windows 扩展路径兼容长用户目录。
    let directory = directory.canonicalize()?;
    let mut file = tempfile::NamedTempFile::new_in(&directory)?;
    codex_remote::platform::private_directory(file.path()).map_err(io::Error::other)?;
    file.write_all(record)?;
    file.as_file().sync_all()?;
    file.persist(directory.join(name))?;
    Ok(())
}

const AUTOSTART: usize = 105;
const CONFIG: usize = 106;
const LINKS: usize = 107;
const QUIT: usize = 108;
const HOME: usize = 109;
const SETTINGS: usize = 110;
const BACK: usize = 112;
const QR: usize = 113;
const REPAIR: usize = 114;
const CONFIRM_REPAIR: usize = 115;
const CANCEL_REPAIR: usize = 116;
const CONNECTION_SETTINGS: usize = 117;
const QR_TOGGLE: usize = 118;
const QR_ZOOM: usize = 119;
// 窗口按钮和主题切换复用 WM_COMMAND，键盘与鼠标走同一条操作路径。
const FOLLOW: usize = 132;
const LIGHT: usize = 133;
const DARK: usize = 134;
const MINIMIZE: usize = 135;
const MAXIMIZE: usize = 136;
const CLOSE: usize = 137;
const ACCEPT: usize = 138;
const DISMISS: usize = 139;
const DETAILS: usize = 140;
const RUN_KEY: &str = r"Software\Microsoft\Windows\CurrentVersion\Run";
const RUN_VALUE: &str = "CodexRemote";

thread_local! { static IN_CALLBACK: Cell<bool> = const { Cell::new(false) }; }

/// Win32 的 SendMessage、模态窗口和窗口尺寸调整均可能同步重入窗口过程。
/// 重入时交给系统默认处理；尺寸变更延后处理，避免同时借用同一份 Rust 状态。
struct CallbackGuard;
impl Drop for CallbackGuard {
    fn drop(&mut self) {
        IN_CALLBACK.with(|busy| busy.set(false));
    }
}

/// 消息不携带窗口指针。所有 UI 状态都由消息循环线程持有，后台仅发送业务数据。
enum Event {
    Endpoint(String, u16),
    Uploads(UploadManager),
    SettingsSaved(
        std::result::Result<super::host_settings::Document, super::host_settings::Failure>,
    ),
    Ready(Vec<String>),
    // 一并传回本轮服务的停止信号，用来识别停止或换代后才被窗口读取的旧提示。
    AccountNotice(&'static str, tokio::sync::watch::Receiver<bool>),
    ExitWait(bool, tokio::sync::watch::Receiver<bool>),
    UpdateAvailable,
    Finished(Result<()>),
    Confirm {
        reason: String,
        reply: mpsc::SyncSender<bool>,
    },
}

struct Window {
    hwnd: HWND,
    events: mpsc::Receiver<Event>,
    sender: mpsc::Sender<Event>,
    stop: Option<tokio::sync::watch::Sender<bool>>,
    worker: Option<std::thread::JoinHandle<()>>,
    addresses: Vec<String>,
    account_notice: Option<&'static str>,
    address: address::State,
    closing: bool,
    stopping: bool,
    connection: connection::State,
    tray_added: bool,
    taskbar_created: u32,
    dpi: u32,
    font: HFONT,
    title_font: HFONT,
    heading_font: HFONT,
    icon: HICON,
    small_icon: HICON,
    status: HWND,
    detail: HWND,
    combo: HWND,
    link: HWND,
    start: HWND,
    stop_button: HWND,
    copy: HWND,
    autostart: HWND,
    notice: HWND,
    visual: visual::VisualState,
    dot: dot::Access,
    form: form::Editor,
    uploads: Option<UploadManager>,
    upload_status: UploadStatus,
}

/// 主入口已确定设置目录和首次启动状态。创建窗口时必须使用同一目录，
/// 否则手动重启和表单保存可能操作不同的主机设置。
pub fn run(directory: PathBuf, tray: bool, initial: InitialState) -> Result<()> {
    // 状态与错误均在窗口展示。断开继承的日志管道，防止启动器退出后后台输出触发断管道，
    // 也不把带口令的连接链接交给启动器。内部协议适配器不经过这个图形窗口入口。
    unsafe {
        SetStdHandle(STD_OUTPUT_HANDLE, null_mut());
        SetStdHandle(STD_ERROR_HANDLE, null_mut());
    }
    run_initialized(directory, tray, |window| unsafe {
        window.apply_initial_state(initial)
    })
}

/// 初始化回调也用于隔离的原生窗口验收：注入假链接，不连接真实桌面或读取个人会话。
fn run_initialized(
    directory: PathBuf,
    tray: bool,
    initialize: impl FnOnce(&mut Window),
) -> Result<()> {
    unsafe {
        SetProcessDpiAwarenessContext(DPI_AWARENESS_CONTEXT_PER_MONITOR_AWARE_V2);
        // 与启动器和父进程分开分组，防止任务栏沿用终端或 Codex 本体的图标身份。
        let app_id = if cfg!(test) {
            "CodexRemote.Host.Tests"
        } else {
            "CodexRemote.Host"
        };
        SetCurrentProcessExplicitAppUserModelID(wide(app_id).as_ptr());
        let exe = std::env::current_exe()?;
        // 同一份 EXE 的二次启动唤回现有窗口，避免重复服务及多个托盘图标。
        use sha2::{Digest, Sha256};
        let identity = format!(
            "{:x}",
            Sha256::digest(exe.to_string_lossy().to_lowercase().as_bytes())
        );
        let class_name = wide(format!("CodexRemoteHost-{identity}"));
        let mutex = CreateMutexW(
            null(),
            0,
            wide(format!(r"Local\CodexRemoteHost-{identity}")).as_ptr(),
        );
        if mutex.is_null() {
            return Err(AppError::internal("无法创建窗口启动锁。"));
        }
        if GetLastError() == ERROR_ALREADY_EXISTS {
            let existing = FindWindowW(class_name.as_ptr(), null());
            CloseHandle(mutex);
            if !tray {
                if existing.is_null() {
                    return Err(AppError::internal("主机仍在后台运行，但窗口不可用。请先退出旧版主机进程后再启动；这不会停止 Codex 桌面任务。"));
                }
                // 新启动的进程继承了用户激活权限，把它交给原窗口以便可靠地回到前台。
                let mut owner = 0;
                GetWindowThreadProcessId(existing, &mut owner);
                if owner != 0 {
                    AllowSetForegroundWindow(owner);
                }
                if PostMessageW(existing, SHOW_MESSAGE, 0, 0) == 0 {
                    return Err(AppError::internal(
                        "无法唤回已有主机窗口，请使用与原进程一致的用户权限启动。",
                    ));
                }
            }
            return Ok(());
        }
        let instance = GetModuleHandleW(null());
        let icon = shell_icon(48).unwrap_or_else(|| LoadIconW(null_mut(), IDI_APPLICATION));
        let class = WNDCLASSW {
            lpfnWndProc: Some(window_proc),
            hInstance: instance,
            lpszClassName: class_name.as_ptr(),
            hCursor: LoadCursorW(null_mut(), IDC_ARROW),
            hIcon: icon,
            hbrBackground: null_mut(),
            ..std::mem::zeroed()
        };
        if RegisterClassW(&class) == 0 {
            CloseHandle(mutex);
            return Err(AppError::internal("无法注册主机窗口。"));
        }
        InitCommonControlsEx(&INITCOMMONCONTROLSEX {
            dwSize: std::mem::size_of::<INITCOMMONCONTROLSEX>() as u32,
            dwICC: ICC_STANDARD_CLASSES,
        });
        let (sender, events) = mpsc::channel();
        let mut state = Box::new(Window {
            hwnd: null_mut(),
            events,
            sender,
            stop: None,
            worker: None,
            addresses: Vec::new(),
            account_notice: None,
            address: address::State::default(),
            closing: false,
            stopping: false,
            connection: connection::State::default(),
            tray_added: false,
            taskbar_created: RegisterWindowMessageW(wide("TaskbarCreated").as_ptr()),
            dpi: 96,
            font: null_mut(),
            title_font: null_mut(),
            heading_font: null_mut(),
            icon,
            small_icon: null_mut(),
            status: null_mut(),
            detail: null_mut(),
            combo: null_mut(),
            link: null_mut(),
            start: null_mut(),
            stop_button: null_mut(),
            copy: null_mut(),
            autostart: null_mut(),
            notice: null_mut(),
            visual: visual::VisualState::default(),
            // 确认是唯一实例后、窗口与服务线程创建前，先恢复当前用户的 Dot 授权。
            // 托盘启动同样经过这里，单纯唤回已有窗口则不会重新读取或改变权限。
            dot: dot::Access::restore(&directory),
            form: form::Editor::new(directory),
            uploads: None,
            upload_status: UploadStatus::default(),
        });
        let hwnd = CreateWindowExW(
            WS_EX_CONTROLPARENT,
            class_name.as_ptr(),
            wide("Codex Remote").as_ptr(),
            WS_OVERLAPPEDWINDOW | WS_CLIPCHILDREN,
            CW_USEDEFAULT,
            CW_USEDEFAULT,
            800,
            780,
            null_mut(),
            null_mut(),
            instance,
            (&mut *state as *mut Window).cast(),
        );
        if hwnd.is_null() {
            CloseHandle(mutex);
            return Err(AppError::internal("无法创建主机窗口。"));
        }
        state.add_tray();
        // 托盘添加失败时保留可见窗口，确保用户始终有入口能够退出程序。
        if !tray || !state.tray_added {
            ShowWindow(hwnd, SW_SHOW);
        }
        {
            IN_CALLBACK.with(|busy| busy.set(true));
            let _guard = CallbackGuard;
            initialize(&mut state);
        }
        let mut message: MSG = std::mem::zeroed();
        while GetMessageW(&mut message, null_mut(), 0, 0) > 0 {
            if translate_navigation(hwnd, state.combo, &message) {
                continue;
            }
            if IsDialogMessageW(hwnd, &message) == 0 {
                TranslateMessage(&message);
                DispatchMessageW(&message);
            }
        }
        // 意外 WM_QUIT / 窗口销毁也必须停止主机，否则 join 会永久等待服务线程，
        // 留下仍占端口、仍持单实例锁，却没有窗口和托盘的不可恢复进程。
        if let Some(stop) = state.stop.take() {
            let _ = stop.send(true);
        }
        state.connection.cancel_pending();
        // 丢弃尚未处理的确认请求，同时让后续请求发送失败，避免后台等待已消失的 UI。
        let (_, disconnected) = mpsc::channel();
        drop(std::mem::replace(&mut state.events, disconnected));
        if IsWindow(hwnd) != 0 {
            DestroyWindow(hwnd);
        }
        if let Some(worker) = state.worker.take() {
            let _ = worker.join();
        }
        // 即使消息循环意外结束，也等待正在进行的原子保存，避免留下半写入配置。
        if let Some(worker) = state.form.save_worker.take() {
            let _ = worker.join();
        }
        for font in [state.font, state.title_font, state.heading_font] {
            if !font.is_null() {
                DeleteObject(font);
            }
        }
        for icon in [state.icon, state.small_icon] {
            if !icon.is_null() && icon != LoadIconW(null_mut(), IDI_APPLICATION) {
                DestroyIcon(icon);
            }
        }
        UnregisterClassW(class_name.as_ptr(), instance);
        CloseHandle(mutex);
    }
    Ok(())
}

impl Window {
    /// 显式给窗口和窗口类设置两档图标，任务栏与标题栏均使用当前 DPI 的原生尺寸。
    /// 句柄一直保留到窗口退出；跨屏幕更换时先切换全部引用，再释放旧图标。
    unsafe fn refresh_shell_icons(&mut self) {
        let large_size = GetSystemMetricsForDpi(SM_CXICON, self.dpi).max(16) as u32;
        let small_size = GetSystemMetricsForDpi(SM_CXSMICON, self.dpi).max(16) as u32;
        let large = shell_icon(large_size).unwrap_or(self.icon);
        let small = shell_icon(small_size).unwrap_or(null_mut());
        let previous_large = std::mem::replace(&mut self.icon, large);
        let previous_small = std::mem::replace(&mut self.small_icon, small);
        SetClassLongPtrW(self.hwnd, GCLP_HICON, large as isize);
        SetClassLongPtrW(self.hwnd, GCLP_HICONSM, small as isize);
        SendMessageW(self.hwnd, WM_SETICON, ICON_BIG as usize, large as isize);
        SendMessageW(self.hwnd, WM_SETICON, ICON_SMALL as usize, small as isize);
        if self.tray_added {
            let mut data = self.tray_data();
            data.uFlags = NIF_ICON;
            Shell_NotifyIconW(NIM_MODIFY, &data);
        }
        for previous in [previous_large, previous_small] {
            if !previous.is_null()
                && previous != large
                && previous != small
                && previous != LoadIconW(null_mut(), IDI_APPLICATION)
            {
                DestroyIcon(previous);
            }
        }
    }
    fn px(&self, value: i32) -> i32 {
        ((value as i64 * self.dpi as i64) / 96) as i32
    }

    /// 原生控件自带键盘焦点和可访问名称；统一字体和间距，避免自行绘制交互控件。
    unsafe fn control(&self, class: &str, text: &str, style: u32, id: usize) -> HWND {
        let hwnd = CreateWindowExW(
            0,
            wide(class).as_ptr(),
            wide(text).as_ptr(),
            WS_CHILD | WS_VISIBLE | style,
            0,
            0,
            0,
            0,
            self.hwnd,
            id as HMENU,
            GetModuleHandleW(null()),
            null(),
        );
        SendMessageW(hwnd, WM_SETFONT, self.font as usize, 1);
        hwnd
    }

    /// 视觉层只管理控件、布局和绘制，主机服务仍由原生命周期负责。
    unsafe fn initialize(&mut self) {
        visual::initialize(self);
    }

    unsafe fn layout(&self) {
        visual::layout(self);
    }

    /// 更新提示不影响扫码。其余阶段即使还保留旧链接，也不能通过滞后的按钮消息操作二维码。
    fn connection_ready(&self) -> bool {
        !self.stopping
            && !self.addresses.is_empty()
            && matches!(
                self.connection.phase,
                connection::Phase::Ready | connection::Phase::UpdateAvailable
            )
    }

    /// 初始化与用户之后点击“启动服务”是两件事。只有允许自动启动时才创建后台线程。
    /// 另外两个状态复用运行时的停止、故障渲染，同步按钮、托盘提示并保留手动操作入口。
    unsafe fn apply_initial_state(&mut self, initial: InitialState) {
        match initial {
            InitialState::Start => self.begin(),
            InitialState::Stopped => connection::stopped(self),
            InitialState::Error(message) => {
                // 首次错误来自设置加载或迁移。在故障页保留具体原因，同时打开可操作的
                // 连接配置，避免用户反复点击重试却总是读取同一份无法导入的旧设置。
                connection::failed(self, &message);
                form::load(self, false);
            }
        }
    }

    unsafe fn begin(&mut self) {
        if self.stop.is_some() {
            return;
        }
        // 每次启动由工作线程读取刚保存的设置，不把旧的地址、端口或口令缓存在窗口中。
        let directory = self.form.directory.clone();
        let sender = self.sender.clone();
        let restart_authorized = std::mem::take(&mut self.connection.restart_authorized);
        let (stop, shutdown) = tokio::sync::watch::channel(false);
        self.stop = Some(stop);
        self.stopping = false;
        self.clear_links();
        EnableWindow(self.start, 0);
        EnableWindow(self.stop_button, 1);
        connection::starting(self);
        self.update_tray("Codex Remote · 正在启动");
        self.worker = Some(std::thread::spawn(move || {
            let ready_sender = sender.clone();
            let confirm_sender = sender.clone();
            let notice_sender = sender.clone();
            let service = shutdown.clone();
            let wait_sender = sender.clone();
            let wait_service = shutdown.clone();
            let result = run_host_worker(
                &directory,
                HostUi {
                    shutdown,
                    ready: Box::new(move |links, manager| {
                        let _ = ready_sender.send(Event::Uploads(manager));
                        let _ = ready_sender.send(Event::Ready(links));
                    }),
                    notice: Box::new(move |message| {
                        let _ = notice_sender.send(Event::AccountNotice(message, service.clone()));
                    }),
                    exit_wait: Box::new(move |waiting| {
                        let _ = wait_sender.send(Event::ExitWait(waiting, wait_service.clone()));
                    }),
                    confirm: Box::new(move |prompt| {
                        connection::confirm_prompt(&confirm_sender, prompt, restart_authorized)
                    }),
                },
                |host, port| {
                    let _ = sender.send(Event::Endpoint(host, port));
                },
            );
            let _ = sender.send(Event::Finished(result));
        }));
    }

    unsafe fn clear_links(&mut self) {
        self.addresses.clear();
        self.account_notice = None;
        // 仅撤下本轮链接的位置，保存的根地址和用户当前选择模式跨服务重启保留。
        self.address.custom_index = None;
        // 服务停止即撤下二维码，避免用户继续扫描上一轮启动的访问口令。
        self.visual.qr = None;
        if self.visual.page == visual::Page::QrCode {
            self.visual.navigate(visual::Page::Connection);
        }
        self.visual.qr_message = "服务就绪后可查看连接二维码".into();
        self.sync_qr_controls();
        self.visual.copied_until = None;
        SetWindowTextW(self.copy, wide("复制连接链接").as_ptr());
        SendMessageW(self.combo, CB_RESETCONTENT, 0, 0);
        SetWindowTextW(self.link, wide("服务就绪后显示连接链接").as_ptr());
        EnableWindow(self.copy, 0);
        EnableWindow(self.combo, 0);
    }

    unsafe fn request_stop(&mut self) {
        self.connection.cancel_pending();
        if let Some(stop) = &self.stop {
            self.stopping = true;
            let _ = stop.send(true);
            EnableWindow(self.stop_button, 0);
            EnableWindow(self.copy, 0);
            self.clear_links();
            connection::stopping(self);
        } else if self.closing && self.form.save_worker.is_none() {
            DestroyWindow(self.hwnd);
        }
    }

    unsafe fn poll(&mut self) {
        while let Ok(event) = self.events.try_recv() {
            match event {
                Event::Endpoint(host, port) => self.form.current_endpoint = Some((host, port)),
                Event::Uploads(manager) => {
                    if !self.stopping && !self.closing {
                        self.uploads = Some(manager);
                        if self.visual.page == visual::Page::Attachments {
                            attachments::refresh(self);
                        }
                    }
                }
                Event::SettingsSaved(result) => form::saved(self, result),
                Event::UpdateAvailable => connection::offer_update(self),
                Event::Ready(addresses) if !self.stopping && !self.closing => {
                    self.addresses = addresses;
                    self.address.custom_index = None;
                    address::rebuild(self);
                    EnableWindow(self.copy, (!self.addresses.is_empty()) as i32);
                    EnableWindow(self.combo, (!self.addresses.is_empty()) as i32);
                    // 就绪状态由卡片统一更新托盘提示，避免覆盖同一轮先到的账号提示。
                    connection::ready(self);
                    form::service_ready(self);
                }
                Event::Ready(_) => {}
                Event::ExitWait(waiting, service) => {
                    // 取消、退出程序或上轮结束后，队列里的旧进度不能再显示取消按钮，
                    // 即便此时下一轮修复恰好也在等待桌面退出。
                    if self.closing || self.stopping || service.is_closed() || *service.borrow() {
                        continue;
                    }
                    connection::exit_wait(self, waiting);
                }
                Event::AccountNotice(message, service) => {
                    // 停止时信号变为 true，服务结束时窗口释放这一轮唯一的发送端。
                    // 即使下一轮已经启动，也不能沿用上轮已进入消息队列的提示。
                    if self.closing || self.stopping || service.is_closed() || *service.borrow() {
                        continue;
                    }
                    self.account_notice = (!message.is_empty()).then_some(message);
                    // 不切换页面、不唤起托盘、不更新二维码或修改可选更新的确认状态。
                    if matches!(
                        self.connection.phase,
                        connection::Phase::Ready | connection::Phase::UpdateAvailable
                    ) {
                        connection::render(self);
                    }
                }
                Event::Finished(result) => {
                    self.uploads = None;
                    self.upload_status = UploadStatus::default();
                    if self.visual.page == visual::Page::Attachments {
                        self.layout();
                    }
                    let deliberately_stopped = self.stopping;
                    self.stop = None;
                    self.form.current_endpoint = None;
                    self.stopping = false;
                    self.clear_links();
                    if let Some(worker) = self.worker.take() {
                        let _ = worker.join();
                    }
                    if self.connection.restart_requested && !self.closing {
                        self.connection.restart_requested = false;
                        self.begin();
                        continue;
                    }
                    // 等旧运行时完全退出后才重新读取配置并绑定，避免新旧线程抢占端口。
                    if self.form.restart_requested && !self.closing {
                        self.form.restart_requested = false;
                        self.begin();
                        form::sync(self);
                        continue;
                    }
                    EnableWindow(self.start, 1);
                    EnableWindow(self.stop_button, 0);
                    match if deliberately_stopped { Ok(()) } else { result } {
                        Ok(()) => {
                            form::service_failed(
                                self,
                                "服务在就绪前已停止，请点击保存并重启重试。",
                            );
                            connection::stopped(self);
                            self.update_tray("Codex Remote · 服务已停止");
                        }
                        Err(error) => {
                            form::service_failed(self, &error.message);
                            if self.visual.page != visual::Page::Configuration {
                                form::conceal(self);
                                self.visual.navigate(visual::Page::Connection);
                            }
                            self.connection.bind_error = error.code == "HOST_BIND_FAILED";
                            connection::failed(self, &error.message);
                            self.update_tray("Codex Remote · 需要处理");
                            // 托盘启动时只更新状态卡片和托盘提示，不再因为连接异常强制弹出窗口。
                        }
                    }
                    form::sync(self);
                    if self.closing && self.form.save_worker.is_none() {
                        DestroyWindow(self.hwnd);
                    }
                }
                Event::Confirm { reason, reply } => {
                    if self.stopping || self.closing {
                        let _ = reply.send(false);
                        continue;
                    }
                    if codex_remote::recovery_enabled() {
                        let _ = reply.send(false);
                    } else {
                        connection::require_restart(self, reason, reply);
                    }
                }
            }
        }
        // 确认期间保留弹窗所依据的版本号，定时清理完成后旧确认应由仓库拒绝。
        if self.visual.page != visual::Page::Confirm(attachments::CLEAR) {
            if let Some(update) = self.uploads.as_mut().and_then(UploadManager::changed) {
                self.upload_status = update;
                if self.visual.page == visual::Page::Attachments {
                    self.layout();
                }
            }
        }
        visual::refresh(self);
    }

    unsafe fn select_link(&mut self) {
        let selected = SendMessageW(self.combo, CB_GETCURSEL, 0, 0);
        // 最后一项是操作入口，不是可连接地址。先还原上一次选择，取消编辑时保持原码。
        if selected >= 0 && selected as usize == self.addresses.len() && !self.addresses.is_empty()
        {
            address::open(self);
            return;
        }
        if selected >= 0 {
            address::selected(self, selected as usize);
        }
        if let Some(address) = self.addresses.get(selected as usize) {
            // 换地址后撤掉上一条链接的复制反馈，防止用户误以为新地址已在剪贴板中。
            let was_copied = self.visual.copied_until.take().is_some();
            SetWindowTextW(self.copy, wide("复制连接链接").as_ptr());
            SetWindowTextW(self.link, wide(address).as_ptr());
            // 地址切换时先丢弃旧码，编码失败也不会误显示上一个地址的凭据。
            self.visual.qr = None;
            match codex_remote::connection_qr::ConnectionQr::new(address) {
                Ok(qr) => {
                    self.visual.qr = Some(qr);
                    self.visual.qr_message.clear();
                }
                Err(message) => self.visual.qr_message = message.into(),
            }
            self.sync_qr_controls();
            if was_copied || self.visual.page == visual::Page::Connection {
                self.layout();
            }
        }
    }

    /// 二维码生成成功后，遮罩和眼睛都可操作；显示二维码后才启用放大。
    /// 切换地址和服务重启只刷新控件可用性，不能在编码成功或失败时改变用户的显隐选择。
    unsafe fn sync_qr_controls(&self) {
        for id in [QR, QR_TOGGLE] {
            EnableWindow(
                GetDlgItem(self.hwnd, id as i32),
                self.visual.qr.is_some() as i32,
            );
        }
        EnableWindow(
            GetDlgItem(self.hwnd, QR_ZOOM as i32),
            self.visual.visible_qr().is_some() as i32,
        );
        InvalidateRect(GetDlgItem(self.hwnd, QR as i32), null(), 0);
    }

    unsafe fn show(&self) {
        ShowWindow(self.hwnd, SW_RESTORE);
        SetForegroundWindow(self.hwnd);
    }

    unsafe fn hide(&mut self) {
        form::conceal(self);
        if !self.tray_added {
            self.add_tray();
        }
        if self.tray_added {
            if IsWindowVisible(self.hwnd) != 0 {
                ShowWindow(self.hwnd, SW_HIDE);
            }
        } else {
            show_error("系统托盘当前不可用，请保留窗口，或点击“退出程序”。");
        }
    }

    unsafe fn tray_data(&self) -> NOTIFYICONDATAW {
        let mut data: NOTIFYICONDATAW = std::mem::zeroed();
        data.cbSize = std::mem::size_of::<NOTIFYICONDATAW>() as u32;
        data.hWnd = self.hwnd;
        data.uID = 1;
        data.hIcon = if self.small_icon.is_null() {
            self.icon
        } else {
            self.small_icon
        };
        data.uFlags = NIF_MESSAGE | NIF_ICON | NIF_TIP;
        data.uCallbackMessage = TRAY_MESSAGE;
        data
    }

    unsafe fn add_tray(&mut self) {
        let mut data = self.tray_data();
        copy_wide(&mut data.szTip, "Codex Remote · 主机服务");
        self.tray_added = Shell_NotifyIconW(NIM_ADD, &data) != 0;
    }

    unsafe fn update_tray(&self, tip: &str) {
        let mut data = self.tray_data();
        copy_wide(&mut data.szTip, tip);
        Shell_NotifyIconW(NIM_MODIFY, &data);
    }

    unsafe fn menu(&mut self) {
        let menu = CreatePopupMenu();
        AppendMenuW(
            menu,
            MF_STRING,
            SHOW_MESSAGE as usize,
            wide("显示主窗口").as_ptr(),
        );
        AppendMenuW(
            menu,
            MF_STRING
                | if self.stop.is_some() || self.form.busy() || self.connection.busy() {
                    MF_GRAYED
                } else {
                    0
                },
            START,
            wide("启动服务").as_ptr(),
        );
        AppendMenuW(
            menu,
            MF_STRING
                | if self.stop.is_none()
                    || self.stopping
                    || self.form.busy()
                    || self.connection.busy()
                {
                    MF_GRAYED
                } else {
                    0
                },
            STOP,
            wide("停止服务").as_ptr(),
        );
        AppendMenuW(
            menu,
            MF_STRING
                | if self.addresses.is_empty() {
                    MF_GRAYED
                } else {
                    0
                },
            COPY,
            wide("复制连接链接").as_ptr(),
        );
        AppendMenuW(menu, MF_STRING, SETTINGS, wide("偏好设置").as_ptr());
        AppendMenuW(menu, MF_SEPARATOR, 0, null());
        AppendMenuW(menu, MF_STRING, QUIT, wide("退出程序").as_ptr());
        let mut point: POINT = std::mem::zeroed();
        GetCursorPos(&mut point);
        SetForegroundWindow(self.hwnd);
        let command = TrackPopupMenu(
            menu,
            TPM_RETURNCMD | TPM_RIGHTBUTTON,
            point.x,
            point.y,
            0,
            self.hwnd,
            null(),
        );
        DestroyMenu(menu);
        if command != 0 {
            if matches!(command as usize, STOP | QUIT | SETTINGS) {
                self.show();
            }
            self.command(command as usize);
        }
        PostMessageW(self.hwnd, WM_NULL, 0, 0);
    }

    /// 需要确认的操作由独立页面承载。等待用户选择时消息循环仍可处理停止、关闭和后台事件。
    unsafe fn command(&mut self, command: usize) {
        use visual::Page;
        match command {
            CLOSE | MINIMIZE | HIDE => {
                self.hide();
                return;
            }
            MAXIMIZE => {
                let mode = if IsZoomed(self.hwnd) != 0 {
                    SW_RESTORE
                } else {
                    SW_MAXIMIZE
                };
                ShowWindow(self.hwnd, mode);
                return;
            }
            _ => {}
        }
        if let Page::Confirm(action) = self.visual.page {
            if matches!(command, DISMISS | BACK | ACCEPT) {
                self.visual.page = self.visual.return_page;
                self.layout();
                if command == ACCEPT {
                    match action {
                        form::SAVE => form::save(self, true),
                        attachments::CLEAR | attachments::WEEK..=attachments::QUARTER => {
                            attachments::apply(self, action)
                        }
                        STOP | QUIT => self.execute(action),
                        _ => {
                            // 只在用户明确放弃后重读磁盘，防止在配置冲突时覆盖外部新值。
                            form::load(self, true);
                            if action != form::RELOAD {
                                self.execute(action);
                            }
                        }
                    }
                } else {
                    SetFocus(GetDlgItem(self.hwnd, action as i32));
                }
            }
            return;
        }
        match command {
            QUIT => visual::ask(
                self,
                QUIT,
                "退出 Codex Remote？",
                "手机连接将断开，电脑上的任务会继续运行。",
                "退出程序",
            ),
            STOP if !self.form.busy() && !self.connection.busy() && self.stop.is_some() => {
                visual::ask(
                    self,
                    STOP,
                    "停止服务？",
                    "手机连接将断开，电脑上的任务会继续运行。",
                    "停止服务",
                )
            }
            BACK | HOME | SETTINGS | attachments::NAV | form::RELOAD
                if self.visual.page == Page::Configuration
                    && form::changed(self)
                    && !self.form.busy() =>
            {
                visual::ask(
                    self,
                    command,
                    "放弃未保存的更改？",
                    "当前输入会丢失，正在运行的配置不会改变。",
                    "放弃更改",
                );
            }
            _ => self.execute(command),
        }
    }

    unsafe fn execute(&mut self, command: usize) {
        match command {
            START if !self.form.busy() && !self.connection.busy() => self.begin(),
            STOP if !self.form.busy() && !self.connection.busy() => self.request_stop(),
            REPAIR | CONFIRM_REPAIR | CANCEL_REPAIR => connection::command(self, command),
            CONNECTION_SETTINGS if !self.form.busy() && !self.connection.busy() => {
                form::load(self, false)
            }
            FOLLOW | LIGHT | DARK => theme::select(self, command),
            RECOVERY
                if !self.closing
                    && self.visual.page == visual::Page::Preferences
                    && IsWindowVisible(self.hwnd) != 0 =>
            {
                let enable = !codex_remote::recovery_enabled();
                // 撤权先行。新增授权必须等落盘成功，以免界面与实际权限不一致。
                if !enable {
                    codex_remote::set_recovery_enabled(false);
                }
                let record: &[u8] = if enable { b"v1:on" } else { b"v1:off" };
                if save_access(&self.form.directory, RECOVERY_FILE, record).is_ok() {
                    codex_remote::set_recovery_enabled(enable);
                    if enable {
                        // 本机尚未确认重启时改为远程诊断。释放本地等待不代表授权重启。
                        self.connection.cancel_pending();
                    }
                } else {
                    show_error(if enable {
                        "未能保存远程修复设置，未开启权限。"
                    } else {
                        "本次已关闭远程修复，保存失败，下次启动时请重新检查。"
                    });
                }
                visual::set_switch(
                    GetDlgItem(self.hwnd, RECOVERY as i32),
                    RECOVERY_LABEL,
                    codex_remote::recovery_enabled(),
                );
            }
            dot::VIEW | dot::SEND => dot::command(self, command),
            attachments::NAV if !self.form.busy() && !self.connection.busy() => {
                form::conceal(self);
                self.visual.navigate(visual::Page::Attachments);
                attachments::refresh(self);
            }
            attachments::REFRESH..=attachments::QUARTER
                if self.visual.page == visual::Page::Attachments =>
            {
                attachments::command(self, command)
            }
            DETAILS if self.connection.fault() => {
                self.visual.navigate(visual::Page::Details);
                self.layout();
            }
            address::OPEN => address::open(self),
            address::SAVE => address::apply(self),
            address::CANCEL if self.visual.page == visual::Page::CustomAddress => {
                address::back(self)
            }
            // 收起到托盘后页面仍是连接首页。忽略滞后的按钮消息，避免恢复窗口时意外露出二维码。
            QR_TOGGLE | QR_ZOOM | QR
                if IsWindowVisible(self.hwnd) != 0 && self.connection_ready() =>
            {
                if !self.visual.activate_qr(command) {
                    return;
                }
                self.sync_qr_controls();
                self.layout();
                // 独立的放大按钮在大图页已经隐藏，把焦点交给可点击返回的二维码。
                if command == QR_ZOOM {
                    SetFocus(GetDlgItem(self.hwnd, QR as i32));
                }
            }
            COPY if !self.addresses.is_empty() && !self.stopping => {
                // 由标准编辑框处理 Unicode 剪贴板所有权，完整复制选中地址，不经 shell。
                SendMessageW(self.link, EM_SETSEL, 0, -1);
                SendMessageW(self.link, WM_COPY, 0, 0);
                SetWindowTextW(self.notice, wide("已复制，去手机 App 粘贴即可。").as_ptr());
                self.visual.copied_until =
                    Some(std::time::Instant::now() + std::time::Duration::from_secs(3));
                SetWindowTextW(self.copy, wide("已复制链接").as_ptr());
                self.layout();
            }
            AUTOSTART => {
                let enabled = !self.visual.autorun;
                if let Err(error) = set_autostart(enabled) {
                    show_error(&error.to_string());
                } else {
                    visual::set_autorun(self, enabled);
                }
            }
            HOME | SETTINGS => {
                form::conceal(self);
                self.visual.navigate(if command == HOME {
                    visual::Page::Connection
                } else {
                    visual::Page::Preferences
                });
                self.layout();
            }
            BACK => {
                if self.visual.page == visual::Page::CustomAddress {
                    address::back(self);
                    return;
                }
                if self.visual.page == visual::Page::Connection
                    && matches!(
                        self.connection.phase,
                        connection::Phase::ConfirmRestart | connection::Phase::WaitingForExit
                    )
                {
                    connection::command(self, CANCEL_REPAIR);
                    return;
                }
                if matches!(
                    self.visual.page,
                    visual::Page::Details | visual::Page::Preferences
                ) {
                    self.visual.navigate(visual::Page::Connection);
                    self.layout();
                    return;
                }
                if self.visual.page == visual::Page::QrCode {
                    self.visual.navigate(visual::Page::Connection);
                    self.layout();
                    SetFocus(GetDlgItem(self.hwnd, QR as i32));
                    return;
                }
                if self.visual.page == visual::Page::Attachments {
                    self.visual.navigate(visual::Page::Preferences);
                    self.layout();
                    SetFocus(GetDlgItem(self.hwnd, attachments::NAV as i32));
                    return;
                }
                if self.visual.page != visual::Page::Configuration {
                    return;
                }
                form::conceal(self);
                self.visual.navigate(visual::Page::Preferences);
                self.layout();
                // 返回后把键盘焦点交还给相应入口，避免焦点落在已隐藏的输入框上。
                SetFocus(GetDlgItem(self.hwnd, CONFIG as i32));
            }
            CONFIG if self.visual.page != visual::Page::Configuration => form::load(self, false),
            form::REVEAL | form::SAVE | form::RELOAD if !self.connection.busy() => {
                form::command(self, command)
            }
            QUIT => {
                self.closing = true;
                self.connection.restart_requested = false;
                self.connection.restart_authorized = false;
                self.form.restart_requested = false;
                self.request_stop();
            }
            value if value == SHOW_MESSAGE as usize => self.show(),
            _ => {}
        }
    }
}

/// 在 IsDialogMessage 吞掉 Esc 之前转换为同一个返回命令，键盘与点击采用相同路径。
/// 使用 PostMessage 避免在消息循环持有状态时同步重入；下拉框展开时先让 Esc 关闭列表。
unsafe fn translate_navigation(hwnd: HWND, combo: HWND, message: &MSG) -> bool {
    if message.hwnd != hwnd && IsChild(hwnd, message.hwnd) == 0 {
        return false;
    }
    // 单行地址框的回车等同于“保存并使用”，仍走异步命令避免重入窗口状态。
    let address_input = GetDlgItem(hwnd, address::INPUT as i32);
    if message.message == WM_KEYDOWN
        && message.wParam == VK_RETURN as usize
        && message.hwnd == address_input
        && IsWindowVisible(address_input) != 0
    {
        return PostMessageW(hwnd, WM_COMMAND, address::SAVE, 0) != 0;
    }
    let escape = message.message == WM_KEYDOWN && message.wParam == VK_ESCAPE as usize;
    let alt_left = message.message == WM_SYSKEYDOWN
        && message.wParam == VK_LEFT as usize
        && message.lParam & (1 << 29) != 0;
    if !(escape || alt_left) || (escape && SendMessageW(combo, CB_GETDROPPEDSTATE, 0, 0) != 0) {
        return false;
    }
    PostMessageW(hwnd, WM_COMMAND, BACK, 0) != 0
}

/// 窗口状态由 run 中的 Box 保持地址稳定，直到消息循环结束才释放。
/// 回调不访问全局可变状态；WM_NCCREATE 安装指针，其余消息在 UI 线程顺序处理。
unsafe extern "system" fn window_proc(
    hwnd: HWND,
    message: u32,
    wparam: WPARAM,
    lparam: LPARAM,
) -> LRESULT {
    // 保留原生可调整边框和系统菜单，让像素插画延伸到标题栏。最大化时扣除系统隐藏的边框，
    // 防止顶栏越过工作区。拖动和边缘缩放仍由系统处理，包括多屏幕负坐标。
    if message == WM_NCCALCSIZE && wparam != 0 {
        if IsZoomed(hwnd) != 0 {
            let bounds = &mut *(lparam as *mut RECT);
            let dpi = GetDpiForWindow(hwnd);
            let frame = GetSystemMetricsForDpi(SM_CXSIZEFRAME, dpi)
                + GetSystemMetricsForDpi(SM_CXPADDEDBORDER, dpi);
            InflateRect(bounds, -frame, -frame);
        }
        return 0;
    }
    if message == WM_NCHITTEST {
        return visual::hit_test(hwnd, lparam);
    }
    // 系统关闭按钮先发送 SC_CLOSE，DefWindowProc 会同步重入 WM_CLOSE。
    // 必须在重入保护之前拦截，异步转为“收起到托盘”；不能让保护分支调用默认关闭，
    // 否则 HWND 和托盘会被销毁，而消息循环退出后又卡在后台服务的 join 上。
    let system_command = wparam as u32 & 0xfff0;
    if message == WM_CLOSE
        || (message == WM_SYSCOMMAND && matches!(system_command, SC_CLOSE | SC_MINIMIZE))
        || (message == WM_SIZE && wparam == SIZE_MINIMIZED as usize)
    {
        PostMessageW(hwnd, HIDE_MESSAGE, 0, 0);
        return 0;
    }
    if message == WM_DRAWITEM && lparam != 0 {
        if visual::draw_item(&*(lparam as *const DRAWITEMSTRUCT)) {
            return 1;
        }
    }
    if message == WM_ERASEBKGND {
        return 1;
    }
    if message == WM_CTLCOLORSTATIC || message == WM_CTLCOLOREDIT || message == WM_CTLCOLORLISTBOX {
        return visual::edit_color(hwnd, wparam as HDC);
    }
    if message == WM_DESTROY {
        // DestroyWindow 常从已借用状态的方法中同步触发；清理仅使用 HWND，不重借状态。
        KillTimer(hwnd, 1);
        visual::destroy(hwnd);
        let mut data: NOTIFYICONDATAW = std::mem::zeroed();
        data.cbSize = std::mem::size_of::<NOTIFYICONDATAW>() as u32;
        data.hWnd = hwnd;
        data.uID = 1;
        Shell_NotifyIconW(NIM_DELETE, &data);
        PostQuitMessage(0);
        return 0;
    }
    if IN_CALLBACK.with(|busy| busy.replace(true)) {
        // 只给隔离窗口测试报告“尚未派发”。跨线程 SendMessage 可能在重绘或计时器
        // 回调中同步进入这里。此时没有处理命令，不能把默认返回值当成已经切页。
        #[cfg(test)]
        if message == WM_COMMAND && lparam == 0 {
            return -1;
        }
        if message == WM_SIZE {
            PostMessageW(hwnd, LAYOUT_MESSAGE, 0, 0);
        }
        return DefWindowProcW(hwnd, message, wparam, lparam);
    }
    let _guard = CallbackGuard;
    if message == WM_NCCREATE {
        let create = &*(lparam as *const CREATESTRUCTW);
        let state = create.lpCreateParams as *mut Window;
        (*state).hwnd = hwnd;
        SetWindowLongPtrW(hwnd, GWLP_USERDATA, state as isize);
    }
    let pointer = GetWindowLongPtrW(hwnd, GWLP_USERDATA) as *mut Window;
    if !pointer.is_null() {
        // 使用原始指针在每个分支创建短期借用，避免跨 DefWindowProcW 的重入持有引用。
        match message {
            WM_CREATE => {
                (*pointer).initialize();
                return 0;
            }
            WM_SIZE | LAYOUT_MESSAGE => {
                (*pointer).layout();
                return 0;
            }
            WM_GETMINMAXINFO => {
                let info = &mut *(lparam as *mut MINMAXINFO);
                info.ptMinTrackSize = POINT {
                    x: (*pointer).px(740),
                    y: (*pointer).px(538),
                };
                return 0;
            }
            WM_DPICHANGED => {
                let state = &mut *pointer;
                state.dpi = (wparam & 0xffff) as u32;
                visual::resize_resources(state);
                state.refresh_shell_icons();
                let rect = &*(lparam as *const RECT);
                SetWindowPos(
                    hwnd,
                    null_mut(),
                    rect.left,
                    rect.top,
                    rect.right - rect.left,
                    rect.bottom - rect.top,
                    SWP_NOZORDER,
                );
                state.layout();
                return 0;
            }
            WM_SETTINGCHANGE | WM_THEMECHANGED => {
                theme::system_changed(&mut *pointer);
            }
            WM_PAINT => {
                let mut paint: PAINTSTRUCT = std::mem::zeroed();
                let dc = BeginPaint(hwnd, &mut paint);
                visual::paint(&*pointer, dc);
                EndPaint(hwnd, &paint);
                return 0;
            }
            WM_PRINTCLIENT => {
                visual::paint(&*pointer, wparam as HDC);
                return 0;
            }
            WM_TIMER => {
                (*pointer).poll();
                return 0;
            }
            WM_COMMAND => {
                let id = wparam & 0xffff;
                let notification = wparam >> 16;
                // 自绘按钮还可能发出双击通知。只处理实际点击，避免刚闭眼又响应第二条通知。
                if matches!(
                    id,
                    QR_TOGGLE | QR_ZOOM | QR | dot::VIEW | dot::SEND | RECOVERY
                ) && notification != BN_CLICKED as usize
                {
                    return 0;
                }
                if matches!(id, form::HOST | form::PORT | form::PASSWORD) {
                    form::input_changed(&mut *pointer, id, notification);
                } else if id == address::INPUT {
                    address::input_changed(&mut *pointer, notification);
                } else if id == LINKS && notification == CBN_SELCHANGE as usize {
                    (*pointer).select_link();
                } else {
                    (*pointer).command(id);
                }
                return 0;
            }
            HIDE_MESSAGE => {
                (*pointer).hide();
                return 0;
            }
            SHOW_MESSAGE => {
                (*pointer).show();
                return 0;
            }
            TRAY_MESSAGE => {
                match lparam as u32 {
                    WM_LBUTTONUP | WM_LBUTTONDBLCLK => (*pointer).show(),
                    WM_RBUTTONUP | WM_CONTEXTMENU => (*pointer).menu(),
                    _ => {}
                }
                return 0;
            }
            WM_QUERYENDSESSION => {
                if let Some(stop) = &(*pointer).stop {
                    let _ = stop.send(true);
                }
                return 1;
            }
            _ if message != 0 && message == (*pointer).taskbar_created => {
                (*pointer).add_tray();
                if !(*pointer).tray_added {
                    (*pointer).show();
                }
                return 0;
            }
            _ => {}
        }
    }
    DefWindowProcW(hwnd, message, wparam, lparam)
}

unsafe fn make_font(height: i32, weight: i32) -> HFONT {
    CreateFontW(
        -height,
        0,
        0,
        0,
        weight,
        0,
        0,
        0,
        DEFAULT_CHARSET as u32,
        OUT_DEFAULT_PRECIS as u32,
        CLIP_DEFAULT_PRECIS as u32,
        CLEARTYPE_QUALITY as u32,
        DEFAULT_PITCH as u32,
        wide("Microsoft YaHei UI").as_ptr(),
    )
}

fn copy_wide(buffer: &mut [u16], value: &str) {
    for (slot, value) in buffer.iter_mut().take(127).zip(value.encode_utf16()) {
        *slot = value;
    }
}

/// 复用项目现有品牌图标并预乘透明度；窗口及托盘无需依赖磁盘旁的图片文件。
unsafe fn shell_icon(size: u32) -> Option<HICON> {
    let icon = LoadImageW(
        GetModuleHandleW(null()),
        1usize as *const u16,
        IMAGE_ICON,
        size as i32,
        size as i32,
        LR_DEFAULTCOLOR,
    );
    if icon.is_null() {
        brand_icon(size)
    } else {
        Some(icon)
    }
}

/// 界面内品牌图使用原始 PNG；资源加载失败时也可作为窗口图标的安全回退。
unsafe fn brand_icon(size: u32) -> Option<HICON> {
    let image = image::load_from_memory(include_bytes!("../assets/brand/host-logo.png"))
        .ok()?
        .resize_exact(size, size, image::imageops::FilterType::Lanczos3)
        .to_rgba8();
    let mut pixels = image.into_raw();
    for pixel in pixels.chunks_exact_mut(4) {
        let alpha = pixel[3] as u16;
        let red = pixel[0];
        pixel[0] = (pixel[2] as u16 * alpha / 255) as u8;
        pixel[1] = (pixel[1] as u16 * alpha / 255) as u8;
        pixel[2] = (red as u16 * alpha / 255) as u8;
    }
    let mut info: BITMAPINFO = std::mem::zeroed();
    info.bmiHeader = BITMAPINFOHEADER {
        biSize: std::mem::size_of::<BITMAPINFOHEADER>() as u32,
        biWidth: size as i32,
        biHeight: -(size as i32),
        biPlanes: 1,
        biBitCount: 32,
        biCompression: BI_RGB,
        ..std::mem::zeroed()
    };
    let mut bits = null_mut();
    let color = CreateDIBSection(null_mut(), &info, DIB_RGB_COLORS, &mut bits, null_mut(), 0);
    if color.is_null() {
        return None;
    }
    std::ptr::copy_nonoverlapping(pixels.as_ptr(), bits.cast::<u8>(), pixels.len());
    let mask_bits = vec![0u8; (size as usize).div_ceil(16) * 2 * size as usize];
    let mask = CreateBitmap(size as i32, size as i32, 1, 1, mask_bits.as_ptr().cast());
    let icon = CreateIconIndirect(&ICONINFO {
        fIcon: 1,
        xHotspot: 0,
        yHotspot: 0,
        hbmMask: mask,
        hbmColor: color,
    });
    DeleteObject(color);
    DeleteObject(mask);
    if icon.is_null() {
        None
    } else {
        Some(icon)
    }
}

/// 登录启动只传入收起到托盘的内部标记。主机设置尤其是访问口令不得写入注册表启动项。
/// HKCU 不要求管理员权限，关闭时只删除本应用的值。
fn autostart_command(exe: &Path) -> String {
    format!("\"{}\" --tray", exe.display())
}

fn autostart_enabled() -> Result<bool> {
    // 窗口测试从关闭状态开始，不读取真实用户的登录项。注册表往返由独立测试子键覆盖。
    if cfg!(test) {
        return Ok(false);
    }
    read_autostart(RUN_KEY, RUN_VALUE, &std::env::current_exe()?)
}

fn read_autostart(subkey: &str, value: &str, exe: &Path) -> Result<bool> {
    unsafe {
        let mut key = null_mut();
        let status = RegOpenKeyExW(
            HKEY_CURRENT_USER,
            wide(subkey).as_ptr(),
            0,
            KEY_QUERY_VALUE,
            &mut key,
        );
        if status == ERROR_FILE_NOT_FOUND {
            return Ok(false);
        }
        if status != ERROR_SUCCESS {
            return Err(AppError::internal("无法读取当前用户的开机启动项。"));
        }
        let mut length = 0;
        let mut kind = 0;
        let status = RegQueryValueExW(
            key,
            wide(value).as_ptr(),
            null(),
            &mut kind,
            null_mut(),
            &mut length,
        );
        if status == ERROR_FILE_NOT_FOUND {
            RegCloseKey(key);
            return Ok(false);
        }
        if status != ERROR_SUCCESS || kind != REG_SZ || length > 32768 {
            RegCloseKey(key);
            return Err(AppError::internal("开机启动项格式无效或无法读取。"));
        }
        let mut buffer = vec![0u16; (length as usize).div_ceil(2)];
        let status = RegQueryValueExW(
            key,
            wide(value).as_ptr(),
            null(),
            &mut kind,
            buffer.as_mut_ptr().cast(),
            &mut length,
        );
        RegCloseKey(key);
        if status != ERROR_SUCCESS {
            return Err(AppError::internal("无法读取开机启动命令。"));
        }
        let actual = String::from_utf16_lossy(&buffer)
            .trim_end_matches('\0')
            .to_owned();
        Ok(actual.eq_ignore_ascii_case(&autostart_command(exe)))
    }
}

fn set_autostart(enabled: bool) -> Result<()> {
    // 即使测试投递真实按钮消息，也只改变隔离窗口的显示状态，不改动系统启动设置。
    if cfg!(test) {
        return Ok(());
    }
    write_autostart(RUN_KEY, RUN_VALUE, &std::env::current_exe()?, enabled)
}

fn write_autostart(subkey: &str, value: &str, exe: &Path, enabled: bool) -> Result<()> {
    unsafe {
        let mut key = null_mut();
        let status = RegCreateKeyExW(
            HKEY_CURRENT_USER,
            wide(subkey).as_ptr(),
            0,
            null(),
            0,
            KEY_SET_VALUE,
            null(),
            &mut key,
            null_mut(),
        );
        if status != ERROR_SUCCESS {
            return Err(AppError::internal("无法修改当前用户的开机启动项。"));
        }
        let status = if enabled {
            let command = wide(autostart_command(exe));
            RegSetValueExW(
                key,
                wide(value).as_ptr(),
                0,
                REG_SZ,
                command.as_ptr().cast(),
                (command.len() * 2) as u32,
            )
        } else {
            RegDeleteValueW(key, wide(value).as_ptr())
        };
        RegCloseKey(key);
        if status != ERROR_SUCCESS && !(status == ERROR_FILE_NOT_FOUND && !enabled) {
            return Err(AppError::internal(
                "开机启动设置失败，请检查当前用户的注册表权限。",
            ));
        }
        Ok(())
    }
}

pub fn show_error(message: &str) {
    unsafe {
        MessageBoxW(
            null_mut(),
            wide(message).as_ptr(),
            wide("Codex Remote").as_ptr(),
            MB_OK | MB_ICONERROR,
        );
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::host_settings::{Document, Draft, FILE_NAME};
    use windows_sys::Win32::UI::Input::KeyboardAndMouse::{GetFocus, IsWindowEnabled};

    /// 只重发因重入保护明确拒绝、尚未执行的模拟点击。实际处理过的命令绝不重发，
    /// 即使页面断言失败也直接报错，避免误触第二次确认、保存或口令显示切换。
    unsafe fn fixture_command(hwnd: HWND, command: usize) {
        let deadline = std::time::Instant::now() + std::time::Duration::from_secs(2);
        while SendMessageW(hwnd, WM_COMMAND, command, 0) == -1 {
            assert!(
                std::time::Instant::now() < deadline,
                "等待窗口接收命令 {command} 超时"
            );
            std::thread::sleep(std::time::Duration::from_millis(5));
        }
    }

    /// 窗口创建时就传入独立目录，避免控件初始化、二维码偏好或错误恢复意外读取个人设置。
    /// 临时目录的生命周期覆盖消息循环及后台线程退出，所有系统资源释放后再清理。
    fn run_isolated(tray: bool, initialize: impl FnOnce(&mut Window)) -> Result<()> {
        let directory = tempfile::tempdir()?;
        run_initialized(directory.path().to_owned(), tray, initialize)
    }

    fn read_settings(directory: &Path) -> Document {
        Document::load(directory).unwrap_or_else(|error| panic!("{}", error.message))
    }

    /// 与正式界面共用校验及持久化入口，窗口验收不依赖设置文件的内部编码。
    fn seed_settings(directory: &Path, host: &str) {
        let document = read_settings(directory);
        let draft = Draft {
            host: host.into(),
            port: "3210".into(),
            password: "fixture-password-2026".into(),
        };
        let values = document
            .validate(&draft)
            .unwrap_or_else(|error| panic!("{}", error.message));
        document
            .save(values)
            .unwrap_or_else(|error| panic!("{}", error.message));
        assert!(directory.join(FILE_NAME).is_file());
    }

    #[test]
    #[ignore = "需要 Windows 交互桌面；验证停止和错误状态不会启动真实服务"]
    fn initial_stopped_and_failed_states_allow_manual_recovery_without_a_worker() {
        run_isolated(false, |window| unsafe {
            window.apply_initial_state(InitialState::Stopped);
            assert!(window.connection.phase == connection::Phase::Stopped);
            assert!(window.stop.is_none() && window.worker.is_none());
            assert_ne!(IsWindowVisible(window.start), 0);
            assert_ne!(IsWindowEnabled(window.start), 0);
            assert!(window.visual.qr.is_none());
            // 模拟旧版导入失败，用户目录尚无有效设置。直接进入恢复表单，
            // 不代替用户启动桌面或自动重试，也不把未编辑的默认值视为用户草稿。
            window.apply_initial_state(InitialState::Error("隔离测试：主机设置暂不可用".into()));
            assert!(window.connection.fault());
            assert_eq!(text(window.detail), "隔离测试：主机设置暂不可用");
            assert!(window.stop.is_none() && window.worker.is_none());
            assert!(window.visual.page == visual::Page::Configuration);
            assert!(text(GetDlgItem(window.hwnd, form::MESSAGE)).contains("原设置未载入"));
            assert!(!form::changed(window));
            assert_ne!(
                IsWindowEnabled(GetDlgItem(window.hwnd, form::SAVE as i32)),
                0
            );
            window.command(HOME);
            assert!(window.visual.page == visual::Page::Connection);
            assert_ne!(IsWindowVisible(GetDlgItem(window.hwnd, REPAIR as i32)), 0);
            assert_ne!(IsWindowEnabled(GetDlgItem(window.hwnd, REPAIR as i32)), 0);
            window.command(CONNECTION_SETTINGS);
            window.command(form::SAVE);
            assert!(window.visual.page == visual::Page::Confirm(form::SAVE));
            window.command(DISMISS);
            assert!(!window.form.directory.join(FILE_NAME).exists());
            assert!(window.stop.is_none() && window.worker.is_none());
            // 用合成端点模拟已占用的同一地址，避免依赖本机默认端口空闲。
            // 另设假的停止通道截住保存后的重启操作，绝不拉起真实 Codex。
            window.command(form::SAVE);
            let (stop, stopped) = tokio::sync::watch::channel(false);
            window.stop = Some(stop);
            window.form.current_endpoint = Some(("0.0.0.0".into(), 3210));
            window.command(ACCEPT);
            assert!(window.form.phase == form::Phase::Saving);
            let deadline = std::time::Instant::now() + std::time::Duration::from_secs(3);
            while window.form.save_worker.is_some() {
                assert!(std::time::Instant::now() < deadline, "恢复设置保存超时");
                std::thread::sleep(std::time::Duration::from_millis(10));
                window.poll();
            }
            assert!(window.form.directory.join(FILE_NAME).is_file());
            let saved = read_settings(&window.form.directory);
            assert!(!saved.needs_recovery());
            assert!(saved.values == crate::host_settings::Values::default());
            assert!(*stopped.borrow() && window.form.restart_requested);
            assert!(window.worker.is_none());
            window.command(QUIT);
            window.command(ACCEPT);
            window.sender.send(Event::Finished(Ok(()))).unwrap();
            window.poll();
        })
        .unwrap();
    }

    #[test]
    #[ignore = "需要 Windows 交互桌面；仅测试异常退出后的线程清理"]
    fn unexpected_message_loop_exit_stops_the_background_worker() {
        // 真实 GetMessage 退出后必须通知后台停止，不能再卡在 join 并一直持有单实例锁。
        let (observed, result) = mpsc::sync_channel(1);
        let mut created_window = 0usize;
        run_isolated(false, |window| {
            created_window = window.hwnd as usize;
            let (stop, receiver) = tokio::sync::watch::channel(false);
            window.stop = Some(stop);
            let events = window.sender.clone();
            window.worker = Some(std::thread::spawn(move || {
                let deadline = std::time::Instant::now() + std::time::Duration::from_secs(1);
                while !*receiver.borrow() && std::time::Instant::now() < deadline {
                    std::thread::sleep(std::time::Duration::from_millis(5));
                }
                let _ = observed.send(*receiver.borrow());
                let _ = events.send(Event::Finished(Ok(())));
            }));
            let thread = unsafe { windows_sys::Win32::System::Threading::GetCurrentThreadId() };
            let hwnd = created_window;
            std::thread::spawn(move || unsafe {
                std::thread::sleep(std::time::Duration::from_millis(150));
                if PostThreadMessageW(thread, WM_QUIT, 0, 0) == 0 {
                    PostMessageW(hwnd as HWND, WM_COMMAND, QUIT, 0);
                    PostMessageW(hwnd as HWND, WM_COMMAND, ACCEPT, 0);
                }
            });
        })
        .unwrap();
        let worker_stopped = result
            .recv_timeout(std::time::Duration::from_secs(2))
            .unwrap();
        let window_destroyed = unsafe { IsWindow(created_window as HWND) == 0 };
        if !window_destroyed {
            // 即使未来回归也在断言前清理测试窗口，不让已释放状态的指针遗留给系统。
            unsafe {
                SetWindowLongPtrW(created_window as HWND, GWLP_USERDATA, 0);
                DestroyWindow(created_window as HWND);
            }
        }
        assert!(worker_stopped, "消息循环退出后未通知后台服务停止");
        assert!(window_destroyed, "消息循环退出后仍遗留窗口");
    }

    #[test]
    #[ignore = "需要 Windows 交互桌面；只测试隔离窗口的关闭与恢复，不连接 Codex"]
    fn system_close_and_minimize_preserve_the_tray_window() {
        // 必须从 SC_CLOSE 进入：系统关闭按钮会在 DefWindowProc 内同步发送 WM_CLOSE。
        // 直接调用 hide() 无法覆盖这条重入链路，会漏掉“服务还在、窗口和托盘消失”。
        let (sender, receiver) = mpsc::sync_channel(1);
        run_isolated(false, |window| {
            let hwnd = window.hwnd as usize;
            std::thread::spawn(move || unsafe {
                std::thread::sleep(std::time::Duration::from_millis(150));
                let hwnd = hwnd as HWND;
                SendMessageW(hwnd, WM_SYSCOMMAND, SC_CLOSE as usize, 0);
                // 关闭操作允许通过消息队列收起窗口；等待该原生消息链处理完成。
                SendMessageW(hwnd, WM_NULL, 0, 0);
                let hidden_deadline = std::time::Instant::now() + std::time::Duration::from_secs(1);
                while IsWindow(hwnd) != 0
                    && IsWindowVisible(hwnd) != 0
                    && std::time::Instant::now() < hidden_deadline
                {
                    std::thread::sleep(std::time::Duration::from_millis(5));
                }
                let close_preserved = IsWindow(hwnd) != 0;
                let close_hidden = IsWindowVisible(hwnd) == 0;
                let mut restored = false;
                let mut minimized_to_tray = false;
                if close_preserved {
                    SendMessageW(hwnd, SHOW_MESSAGE, 0, 0);
                    restored = IsWindowVisible(hwnd) != 0;
                    SendMessageW(hwnd, WM_SYSCOMMAND, SC_MINIMIZE as usize, 0);
                    SendMessageW(hwnd, WM_NULL, 0, 0);
                    let hidden_deadline =
                        std::time::Instant::now() + std::time::Duration::from_secs(1);
                    while IsWindowVisible(hwnd) != 0 && std::time::Instant::now() < hidden_deadline
                    {
                        std::thread::sleep(std::time::Duration::from_millis(5));
                    }
                    minimized_to_tray = IsWindow(hwnd) != 0 && IsWindowVisible(hwnd) == 0;
                    PostMessageW(hwnd, WM_COMMAND, QUIT, 0);
                    PostMessageW(hwnd, WM_COMMAND, ACCEPT, 0);
                }
                let _ = sender.send((close_preserved, close_hidden, restored, minimized_to_tray));
            });
        })
        .unwrap();
        let (close_preserved, close_hidden, restored, minimized_to_tray) = receiver
            .recv_timeout(std::time::Duration::from_secs(3))
            .unwrap();
        assert!(
            close_preserved,
            "系统关闭按钮销毁了托盘宿主窗口，后台服务会成为无法唤回的孤立进程"
        );
        assert!(close_hidden, "关闭窗口应收起到托盘");
        assert!(restored, "单实例唤醒消息应恢复原窗口");
        assert!(minimized_to_tray, "系统最小化按钮应收起到托盘并保留窗口");
    }

    #[test]
    fn startup_registry_round_trip_is_isolated_from_real_login_entries() {
        // 只在唯一测试子键操作，绝不修改真实的 Run 项；同时验证更新路径与幂等关闭。
        let subkey = format!(r"Software\CodexRemoteTest-{}", uuid::Uuid::new_v4());
        let exe = Path::new(r"C:\测试 用户\Remote & Codex\codex-remote.exe");
        assert!(!read_autostart(&subkey, "Fixture", exe).unwrap());
        write_autostart(&subkey, "Fixture", exe, true).unwrap();
        assert!(read_autostart(&subkey, "Fixture", exe).unwrap());
        assert!(
            !read_autostart(&subkey, "Fixture", Path::new(r"D:\new\codex-remote.exe")).unwrap()
        );
        write_autostart(&subkey, "Fixture", exe, false).unwrap();
        write_autostart(&subkey, "Fixture", exe, false).unwrap();
        assert!(!read_autostart(&subkey, "Fixture", exe).unwrap());
        unsafe {
            assert_eq!(
                RegDeleteKeyW(HKEY_CURRENT_USER, wide(subkey).as_ptr()),
                ERROR_SUCCESS
            );
        }
    }

    #[test]
    #[ignore = "需要 Windows 交互桌面；仅使用临时目录与合成连接，不访问真实 Codex"]
    fn custom_address_round_trip_refreshes_tokens_and_preserves_local_choices() {
        let root = tempfile::tempdir().unwrap();
        let (captured, result) = mpsc::sync_channel(1);
        run_initialized(root.path().to_owned(), true, |window| unsafe {
            let original = vec![
                "http://127.0.0.1:3210/#token=fixture-one".to_owned(),
                "http://192.168.1.100:3210/#token=fixture-one".to_owned(),
            ];
            let (stop, stopped) = tokio::sync::watch::channel(false);
            window.stop = Some(stop);
            window.sender.send(Event::Ready(original.clone())).unwrap();
            window.poll();
            let original_link = text(window.link);
            // 模拟原生下拉菜单的最后一项。打开并取消后，列表、复制目标与二维码必须仍指向原网卡。
            let selected = SendMessageW(window.combo, CB_GETCURSEL, 0, 0);
            SendMessageW(window.combo, CB_SETCURSEL, window.addresses.len(), 0);
            window.select_link();
            assert!(window.visual.page == visual::Page::CustomAddress);
            window.command(address::CANCEL);
            assert_eq!(SendMessageW(window.combo, CB_GETCURSEL, 0, 0), selected);
            assert_eq!(text(window.link), original_link);
            window.command(address::OPEN);
            assert!(window.visual.page == visual::Page::CustomAddress);
            let input = GetDlgItem(window.hwnd, address::INPUT as i32);
            SetWindowTextW(input, wide("remote.example.com").as_ptr());
            window.command(address::SAVE);
            assert!(window.address.error);
            assert_eq!(text(input), "remote.example.com", "校验失败必须保留草稿");
            assert_eq!(text(window.link), original_link);
            assert!(!*stopped.borrow(), "编辑访问地址不能停止服务");
            SetWindowTextW(
                input,
                wide("https://remote.example.com:8443/#token=stale").as_ptr(),
            );
            window.command(address::SAVE);
            assert!(window.visual.page == visual::Page::Connection);
            assert_eq!(
                text(window.link),
                "https://remote.example.com:8443/#token=fixture-one"
            );
            assert_eq!(window.addresses.len(), 3, "保留全部本机候选地址");
            assert!(window.visual.qr.is_some());
            assert!(!*stopped.borrow());

            // 再次编辑替换已有自定义项，不让旧地址或旧口令在列表中累积。
            window.command(address::OPEN);
            SetWindowTextW(input, wide("http://203.0.113.8:18080").as_ptr());
            window.command(address::SAVE);
            assert_eq!(window.addresses.len(), 3);
            assert_eq!(
                text(window.link),
                "http://203.0.113.8:18080/#token=fixture-one"
            );
            SendMessageW(window.combo, CB_SETCURSEL, 0, 0);
            window.select_link();
            assert!(text(window.link).contains("127.0.0.1"));
            window.request_stop();
            assert!(*stopped.borrow());
            assert!(window.visual.qr.is_none() && window.addresses.is_empty());
            assert_eq!(IsWindowEnabled(window.copy), 0);
            window.sender.send(Event::Finished(Ok(()))).unwrap();
            window.poll();
            let restarted: Vec<_> = original
                .iter()
                .map(|link| link.replace("fixture-one", "fixture-two"))
                .collect();
            window.sender.send(Event::Ready(restarted.clone())).unwrap();
            window.poll();
            assert_eq!(
                text(window.link),
                "http://127.0.0.1:3210/#token=fixture-two",
                "本轮重启保留本机模式"
            );
            SendMessageW(
                window.combo,
                CB_SETCURSEL,
                window.address.custom_index.unwrap(),
                0,
            );
            window.select_link();
            window.clear_links();
            window.sender.send(Event::Ready(original.clone())).unwrap();
            window.poll();
            assert_eq!(
                text(window.link),
                "http://203.0.113.8:18080/#token=fixture-one"
            );

            // 清空内存偏好模拟重新启动 EXE；地址从隔离文件恢复，口令来自新一轮服务。
            window.clear_links();
            window.address = address::State::default();
            window.sender.send(Event::Ready(restarted)).unwrap();
            window.poll();
            assert_eq!(
                text(window.link),
                "http://203.0.113.8:18080/#token=fixture-two"
            );
            let (running_stop, _) = tokio::sync::watch::channel(false);
            window.stop = Some(running_stop);
            EnableWindow(window.start, 0);
            EnableWindow(window.stop_button, 1);
            window.show();
            SetWindowTextW(GetDlgItem(window.hwnd, 215), wide("我的工作电脑").as_ptr());
            let hwnd = window.hwnd as usize;
            let finishing = window.sender.clone();
            std::thread::spawn(move || {
                let checked = std::panic::catch_unwind(|| {
                    let hwnd = hwnd as HWND;
                    let output =
                        Path::new(env!("CARGO_MANIFEST_DIR")).join(".tmp/custom-address-native");
                    std::fs::create_dir_all(&output).unwrap();
                    screenshot(hwnd, &output.join("connection.png"));
                    fixture_command(hwnd, address::OPEN);
                    screenshot(hwnd, &output.join("editor.png"));
                    let input = GetDlgItem(hwnd, address::INPUT as i32);
                    SetWindowTextW(input, wide("https://remote.example.com/prefix").as_ptr());
                    fixture_command(hwnd, address::SAVE);
                    assert!(text(GetDlgItem(hwnd, address::MESSAGE)).contains("根地址"));
                    screenshot(hwnd, &output.join("validation.png"));
                    let dpi = GetDpiForWindow(hwnd) as i32;
                    SetWindowPos(
                        hwnd,
                        null_mut(),
                        0,
                        0,
                        800 * dpi / 96,
                        700 * dpi / 96,
                        SWP_NOMOVE | SWP_NOZORDER,
                    );
                    screenshot(hwnd, &output.join("editor-compact.png"));
                    // 验证回车走真实消息循环，而非仅直接调用保存函数。
                    SetWindowTextW(input, wide("https://remote.example.com:8443").as_ptr());
                    PostMessageW(input, WM_KEYDOWN, VK_RETURN as usize, 0);
                    let deadline = std::time::Instant::now() + std::time::Duration::from_secs(2);
                    while IsWindowVisible(input) != 0 {
                        assert!(std::time::Instant::now() < deadline, "回车应保存并返回首页");
                        std::thread::sleep(std::time::Duration::from_millis(10));
                    }
                    assert_eq!(
                        text(GetDlgItem(hwnd, 208)),
                        "https://remote.example.com:8443/#token=fixture-two"
                    );
                    screenshot(hwnd, &output.join("connection-compact.png"));
                    fixture_command(hwnd, address::OPEN);
                    PostMessageW(input, WM_KEYDOWN, VK_ESCAPE as usize, 0);
                    let deadline = std::time::Instant::now() + std::time::Duration::from_secs(2);
                    while IsWindowVisible(input) != 0 {
                        assert!(std::time::Instant::now() < deadline, "Esc 应返回首页");
                        std::thread::sleep(std::time::Duration::from_millis(10));
                    }
                });
                let _ = captured.send(checked.is_ok());
                let _ = finishing.send(Event::Finished(Ok(())));
                PostMessageW(hwnd as HWND, WM_COMMAND, QUIT, 0);
                PostMessageW(hwnd as HWND, WM_COMMAND, ACCEPT, 0);
            });
        })
        .unwrap();
        assert!(
            result
                .recv_timeout(std::time::Duration::from_secs(10))
                .unwrap(),
            "原生自定义地址交互验收失败"
        );
    }

    #[test]
    fn qr_starts_hidden_and_keeps_visibility_when_links_change() {
        // 纯状态测试也在无交互桌面的构建机运行，覆盖遮罩、眼睛、放大入口的实际分支。
        let mut visual = visual::VisualState::default();
        let code = |token: &str| {
            codex_remote::connection_qr::ConnectionQr::new(&format!(
                "http://127.0.0.1:3210/#token={token}"
            ))
            .unwrap()
        };
        for command in [QR, QR_TOGGLE, QR_ZOOM] {
            assert!(!visual.activate_qr(command), "尚无有效码时不能修改显示偏好");
        }
        visual.qr = Some(code("first"));
        assert!(visual.visible_qr().is_none());
        visual.qr = Some(code("second"));
        assert!(visual.visible_qr().is_none());
        assert!(!visual.activate_qr(QR_ZOOM));
        assert!(visual.activate_qr(QR));
        assert!(visual.page == visual::Page::Connection);
        assert!(visual.visible_qr().is_some());
        visual.qr = Some(code("third"));
        assert!(visual.visible_qr().is_some());
        assert!(visual.activate_qr(QR));
        assert!(visual.page == visual::Page::QrCode);
        assert!(!visual.activate_qr(QR_TOGGLE));
        assert!(visual.activate_qr(QR));
        assert!(visual.page == visual::Page::Connection);

        // 服务重启会先撤下旧码，再收到带新口令的链接；同一窗口保留显隐偏好。
        visual.qr = None;
        assert!(visual.visible_qr().is_none());
        assert!(!visual.activate_qr(QR_TOGGLE));
        visual.qr = Some(code("restarted"));
        assert!(visual.visible_qr().is_some());
        assert!(visual.activate_qr(QR_TOGGLE));
        assert!(visual.visible_qr().is_none());
        assert!(!visual.activate_qr(QR_ZOOM));
        assert!(visual.activate_qr(QR_TOGGLE));
        assert!(visual.visible_qr().is_some());
        assert!(visual.activate_qr(QR_ZOOM));
        assert!(visual.page == visual::Page::QrCode);
        assert!(visual::VisualState::default().qr_hidden);
    }

    #[test]
    #[ignore = "需要 Windows 交互桌面；仅使用假链接，不连接真实 Codex"]
    fn native_window_ready_stop_error_and_tray_lifecycle() {
        let configuration_directory = tempfile::tempdir().unwrap();
        let settings_directory = configuration_directory.path().to_owned();
        seed_settings(&settings_directory, "0.0.0.0");
        let mut tested_window = 0usize;
        let (captured, capture_result) = mpsc::sync_channel(1);
        run_initialized(settings_directory.clone(), true, |window| unsafe {
            tested_window = window.hwnd as usize;
            assert_ne!(
                SendMessageW(window.hwnd, WM_GETICON, ICON_BIG as usize, 0),
                0,
                "任务栏需要显式的大图标"
            );
            assert_ne!(
                SendMessageW(window.hwnd, WM_GETICON, ICON_SMALL as usize, 0),
                0,
                "标题栏需要显式的小图标"
            );
            assert!(window.tray_added, "系统托盘图标创建失败");
            assert_eq!(IsWindowVisible(window.hwnd), 0, "托盘启动不应显示窗口");
            let (stop, receiver) = tokio::sync::watch::channel(false);
            window.stop = Some(stop);
            window
                .sender
                .send(Event::Ready(vec![
                    "http://127.0.0.1:3210/#token=isolated-gui-fixture".into(),
                    "http://192.168.1.100:3210/#token=isolated-gui-fixture".into(),
                ]))
                .unwrap();
            window.poll();
            assert_eq!(text(window.status), "服务已就绪");
            assert!(
                text(window.link).contains("192.168.1.100"),
                "应优先选择手机可用地址"
            );
            assert_eq!(SendMessageW(window.combo, CB_GETCOUNT, 0, 0), 3);
            assert!(
                window.visual.qr.is_some(),
                "就绪后必须生成当前局域网地址的二维码"
            );
            assert!(
                window.visual.visible_qr().is_none(),
                "首次就绪默认遮住二维码"
            );
            SendMessageW(window.combo, CB_SETCURSEL, 0, 0);
            window.select_link();
            assert!(window.visual.qr.is_some(), "选择本机地址也应生成对应二维码");
            assert!(text(window.link).contains("127.0.0.1"));
            assert_ne!(IsWindowEnabled(GetDlgItem(window.hwnd, QR as i32)), 0);
            // 已有二维码后才收到的账号提示不能重选网络地址、更改显隐或唤起托盘窗口。
            let message = "启动时账号检查超时。\n请检查网络和代理，在 ChatGPT 新建窗口。";
            window
                .sender
                .send(Event::AccountNotice(message, receiver.clone()))
                .unwrap();
            window.poll();
            assert_eq!(IsWindowVisible(window.hwnd), 0);
            assert!(window.visual.qr.is_some() && text(window.link).contains("127.0.0.1"));
            assert_eq!(text(window.status), "服务已就绪");
            SendMessageW(window.combo, CB_SETCURSEL, 1, 0);
            window.select_link();
            assert!(window.visual.qr.is_some());
            window.show();
            assert_ne!(IsWindowVisible(window.hwnd), 0);
            window.layout();
            assert_eq!(text(window.detail), message);
            assert_ne!(IsWindowVisible(window.detail), 0);
            assert_eq!(IsWindowVisible(GetDlgItem(window.hwnd, 207)), 0);
            assert_ne!(IsWindowVisible(GetDlgItem(window.hwnd, 209)), 0);
            assert_ne!(IsWindowVisible(GetDlgItem(window.hwnd, QR as i32)), 0);
            // 取消更新确认后还原账号提示，不能覆盖或自动接受更新。
            window.sender.send(Event::UpdateAvailable).unwrap();
            window.poll();
            window.command(REPAIR);
            assert!(text(window.detail).contains("中断"));
            window.command(CANCEL_REPAIR);
            assert_eq!(text(window.detail), message);
            assert_eq!(text(GetDlgItem(window.hwnd, REPAIR as i32)), "更新连接");
            assert!(!*receiver.borrow());
            // 显隐只控制扫码区域。闭眼时切换地址、切页或切换主题都不能让新码提前露出，
            // 复制入口仍使用当前所选地址；不实际操作测试机的系统剪贴板。
            let qr = GetDlgItem(window.hwnd, QR as i32);
            let eye = GetDlgItem(window.hwnd, QR_TOGGLE as i32);
            let zoom = GetDlgItem(window.hwnd, QR_ZOOM as i32);
            assert_ne!(IsWindowVisible(eye), 0);
            assert_eq!(text(eye), "显示二维码");
            assert_eq!(text(qr), "点击显示二维码");
            assert_ne!(IsWindowEnabled(qr), 0);
            assert_eq!(IsWindowVisible(zoom), 0);
            assert_eq!(IsWindowEnabled(zoom), 0);
            window.command(QR);
            assert!(window.visual.page == visual::Page::Connection);
            assert!(window.visual.visible_qr().is_some());
            assert_eq!(text(qr), "点击放大连接二维码");
            assert_eq!(text(eye), "隐藏二维码");
            assert!(matches!(
                visual::button_icon(QR_TOGGLE, eye),
                Some(icons::Icon::Eye)
            ));
            assert_ne!(IsWindowVisible(zoom), 0);
            SendMessageW(window.combo, CB_SETCURSEL, 0, 0);
            window.select_link();
            assert!(text(window.link).contains("127.0.0.1"));
            assert!(window.visual.visible_qr().is_some(), "显示时切换地址仍显示");
            assert_ne!(IsWindowEnabled(zoom), 0);
            window.command(QR_TOGGLE);
            assert_eq!(text(eye), "显示二维码");
            assert!(matches!(
                visual::button_icon(QR_TOGGLE, eye),
                Some(icons::Icon::EyeClosed)
            ));
            assert_eq!(text(qr), "点击显示二维码");
            assert_ne!(IsWindowEnabled(qr), 0);
            assert_eq!(IsWindowVisible(zoom), 0);
            SendMessageW(window.combo, CB_SETCURSEL, 1, 0);
            window.select_link();
            assert!(text(window.link).contains("192.168.1.100"));
            assert_ne!(IsWindowEnabled(window.copy), 0);
            assert!(window.visual.visible_qr().is_none());
            assert_eq!(IsWindowEnabled(zoom), 0);
            window.command(QR_ZOOM);
            assert!(window.visual.page == visual::Page::Connection);
            assert!(window.visual.visible_qr().is_none());
            window.command(SETTINGS);
            assert_eq!(IsWindowVisible(eye), 0);
            window.command(QR);
            assert!(window.visual.visible_qr().is_none());
            window.command(DARK);
            window.command(HOME);
            assert_eq!(text(eye), "显示二维码");
            assert!(window.visual.visible_qr().is_none());
            assert_ne!(IsWindowVisible(window.detail), 0);
            assert_eq!(text(window.detail), message);
            window.command(LIGHT);
            // 不能仅用 WM_COMMAND 验证自绘标题栏。实际鼠标必须命中按钮，空白区域仍可拖动。
            for id in [SETTINGS, MINIMIZE, MAXIMIZE, CLOSE] {
                let control = GetDlgItem(window.hwnd, id as i32);
                let mut rect: RECT = std::mem::zeroed();
                GetWindowRect(control, &mut rect);
                let x = ((rect.left + rect.right) / 2) as u16;
                let y = ((rect.top + rect.bottom) / 2) as u16;
                let point = x as isize | ((y as isize) << 16);
                assert_eq!(
                    visual::hit_test(window.hwnd, point),
                    HTCLIENT as isize,
                    "标题区按钮 {id} 无法点击"
                );
            }
            let mut blank = POINT {
                x: window.px(280),
                y: window.px(20),
            };
            ClientToScreen(window.hwnd, &mut blank);
            let pos = blank.x as u16 as isize | ((blank.y as u16 as isize) << 16);
            assert_eq!(visual::hit_test(window.hwnd, pos), HTCAPTION as isize);
            assert_eq!(
                IsWindowVisible(window.link),
                0,
                "首页不应展示含口令的完整链接"
            );
            assert!(
                GetDlgItem(window.hwnd, 111).is_null(),
                "运行记录不再创建独立入口"
            );
            assert_eq!(
                IsWindowVisible(window.autostart),
                0,
                "启动偏好只在设置页展示"
            );
            // 截图只包含合成测试凭据，可用于检查中文、布局及系统控件实际渲染。
            let directory = Path::new(env!("CARGO_MANIFEST_DIR")).join(".tmp");
            std::fs::create_dir_all(&directory).unwrap();
            window.hide();
            assert_eq!(IsWindowVisible(window.hwnd), 0);
            window.command(QR);
            assert!(window.visual.visible_qr().is_none());
            window.command(QR_TOGGLE);
            window.command(SHOW_MESSAGE as usize);
            assert_ne!(IsWindowVisible(window.hwnd), 0);
            assert!(window.visual.visible_qr().is_none(), "托盘恢复时仍应闭眼");
            window.command(STOP);
            assert!(!*receiver.borrow() && window.visual.qr.is_some());
            window.command(DISMISS);
            assert!(!*receiver.borrow() && window.visual.qr.is_some());
            window.command(STOP);
            window.command(ACCEPT);
            assert!(*receiver.borrow());
            assert!(window.addresses.is_empty(), "停止时必须清空旧口令链接");
            assert!(window.visual.qr.is_none(), "停止时必须清除二维码");
            assert_eq!(IsWindowVisible(eye), 0);
            for control in [qr, eye, zoom] {
                assert_eq!(IsWindowEnabled(control), 0);
            }
            // 停止请求后迟到的 Ready 不能把已停止的窗口重新标为就绪。
            window
                .sender
                .send(Event::Ready(vec!["http://invalid/".into()]))
                .unwrap();
            window.sender.send(Event::Finished(Ok(()))).unwrap();
            window.poll();
            assert_eq!(text(window.status), "服务已停止");
            assert!(window.stop.is_none());
            assert!(window.account_notice.is_none());
            window
                .sender
                .send(Event::Finished(Err(AppError::internal(
                    "隔离测试：端口被占用，请修改配置后重试。",
                )
                .with_code("HOST_BIND_FAILED"))))
                .unwrap();
            window.poll();
            assert!(text(window.detail).contains("端口被占用"));
            // 既可换端口，也可在外部占用解除后直接重试，两个入口均应可用。
            for id in [CONNECTION_SETTINGS, REPAIR] {
                let button = GetDlgItem(window.hwnd, id as i32);
                assert_ne!(IsWindowVisible(button), 0);
                assert_ne!(IsWindowEnabled(button), 0);
            }
            assert_ne!(IsWindowVisible(window.hwnd), 0, "错误必须能够看见");
            // 再次进入合成的就绪状态，视觉验收不读取真实主机名或个人凭据。
            let (ready_stop, _) = tokio::sync::watch::channel(false);
            window.stop = Some(ready_stop);
            connection::starting(window);
            EnableWindow(window.start, 0);
            EnableWindow(window.stop_button, 1);
            SetWindowTextW(GetDlgItem(window.hwnd, 215), wide("我的工作电脑").as_ptr());
            window
                .sender
                .send(Event::Ready(vec![
                    "http://192.168.1.100:3210/#token=isolated-gui-fixture".into(),
                ]))
                .unwrap();
            // 即使旧服务的检查结果晚于新一轮就绪，也不能将它显示在新连接上。
            window
                .sender
                .send(Event::AccountNotice(message, receiver))
                .unwrap();
            window.poll();
            assert!(window.account_notice.is_none());
            assert_ne!(IsWindowVisible(GetDlgItem(window.hwnd, 207)), 0);
            assert!(window.visual.qr.is_some() && window.visual.visible_qr().is_none());
            assert_ne!(IsWindowVisible(eye), 0);
            window.command(QR_TOGGLE);
            assert_eq!(text(eye), "隐藏二维码");
            assert_ne!(IsWindowEnabled(qr), 0);
            assert_ne!(IsWindowVisible(zoom), 0);
            SetFocus(zoom);
            window.command(QR_ZOOM);
            assert!(window.visual.page == visual::Page::QrCode);
            assert_eq!(GetFocus(), qr);
            window.command(QR);
            assert!(window.visual.page == visual::Page::Connection);
            let hwnd = window.hwnd as usize;
            let sender = window.sender.clone();
            // 从独立线程请求截图，让 UI 先进入正常消息循环，系统主题可完成首次绘制。
            std::thread::spawn(move || {
                std::thread::sleep(std::time::Duration::from_millis(350));
                let result = std::panic::catch_unwind(|| {
                    let hwnd = hwnd as HWND;
                    screenshot(hwnd, &directory.join("host-gui-ready.png"));
                    fixture_command(hwnd, QR_TOGGLE);
                    // 进入消息循环后再模拟高位通知，避免初始化时的重入保护吞掉测试消息。
                    fixture_command(hwnd, QR_TOGGLE | ((BN_DOUBLECLICKED as usize) << 16));
                    fixture_command(hwnd, QR | ((BN_DOUBLECLICKED as usize) << 16));
                    let qr = GetDlgItem(hwnd, QR as i32);
                    assert_ne!(IsWindowEnabled(qr), 0);
                    assert_eq!(text(qr), "点击显示二维码");
                    screenshot(hwnd, &directory.join("host-gui-qr-hidden.png"));
                    fixture_command(hwnd, QR);
                    assert_eq!(text(qr), "点击放大连接二维码");
                    fixture_command(hwnd, QR);
                    assert_eq!(text(GetDlgItem(hwnd, BACK as i32)), "返回连接首页");
                    screenshot(hwnd, &directory.join("host-gui-qr-expanded.png"));
                    fixture_command(hwnd, BACK);
                    assert_ne!(IsWindowVisible(GetDlgItem(hwnd, LINKS as i32)), 0);
                    fixture_command(hwnd, SETTINGS);
                    assert_ne!(IsWindowVisible(GetDlgItem(hwnd, AUTOSTART as i32)), 0);
                    assert_eq!(
                        IsWindowVisible(GetDlgItem(hwnd, BACK as i32)),
                        0,
                        "一级设置页不显示返回"
                    );
                    screenshot(hwnd, &directory.join("host-gui-preferences.png"));
                    fixture_command(hwnd, DARK);
                    fixture_command(hwnd, HOME);
                    screenshot(hwnd, &directory.join("host-gui-dark.png"));
                    fixture_command(hwnd, SETTINGS);
                    fixture_command(hwnd, LIGHT);
                    fixture_command(hwnd, CONFIG);
                    assert_ne!(IsWindowVisible(GetDlgItem(hwnd, form::PORT as i32)), 0);
                    assert_eq!(text(GetDlgItem(hwnd, form::PORT as i32)), "3210");
                    assert_ne!(
                        SendMessageW(
                            GetDlgItem(hwnd, form::PASSWORD as i32),
                            EM_GETPASSWORDCHAR,
                            0,
                            0
                        ),
                        0
                    );
                    screenshot(hwnd, &directory.join("host-gui-configuration.png"));
                    // 原生输入、字段校验与遮挡都用合成配置验收，失败不得停掉当前服务。
                    SetWindowTextW(GetDlgItem(hwnd, form::PORT as i32), wide("0").as_ptr());
                    fixture_command(hwnd, form::SAVE);
                    assert_eq!(text(GetDlgItem(hwnd, form::PORT as i32)), "0");
                    assert!(text(GetDlgItem(hwnd, form::MESSAGE)).contains("65535"));
                    let saved = read_settings(&settings_directory).values;
                    assert_eq!(saved.host, "0.0.0.0");
                    assert_eq!(saved.port, 3210);
                    assert_eq!(saved.password.as_deref(), Some("fixture-password-2026"));
                    assert_ne!(IsWindowEnabled(GetDlgItem(hwnd, STOP as i32)), 0);
                    fixture_command(hwnd, form::RELOAD);
                    fixture_command(hwnd, ACCEPT);
                    assert_eq!(text(GetDlgItem(hwnd, form::PORT as i32)), "3210");
                    fixture_command(hwnd, form::REVEAL);
                    assert_eq!(
                        SendMessageW(
                            GetDlgItem(hwnd, form::PASSWORD as i32),
                            EM_GETPASSWORDCHAR,
                            0,
                            0
                        ),
                        0
                    );
                    for obsolete in [124, 125, 247, 248, 249, 250] {
                        assert!(
                            GetDlgItem(hwnd, obsolete).is_null(),
                            "已下线的网页配置不应再创建控件"
                        );
                    }
                    // 真正投递键盘消息，经主消息循环验证 Esc，不能只调用返回处理器。
                    PostMessageW(
                        GetDlgItem(hwnd, form::PORT as i32),
                        WM_KEYDOWN,
                        VK_ESCAPE as usize,
                        0,
                    );
                    let deadline = std::time::Instant::now() + std::time::Duration::from_secs(2);
                    while IsWindowVisible(GetDlgItem(hwnd, AUTOSTART as i32)) == 0 {
                        assert!(
                            std::time::Instant::now() < deadline,
                            "Esc 没有从编辑配置返回偏好设置"
                        );
                        std::thread::sleep(std::time::Duration::from_millis(10));
                    }
                    fixture_command(hwnd, CONFIG);
                    fixture_command(hwnd, SETTINGS);
                    assert_ne!(
                        SendMessageW(
                            GetDlgItem(hwnd, form::PASSWORD as i32),
                            EM_GETPASSWORDCHAR,
                            0,
                            0
                        ),
                        0
                    );
                    fixture_command(hwnd, CONFIG);
                    // WM_SYSKEYDOWN 的第 29 位标明 Alt，测试不修改用户的全局按键状态。
                    PostMessageW(
                        GetDlgItem(hwnd, form::PORT as i32),
                        WM_SYSKEYDOWN,
                        VK_LEFT as usize,
                        1 << 29,
                    );
                    let deadline = std::time::Instant::now() + std::time::Duration::from_secs(2);
                    while IsWindowVisible(GetDlgItem(hwnd, AUTOSTART as i32)) == 0 {
                        assert!(
                            std::time::Instant::now() < deadline,
                            "Alt+左箭头没有返回偏好设置"
                        );
                        std::thread::sleep(std::time::Duration::from_millis(10));
                    }
                    fixture_command(hwnd, HOME);
                    let combo = GetDlgItem(hwnd, LINKS as i32);
                    SendMessageW(combo, CB_SHOWDROPDOWN, 1, 0);
                    assert_ne!(SendMessageW(combo, CB_GETDROPPEDSTATE, 0, 0), 0);
                    PostMessageW(combo, WM_KEYDOWN, VK_ESCAPE as usize, 0);
                    let deadline = std::time::Instant::now() + std::time::Duration::from_secs(2);
                    while SendMessageW(combo, CB_GETDROPPEDSTATE, 0, 0) != 0 {
                        assert!(
                            std::time::Instant::now() < deadline,
                            "Esc 应先关闭地址下拉框"
                        );
                        std::thread::sleep(std::time::Duration::from_millis(10));
                    }
                    let dpi = GetDpiForWindow(hwnd) as i32;
                    SetWindowPos(
                        hwnd,
                        null_mut(),
                        0,
                        0,
                        800 * dpi / 96,
                        700 * dpi / 96,
                        SWP_NOMOVE | SWP_NOZORDER,
                    );
                    screenshot(hwnd, &directory.join("host-gui-compact.png"));
                    fixture_command(hwnd, SETTINGS);
                    screenshot(hwnd, &directory.join("host-gui-preferences-compact.png"));
                    fixture_command(hwnd, CONFIG);
                    fixture_command(hwnd, form::RELOAD);
                    screenshot(hwnd, &directory.join("host-gui-configuration-compact.png"));
                });
                let _ = captured.send(result.is_ok());
                let _ = sender.send(Event::Finished(Ok(())));
                PostMessageW(hwnd as HWND, WM_COMMAND, QUIT, 0);
                PostMessageW(hwnd as HWND, WM_COMMAND, ACCEPT, 0);
            });
        })
        .unwrap();
        assert!(
            capture_result
                .recv_timeout(std::time::Duration::from_secs(3))
                .unwrap(),
            "原生窗口交互或截图验收失败"
        );
        assert_eq!(
            unsafe { IsWindow(tested_window as HWND) },
            0,
            "退出必须销毁窗口"
        );
    }

    #[test]
    #[ignore = "需要 Windows 交互桌面；只操作临时目录中的 Dot 权限，不连接真实 Codex"]
    fn dot_permissions_use_native_switches_and_fit_small_windows() {
        run_isolated(false, |window| unsafe {
            let view = GetDlgItem(window.hwnd, dot::VIEW as i32);
            let send = GetDlgItem(window.hwnd, dot::SEND as i32);
            let repair = GetDlgItem(window.hwnd, RECOVERY as i32);
            let checked = |control| !GetPropW(control, wide("remote-checked").as_ptr()).is_null();
            // 首页隐藏开关，即使有迟到的点击命令也不能授予访问权限。
            window.command(dot::VIEW);
            window.command(RECOVERY);
            assert!(!checked(repair));
            assert_eq!(IsWindowVisible(view), 0);
            window.command(SETTINGS);
            assert_ne!(IsWindowVisible(view), 0);
            assert_ne!(IsWindowVisible(send), 0);
            assert_ne!(IsWindowVisible(repair), 0);
            window.command(RECOVERY);
            assert!(checked(repair) && restore_recovery(&window.form.directory));
            window.command(RECOVERY);
            assert!(!checked(repair) && !restore_recovery(&window.form.directory));
            assert!(!checked(view) && !checked(send));
            assert_eq!(IsWindowEnabled(send), 0);
            window.command(dot::SEND);
            assert!(!checked(view) && !checked(send));
            window.command(dot::VIEW);
            assert!(checked(view) && !checked(send));
            assert_ne!(IsWindowEnabled(send), 0);
            assert_eq!(GetNextDlgTabItem(window.hwnd, view, 0), send);
            window.command(dot::SEND);
            assert!(checked(view) && checked(send));
            assert!(text(send).contains("已开启"));
            assert_eq!(
                dot::Access::restore(&window.form.directory),
                dot::Access::Send
            );

            // 用真实字体检查最小窗口，权限风险提示不能被省略号截断或与开关重叠。
            SetWindowPos(
                window.hwnd,
                null_mut(),
                0,
                0,
                window.px(740),
                window.px(538),
                SWP_NOMOVE | SWP_NOZORDER | SWP_NOACTIVATE,
            );
            window.layout();
            for (id, button) in [(291, view), (293, send), (295, repair)] {
                let label = GetDlgItem(window.hwnd, id);
                let mut bounds: RECT = std::mem::zeroed();
                let mut toggle: RECT = std::mem::zeroed();
                GetWindowRect(label, &mut bounds);
                GetWindowRect(button, &mut toggle);
                assert!(bounds.right < toggle.left);
                let dc = GetDC(label);
                let old = SelectObject(dc, GetPropW(label, wide("remote-font").as_ptr()));
                let caption = wide(text(label));
                let mut size: SIZE = std::mem::zeroed();
                GetTextExtentPoint32W(dc, caption.as_ptr(), (caption.len() - 1) as i32, &mut size);
                SelectObject(dc, old);
                ReleaseDC(label, dc);
                assert!(size.cx > 0 && size.cx <= bounds.right - bounds.left);
            }
            window.command(dot::VIEW);
            assert!(!checked(view) && !checked(send));
            assert_eq!(IsWindowEnabled(send), 0);
            window.command(dot::VIEW);
            assert!(checked(view) && !checked(send));
            assert_eq!(
                dot::Access::restore(&window.form.directory),
                dot::Access::View
            );
            window.command(dot::VIEW);
            window.command(QUIT);
            window.command(ACCEPT);
        })
        .unwrap();
    }

    #[test]
    #[ignore = "需要 Windows 交互桌面；使用模拟附件统计，不访问真实上传目录"]
    fn attachments_require_confirmation_and_preserve_configuration_drafts() {
        let root = tempfile::tempdir().unwrap();
        seed_settings(root.path(), "127.0.0.1");
        run_initialized(root.path().to_owned(), false, |window| unsafe {
            window.command(SETTINGS);
            window.command(attachments::NAV);
            assert!(window.visual.page == visual::Page::Attachments);
            let clear = GetDlgItem(window.hwnd, attachments::CLEAR as i32);
            assert_ne!(IsWindowVisible(clear), 0);
            assert_eq!(IsWindowEnabled(clear), 0);
            // 注入展示用快照，取消按钮和返回键都不能发起清理或改变选中的保留期。
            window.upload_status = UploadStatus {
                directory: root.path().to_string_lossy().into_owned(),
                summary: "2 个附件 · 4.50 MiB".into(),
                can_clear: true,
                ..UploadStatus::default()
            };
            window.layout();
            assert_ne!(IsWindowEnabled(clear), 0);
            for id in [
                attachments::CLEAR,
                attachments::WEEK,
                attachments::MONTH,
                attachments::QUARTER,
            ] {
                window.command(id);
                assert!(window.visual.page == visual::Page::Confirm(id));
                window.command(DISMISS);
                assert!(window.visual.page == visual::Page::Attachments);
                assert_eq!(window.upload_status.days, 0);
                assert!(window.upload_status.can_clear);
            }
            window.command(BACK);
            assert!(window.visual.page == visual::Page::Preferences);
            window.command(CONFIG);
            let port = GetDlgItem(window.hwnd, form::PORT as i32);
            SetWindowTextW(port, wide("4321").as_ptr());
            window.command(attachments::NAV);
            assert!(window.visual.page == visual::Page::Confirm(attachments::NAV));
            window.command(DISMISS);
            assert_eq!(text(port), "4321");
            window.command(attachments::NAV);
            window.command(ACCEPT);
            assert!(window.visual.page == visual::Page::Attachments);
            window.command(QUIT);
            window.command(ACCEPT);
        })
        .unwrap();
    }

    #[test]
    #[ignore = "需要 Windows 交互桌面；仅检查隔离窗口的返回入口"]
    fn configuration_confirms_discard_and_cancel_preserves_draft() {
        let root = tempfile::tempdir().unwrap();
        seed_settings(root.path(), "127.0.0.1");
        run_initialized(root.path().to_owned(), false, |window| unsafe {
            let back = GetDlgItem(window.hwnd, BACK as i32);
            assert_eq!(text(GetDlgItem(window.hwnd, HOME as i32)), "返回连接");
            assert_eq!(IsWindowVisible(back), 0, "连接属于一级页面");
            assert!(
                GetDlgItem(window.hwnd, 111).is_null() && GetDlgItem(window.hwnd, 212).is_null(),
                "不创建运行记录入口或内容区"
            );
            window.command(SETTINGS);
            assert_eq!(IsWindowVisible(back), 0, "偏好设置属于一级页面");
            window.command(BACK);
            assert!(
                window.visual.page == visual::Page::Connection,
                "偏好设置返回连接窗口"
            );
            window.command(CONFIG);
            // 三个字段都由当前窗口直接编辑。加载后无修改，保存按钮保持禁用。
            for id in [form::HOST, form::PORT, form::PASSWORD] {
                assert_ne!(IsWindowEnabled(GetDlgItem(window.hwnd, id as i32)), 0);
            }
            assert!(!form::changed(window));
            assert_eq!(
                IsWindowEnabled(GetDlgItem(window.hwnd, form::SAVE as i32)),
                0
            );
            // 每个字段单独改动都应进入草稿状态，恢复原值后不应再触发放弃更改提示。
            for (id, value) in [
                (form::HOST, "0.0.0.0"),
                (form::PORT, "1234"),
                (form::PASSWORD, ""),
            ] {
                let field = GetDlgItem(window.hwnd, id as i32);
                let before = text(field);
                SetWindowTextW(field, wide(value).as_ptr());
                assert!(form::changed(window));
                SetWindowTextW(field, wide(before).as_ptr());
                assert!(!form::changed(window));
            }
            // 直接检查实际 HWND 的可见状态：没有返回按钮、被隐藏或切错页面都会失败。
            assert!(
                !back.is_null() && IsWindowVisible(back) != 0,
                "编辑连接配置缺少可见返回入口"
            );
            SetWindowTextW(
                GetDlgItem(window.hwnd, form::PORT as i32),
                wide("4321").as_ptr(),
            );
            window.command(form::REVEAL);
            window.command(BACK);
            assert!(
                window.visual.page == visual::Page::Confirm(BACK),
                "未保存输入应等待确认"
            );
            window.command(DISMISS);
            assert_eq!(
                text(GetDlgItem(window.hwnd, form::PORT as i32)),
                "4321",
                "返回后应保留未保存输入"
            );
            assert_ne!(
                SendMessageW(
                    GetDlgItem(window.hwnd, form::PASSWORD as i32),
                    EM_GETPASSWORDCHAR,
                    0,
                    0
                ),
                0,
                "离开配置页面应重新遮挡口令"
            );
            assert_eq!(text(back), "取消");
            assert!(!GetPropW(
                GetDlgItem(window.hwnd, CONFIG as i32),
                wide("remote-selected").as_ptr()
            )
            .is_null());
            for id in [HOME, SETTINGS] {
                assert_ne!(IsWindowVisible(GetDlgItem(window.hwnd, id as i32)), 0);
            }
            assert!(window.visual.page == visual::Page::Configuration);
            assert_eq!(text(GetDlgItem(window.hwnd, form::PORT as i32)), "4321");
            assert_eq!(
                GetNextDlgTabItem(
                    window.hwnd,
                    GetDlgItem(window.hwnd, form::PASSWORD as i32),
                    0
                ),
                GetDlgItem(window.hwnd, form::REVEAL as i32),
                "Tab 顺序应与字段的视觉顺序一致"
            );
            window.command(HOME);
            window.command(ACCEPT);
            assert_eq!(IsWindowVisible(back), 0);
            window.command(BACK);
            assert!(
                window.visual.page == visual::Page::Connection,
                "连接页的返回命令不应跳转"
            );
            window.command(SETTINGS);
            window.command(BACK);
            assert!(
                window.visual.page == visual::Page::Connection,
                "设置返回首页"
            );
            // 枚举原生按钮，确保新加控件也进入统一图标体系，而非仅给几个主按钮装饰。
            let mut child = GetWindow(window.hwnd, GW_CHILD);
            while !child.is_null() {
                let mut class = [0u16; 32];
                let count = GetClassNameW(child, class.as_mut_ptr(), 32);
                if String::from_utf16_lossy(&class[..count as usize]) == "Button" {
                    assert!(
                        visual::button_icon(GetDlgCtrlID(child) as usize, child).is_some(),
                        "按钮缺少图标"
                    );
                    assert!(!text(child).is_empty(), "带图标的按钮仍需保留可访问名称");
                }
                child = GetWindow(child, GW_HWNDNEXT);
            }
            window.command(QUIT);
            window.command(ACCEPT);
        })
        .unwrap();
    }

    #[test]
    #[ignore = "需要 Windows 交互桌面；使用合成故障与确认通道，不重启真实 Codex"]
    fn connection_card_handles_fault_repair_and_optional_update_inline() {
        let (captured, result) = mpsc::sync_channel(1);
        run_isolated(false, |window| unsafe {
            let (stop, _) = tokio::sync::watch::channel(false);
            window.stop = Some(stop);
            let (reply, response) = mpsc::sync_channel(1);
            window
                .sender
                .send(Event::Confirm {
                    reason: "Codex App 尚未建立共享连接，请修复后重试。".into(),
                    reply,
                })
                .unwrap();
            window.poll();
            assert!(window.connection.phase == connection::Phase::Fault);
            assert!(window.connection.fault() && !window.connection.animated());
            assert_ne!(IsWindowVisible(GetDlgItem(window.hwnd, REPAIR as i32)), 0);
            let hwnd = window.hwnd as usize;
            let sender = window.sender.clone();
            let directory = Path::new(env!("CARGO_MANIFEST_DIR")).join(".tmp");
            std::thread::spawn(move || {
                std::thread::sleep(std::time::Duration::from_millis(350));
                let checked = std::panic::catch_unwind(|| {
                    let hwnd = hwnd as HWND;
                    screenshot(hwnd, &directory.join("host-gui-connection-fault.png"));
                    assert!(matches!(
                        response.try_recv(),
                        Err(mpsc::TryRecvError::Empty)
                    ));
                    fixture_command(hwnd, REPAIR);
                    assert!(text(GetDlgItem(hwnd, 204)).contains("确认"));
                    assert!(text(GetDlgItem(hwnd, 205)).contains("中断"));
                    screenshot(hwnd, &directory.join("host-gui-repair-confirm.png"));
                    fixture_command(hwnd, CANCEL_REPAIR);
                    assert!(text(GetDlgItem(hwnd, 204)).contains("修复"));
                    assert!(
                        matches!(response.try_recv(), Err(mpsc::TryRecvError::Empty)),
                        "取消不能同意桌面重启"
                    );
                    fixture_command(hwnd, REPAIR);
                    fixture_command(hwnd, CONFIRM_REPAIR);
                    assert!(response
                        .recv_timeout(std::time::Duration::from_secs(1))
                        .unwrap());
                    assert!(text(GetDlgItem(hwnd, 204)).contains("正在修复"));
                    assert_eq!(
                        IsWindowEnabled(GetDlgItem(hwnd, REPAIR as i32)),
                        0,
                        "修复不能重复提交"
                    );
                    screenshot(hwnd, &directory.join("host-gui-connection-repairing.png"));
                    sender
                        .send(Event::Ready(vec![
                            "http://127.0.0.1:3210/#token=isolated-repair-fixture".into(),
                        ]))
                        .unwrap();
                    let deadline = std::time::Instant::now() + std::time::Duration::from_secs(3);
                    while IsWindowEnabled(GetDlgItem(hwnd, COPY as i32)) == 0 {
                        assert!(
                            std::time::Instant::now() < deadline,
                            "修复完成未恢复连接操作"
                        );
                        std::thread::sleep(std::time::Duration::from_millis(10));
                    }
                    assert_ne!(
                        IsWindowEnabled(GetDlgItem(hwnd, QR as i32)),
                        0,
                        "回环地址也应允许点击显示二维码"
                    );
                    screenshot(hwnd, &directory.join("host-gui-local-qr.png"));
                    sender.send(Event::UpdateAvailable).unwrap();
                    let deadline = std::time::Instant::now() + std::time::Duration::from_secs(3);
                    while IsWindowVisible(GetDlgItem(hwnd, REPAIR as i32)) == 0 {
                        assert!(std::time::Instant::now() < deadline);
                        std::thread::sleep(std::time::Duration::from_millis(10));
                    }
                    assert_eq!(text(GetDlgItem(hwnd, REPAIR as i32)), "更新连接");
                    assert_ne!(
                        IsWindowEnabled(GetDlgItem(hwnd, COPY as i32)),
                        0,
                        "可选更新不得阻止正常连接"
                    );
                    screenshot(hwnd, &directory.join("host-gui-connection-update.png"));
                    fixture_command(hwnd, REPAIR);
                    let dpi = GetDpiForWindow(hwnd) as i32;
                    SetWindowPos(
                        hwnd,
                        null_mut(),
                        0,
                        0,
                        800 * dpi / 96,
                        660 * dpi / 96,
                        SWP_NOMOVE | SWP_NOZORDER,
                    );
                    screenshot(hwnd, &directory.join("host-gui-repair-confirm-compact.png"));
                    fixture_command(hwnd, BACK);
                    assert_eq!(
                        text(GetDlgItem(hwnd, REPAIR as i32)),
                        "更新连接",
                        "Esc/返回应取消当前卡片确认"
                    );
                });
                let _ = captured.send(checked.is_ok());
                let _ = sender.send(Event::Finished(Ok(())));
                PostMessageW(hwnd as HWND, WM_COMMAND, QUIT, 0);
                PostMessageW(hwnd as HWND, WM_COMMAND, ACCEPT, 0);
            });
        })
        .unwrap();
        assert!(
            result
                .recv_timeout(std::time::Duration::from_secs(3))
                .unwrap(),
            "卡片内连接修复验收失败"
        );
    }

    #[test]
    #[ignore = "需要 Windows 交互桌面；只模拟等待桌面退出和停止信号，不启动或关闭 ChatGPT"]
    fn desktop_exit_wait_resumes_or_cancels_only_the_current_repair() {
        use connection::Phase;
        run_isolated(false, |window| unsafe {
            let cancel = GetDlgItem(window.hwnd, CANCEL_REPAIR as i32);
            let mut previous = None;
            // 三次模拟修复分别让桌面自行退出、点击取消和按 Esc（统一转成 BACK）。
            // 手动投递事件，避免启动真实服务或向任何外部窗口发送消息。
            for action in [None, Some(CANCEL_REPAIR), Some(BACK)] {
                let (stop, service) = tokio::sync::watch::channel(false);
                window.stop = Some(stop);
                let (reply, response) = mpsc::sync_channel(1);
                window
                    .sender
                    .send(Event::Confirm {
                        reason: "等待恢复共享连接".into(),
                        reply,
                    })
                    .unwrap();
                window.poll();
                window.command(REPAIR);
                assert_eq!(text(cancel), "取消");
                window.command(CONFIRM_REPAIR);
                assert!(response.try_recv().unwrap());
                if let Some(old) = previous.take() {
                    // 上轮自然结束时停止位仍为 false，必须通过通道关闭识别旧消息。
                    window.sender.send(Event::ExitWait(true, old)).unwrap();
                    window.poll();
                }
                assert!(window.connection.phase == Phase::Repairing);
                window
                    .sender
                    .send(Event::ExitWait(true, service.clone()))
                    .unwrap();
                window.poll();
                assert!(window.connection.phase == Phase::WaitingForExit);
                assert_ne!(IsWindowVisible(window.detail), 0);
                let message = text(window.detail);
                for hint in ["Ctrl+Q", "托盘", "自动重连"] {
                    assert!(message.contains(hint), "缺少退出提示 {hint}");
                }
                assert_eq!(text(cancel), "取消等待");
                assert_ne!(IsWindowVisible(cancel), 0);
                assert_ne!(IsWindowEnabled(cancel), 0);
                assert_eq!(
                    IsWindowEnabled(GetDlgItem(window.hwnd, CONFIRM_REPAIR as i32)),
                    0
                );
                if let Some(command) = action {
                    window.command(command);
                    assert!(*service.borrow());
                    window
                        .sender
                        .send(Event::ExitWait(false, service.clone()))
                        .unwrap();
                    window.poll();
                    assert!(window.connection.phase == Phase::Stopping);
                } else {
                    window
                        .sender
                        .send(Event::ExitWait(false, service.clone()))
                        .unwrap();
                    window.poll();
                    // 按钮已撤下；晚到的点击不能停止正在恢复的服务。
                    window.command(CANCEL_REPAIR);
                    assert!(window.connection.phase == Phase::Repairing);
                    window
                        .sender
                        .send(Event::Ready(vec!["http://127.0.0.1:3210/".into()]))
                        .unwrap();
                    window
                        .sender
                        .send(Event::ExitWait(true, service.clone()))
                        .unwrap();
                    window.poll();
                    assert!(window.connection.phase == Phase::Ready);
                    assert!(!*service.borrow());
                }
                assert_eq!(text(cancel), "取消");
                assert_eq!(IsWindowVisible(cancel), 0);
                window.sender.send(Event::Finished(Ok(()))).unwrap();
                window.poll();
                assert!(window.connection.phase == Phase::Stopped);
                assert!(window.worker.is_none());
                previous = Some(service);
            }
            window.command(QUIT);
            window.command(ACCEPT);
        })
        .unwrap();
    }

    #[test]
    #[ignore = "需要 Windows 交互桌面；验证等待修复确认时仍可停止服务"]
    fn stopping_a_pending_connection_repair_declines_restart_without_deadlock() {
        run_isolated(true, |window| unsafe {
            let (stop, _) = tokio::sync::watch::channel(false);
            window.stop = Some(stop);
            let (reply, response) = mpsc::sync_channel(1);
            window
                .sender
                .send(Event::Confirm {
                    reason: "等待恢复共享连接".into(),
                    reply,
                })
                .unwrap();
            window.poll();
            window.request_stop();
            assert!(!response
                .recv_timeout(std::time::Duration::from_secs(1))
                .unwrap());
            window
                .sender
                .send(Event::Finished(Err(AppError::internal(
                    "用户已保留当前桌面",
                ))))
                .unwrap();
            window.poll();
            assert!(
                window.connection.phase == connection::Phase::Stopped,
                "主动停止不应再次显示故障"
            );
            window.command(QUIT);
            window.command(ACCEPT);
        })
        .unwrap();
    }

    #[test]
    #[ignore = "需要 Windows 交互桌面；验证意外退出会释放等待确认的工作线程"]
    fn unexpected_exit_declines_a_pending_inline_repair() {
        use std::sync::{
            atomic::{AtomicBool, Ordering},
            Arc,
        };
        let declined = Arc::new(AtomicBool::new(false));
        let checked = declined.clone();
        run_isolated(true, |window| unsafe {
            let (stop, _) = tokio::sync::watch::channel(false);
            window.stop = Some(stop);
            let (reply, response) = mpsc::sync_channel(1);
            window
                .sender
                .send(Event::Confirm {
                    reason: "等待确认修复".into(),
                    reply,
                })
                .unwrap();
            window.poll();
            window.worker = Some(std::thread::spawn(move || {
                checked.store(
                    matches!(
                        response.recv_timeout(std::time::Duration::from_secs(2)),
                        Ok(false)
                    ),
                    Ordering::SeqCst,
                );
            }));
            PostMessageW(window.hwnd, WM_QUIT, 0, 0);
        })
        .unwrap();
        assert!(
            declined.load(Ordering::SeqCst),
            "UI 消失后不能让工作线程继续等待修复确认"
        );
    }

    #[test]
    #[ignore = "需要 Windows 交互桌面；用真实按钮绘制记录检测悬停时的中间帧"]
    fn hover_paint_publishes_one_complete_button_frame() {
        let mut records = Vec::<u32>::new();
        let mut erasure = Vec::<u32>::new();
        let mut selector_records = Vec::<u32>::new();
        // 增强型图元文件记录对目标表面的实际绘制命令；内存缓冲不会把中间命令暴露给它。
        // 该检查能发现先清空背景、再画图标和文字的可见中间帧，而不依赖屏幕录制的采样时机。
        unsafe extern "system" fn record(
            _dc: HDC,
            _table: *const HANDLETABLE,
            item: *const ENHMETARECORD,
            _count: i32,
            data: LPARAM,
        ) -> i32 {
            (*(data as *mut Vec<u32>)).push((*item).iType);
            1
        }
        run_isolated(true, |window| unsafe {
            // 新首页在准备完成前完全隐藏连接控件。注入假连接后，才有真实按钮尺寸供整帧检查。
            window.addresses =
                vec!["http://192.168.1.100:3210/#token=synthetic-hover-fixture".into()];
            connection::ready(window);
            let button = window.copy;
            let mut bounds: RECT = std::mem::zeroed();
            GetClientRect(button, &mut bounds);
            assert!(bounds.right > 0 && bounds.bottom > 0);
            EnableWindow(button, 1);
            SendMessageW(button, WM_MOUSEMOVE, 0, 0);
            SendMessageW(button, WM_TIMER, 9, 0);
            let mut rect: RECT = std::mem::zeroed();
            GetClientRect(button, &mut rect);
            let reference = GetDC(button);
            let dc = CreateEnhMetaFileW(reference, null(), null(), null());
            assert!(!dc.is_null());
            let item = DRAWITEMSTRUCT {
                CtlType: ODT_BUTTON,
                CtlID: COPY as u32,
                itemAction: ODA_DRAWENTIRE,
                hwndItem: button,
                hDC: dc,
                rcItem: rect,
                ..std::mem::zeroed()
            };
            visual::draw_item(&item);
            let metafile = CloseEnhMetaFile(dc);
            assert!(!metafile.is_null());
            EnumEnhMetaFile(
                null_mut(),
                metafile,
                Some(record),
                (&mut records as *mut Vec<u32>).cast(),
                null(),
            );
            DeleteEnhMetaFile(metafile);
            // 原生按钮可能在 WM_DRAWITEM 前单独擦背景，也必须检查这条独立路径。
            let erase_dc = CreateEnhMetaFileW(reference, null(), null(), null());
            SendMessageW(button, WM_ERASEBKGND, erase_dc as usize, 0);
            let erase_frame = CloseEnhMetaFile(erase_dc);
            EnumEnhMetaFile(
                null_mut(),
                erase_frame,
                Some(record),
                (&mut erasure as *mut Vec<u32>).cast(),
                null(),
            );
            DeleteEnhMetaFile(erase_frame);
            // 地址选择器也会接收悬停，沿实际 WM_PRINTCLIENT 路径检查同样的整帧保证。
            let selector_dc = CreateEnhMetaFileW(reference, null(), null(), null());
            SendMessageW(window.combo, WM_PRINTCLIENT, selector_dc as usize, 0);
            let selector_frame = CloseEnhMetaFile(selector_dc);
            EnumEnhMetaFile(
                null_mut(),
                selector_frame,
                Some(record),
                (&mut selector_records as *mut Vec<u32>).cast(),
                null(),
            );
            DeleteEnhMetaFile(selector_frame);
            ReleaseDC(button, reference);
            window.command(QUIT);
            window.command(ACCEPT);
        })
        .unwrap();
        let text_writes = records
            .iter()
            .filter(|&&kind| kind == EMR_EXTTEXTOUTW)
            .count();
        assert_eq!(
            text_writes, 0,
            "悬停帧把文字直接画到可见表面，背景与文字之间会出现不完整帧：{records:?}"
        );
        assert_eq!(
            records.iter().filter(|&&kind| kind == EMR_BITBLT).count(),
            1,
            "完整按钮应一次性提交到目标表面"
        );
        assert_eq!(
            erasure,
            vec![EMR_HEADER, EMR_EOF],
            "按钮不应在完整帧之前单独擦背景"
        );
        assert!(
            !selector_records.contains(&EMR_EXTTEXTOUTW),
            "地址选择器悬停也不应逐步输出文字"
        );
        assert_eq!(
            selector_records
                .iter()
                .filter(|&&kind| kind == EMR_BITBLT)
                .count(),
            1
        );
    }

    #[test]
    #[ignore = "需要 Windows 交互桌面；检查快速悬停切换和迟到的动画定时器"]
    fn hover_animation_stays_settled_when_timer_messages_arrive_late() {
        let mut settled = Vec::new();
        let mut positions = Vec::new();
        run_isolated(true, |window| unsafe {
            let button = GetDlgItem(window.hwnd, SETTINGS as i32);
            // 只修改测试控件的动效偏好，不改变用户 Windows 的减少动画设置。
            SetPropW(button, wide("remote-motion").as_ptr(), 1usize as HANDLE);
            let mut rect: RECT = std::mem::zeroed();
            GetWindowRect(button, &mut rect);
            positions.push((rect.left, rect.top, rect.right, rect.bottom));
            for _ in 0..12 {
                SendMessageW(button, WM_MOUSEMOVE, 0, 0);
                SendMessageW(button, WM_TIMER, 9, 0);
                SendMessageW(button, WM_MOUSELEAVE, 0, 0);
                SendMessageW(button, WM_TIMER, 9, 0);
            }
            SendMessageW(button, WM_MOUSEMOVE, 0, 0);
            for _ in 0..8 {
                SendMessageW(button, WM_TIMER, 9, 0);
            }
            settled.push(GetPropW(button, wide("remote-hover").as_ptr()) as usize);
            // KillTimer 不会撤回已经到达的消息；迟到的同一帧不得把 100% 倒退到 86%。
            for _ in 0..4 {
                SendMessageW(button, WM_TIMER, 9, 0);
                settled.push(GetPropW(button, wide("remote-hover").as_ptr()) as usize);
                GetWindowRect(button, &mut rect);
                positions.push((rect.left, rect.top, rect.right, rect.bottom));
            }
            window.command(QUIT);
            window.command(ACCEPT);
        })
        .unwrap();
        assert_eq!(
            settled,
            vec![100; 5],
            "悬停动画已经完成后又倒退，颜色会突然跳动"
        );
        assert!(
            positions.windows(2).all(|pair| pair[0] == pair[1]),
            "悬停不能改变按钮位置或尺寸"
        );
    }

    #[test]
    #[ignore = "需要 Windows 交互桌面；仅使用隔离配置与假服务停止信号"]
    fn saving_configuration_waits_for_persistence_before_stopping_the_service() {
        let root = tempfile::tempdir().unwrap();
        seed_settings(root.path(), "127.0.0.1");
        let listener = std::net::TcpListener::bind("127.0.0.1:0").unwrap();
        let target_port = listener.local_addr().unwrap().port();
        drop(listener);
        run_initialized(root.path().to_owned(), true, |window| unsafe {
            let (stop, receiver) = tokio::sync::watch::channel(false);
            window.stop = Some(stop);
            window.form.current_endpoint = Some(("127.0.0.1".into(), 3210));
            form::load(window, false);
            SetWindowTextW(
                GetDlgItem(window.hwnd, form::PORT as i32),
                wide(target_port.to_string()).as_ptr(),
            );
            form::command(window, form::SAVE);
            assert!(window.visual.page == visual::Page::Confirm(form::SAVE));
            assert!(!*receiver.borrow(), "确认前不得停止服务");
            window.command(ACCEPT);
            assert!(window.form.phase == form::Phase::Saving);
            assert!(!*receiver.borrow(), "保存完成前必须保留旧服务");
            // 连续点击和托盘启停均不能插入第二个操作，避免停止后又启动出重复线程。
            window.command(form::SAVE);
            window.command(START);
            window.command(STOP);
            assert!(!*receiver.borrow());
            let deadline = std::time::Instant::now() + std::time::Duration::from_secs(3);
            while window.form.save_worker.is_some() {
                assert!(std::time::Instant::now() < deadline, "后台保存超时");
                std::thread::sleep(std::time::Duration::from_millis(10));
                window.poll();
            }
            let saved = read_settings(root.path()).values;
            assert_eq!(saved.port, target_port);
            assert_eq!(saved.host, "127.0.0.1");
            assert_eq!(saved.password.as_deref(), Some("fixture-password-2026"));
            assert!(*receiver.borrow(), "保存成功后应请求旧服务停止");
            assert!(window.form.phase == form::Phase::Restarting && window.form.restart_requested);
            assert_eq!(IsWindowEnabled(window.start), 0);
            assert_eq!(IsWindowEnabled(window.stop_button), 0);
            // 此测试不连接真实 Codex；退出分支取消待重启，并等待假服务完成。
            window.closing = true;
            window.form.restart_requested = false;
            window.sender.send(Event::Finished(Ok(()))).unwrap();
            window.poll();
        })
        .unwrap();
    }

    unsafe fn text(hwnd: HWND) -> String {
        let mut buffer = vec![0u16; GetWindowTextLengthW(hwnd) as usize + 1];
        let length = GetWindowTextW(hwnd, buffer.as_mut_ptr(), buffer.len() as i32);
        String::from_utf16_lossy(&buffer[..length as usize])
    }

    /// 通过本程序窗口的 WM_PRINT 绘制截图，不抓取其他应用或用户桌面。
    unsafe fn screenshot(hwnd: HWND, path: &Path) {
        #[link(name = "user32")]
        extern "system" {
            fn PrintWindow(hwnd: HWND, dc: HDC, flags: u32) -> i32;
        }
        let mut rect: RECT = std::mem::zeroed();
        GetWindowRect(hwnd, &mut rect);
        let width = rect.right - rect.left;
        let height = rect.bottom - rect.top;
        let screen = GetDC(hwnd);
        let dc = CreateCompatibleDC(screen);
        let bitmap = CreateCompatibleBitmap(screen, width, height);
        let previous = SelectObject(dc, bitmap);
        RedrawWindow(
            hwnd,
            null(),
            null_mut(),
            RDW_INVALIDATE | RDW_ALLCHILDREN | RDW_UPDATENOW,
        );
        assert_ne!(PrintWindow(hwnd, dc, PW_RENDERFULLCONTENT), 0);
        SelectObject(dc, previous);
        let mut info: BITMAPINFO = std::mem::zeroed();
        info.bmiHeader = BITMAPINFOHEADER {
            biSize: std::mem::size_of::<BITMAPINFOHEADER>() as u32,
            biWidth: width,
            biHeight: -height,
            biPlanes: 1,
            biBitCount: 32,
            biCompression: BI_RGB,
            ..std::mem::zeroed()
        };
        let mut pixels = vec![0u8; width as usize * height as usize * 4];
        assert_ne!(
            GetDIBits(
                dc,
                bitmap,
                0,
                height as u32,
                pixels.as_mut_ptr().cast(),
                &mut info,
                DIB_RGB_COLORS
            ),
            0
        );
        for pixel in pixels.chunks_exact_mut(4) {
            pixel.swap(0, 2);
            pixel[3] = 255;
        }
        image::RgbaImage::from_raw(width as u32, height as u32, pixels)
            .unwrap()
            .save(path)
            .unwrap();
        DeleteObject(bitmap);
        DeleteDC(dc);
        ReleaseDC(hwnd, screen);
    }

    #[test]
    fn startup_quotes_paths_and_never_contains_credentials() {
        // 带空格、中文及 & 的路径保持为一个程序参数，启动时不会经过 shell 解释。
        let command = autostart_command(Path::new(r"C:\用户目录\Remote & Codex\codex-remote.exe"));
        assert_eq!(
            command,
            "\"C:\\用户目录\\Remote & Codex\\codex-remote.exe\" --tray"
        );
        assert!(!command.contains("password"));
    }

    #[test]
    fn brand_icon_uses_the_requested_physical_resolution() {
        // 150% 和 200% 缩放必须生成原生物理尺寸的位图，不能再放大固定 40 像素图标。
        unsafe {
            for size in [16, 48, 72, 96] {
                let icon = brand_icon(size).unwrap();
                let mut info: ICONINFO = std::mem::zeroed();
                assert_ne!(GetIconInfo(icon, &mut info), 0);
                let mut bitmap: BITMAP = std::mem::zeroed();
                assert_ne!(
                    GetObjectW(
                        info.hbmColor,
                        std::mem::size_of::<BITMAP>() as i32,
                        (&mut bitmap as *mut BITMAP).cast()
                    ),
                    0
                );
                assert_eq!(
                    (bitmap.bmWidth, bitmap.bmHeight),
                    (size as i32, size as i32)
                );
                DeleteObject(info.hbmColor);
                DeleteObject(info.hbmMask);
                DestroyIcon(icon);
            }
        }
    }
}
