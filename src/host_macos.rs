//! AppKit 在主线程显示窗口，工作线程与 Windows 窗口一样只运行共享的 Rust 主机。
//! JSON 只用于进程内跨越 C 接口。连接配置由主机设置模块处理，原生偏好留在 AppKit。
use super::{host_links, host_settings, run_host_worker, HostUi, InitialState};
use base64::{engine::general_purpose::STANDARD, Engine};
use codex_remote::{
    connection_qr::{custom_connection_link, normalize_access_address, ConnectionQr},
    desktop::RestartPrompt,
    uploads::{UploadCommand, UploadManager},
};
use image::{codecs::png::PngEncoder, ExtendedColorType, ImageEncoder};
use serde::Deserialize;
use serde_json::{json, Value};
use std::{
    cell::RefCell,
    ffi::{c_char, CStr, CString},
    path::PathBuf,
    sync::mpsc,
};
use tokio::sync::watch;

#[derive(Deserialize)]
#[serde(tag = "action", rename_all = "lowercase")]
enum Action {
    Start,
    Stop,
    Quit,
    Confirm {
        allow: bool,
    },
    Update,
    Retry,
    Poll,
    Select {
        index: usize,
    },
    Custom {
        address: String,
    },
    Settings,
    Uploads {
        #[serde(flatten)]
        command: UploadCommand,
    },
    Validate(host_settings::Draft),
    Save(host_settings::Draft),
}

enum Event {
    Endpoint(String, u16),
    Uploads(UploadManager),
    Ready(Vec<String>),
    // 登录检查只传预设文案。原始 RPC 响应、账号或错误详情不能进入窗口状态。
    Notice(&'static str),
    Confirm(String, mpsc::SyncSender<bool>),
    UpdateAvailable(String),
    Finished(codex_remote::error::Result<()>),
}

#[derive(PartialEq)]
enum AfterStop {
    Idle,
    Restart,
    Update,
    Quit,
}

struct Controller {
    directory: PathBuf,
    uploads: Option<UploadManager>,
    document: Option<host_settings::Document>,
    endpoint: Option<(String, u16)>,
    events: mpsc::Receiver<Event>,
    sender: mpsc::Sender<Event>,
    stop: Option<watch::Sender<bool>>,
    pending: Option<mpsc::SyncSender<bool>>,
    update_reason: Option<String>,
    notice: Option<&'static str>,
    after_stop: AfterStop,
    links: Vec<String>,
    custom: Option<String>,
    selected: Option<String>,
    update: Option<Value>,
}

impl Controller {
    fn new(directory: PathBuf) -> Self {
        let (sender, events) = mpsc::channel();
        let custom = host_links::load(&directory).unwrap_or_default();
        Self {
            directory,
            uploads: None,
            sender,
            events,
            custom: custom.clone(),
            selected: custom,
            document: None,
            endpoint: None,
            stop: None,
            pending: None,
            update_reason: None,
            notice: None,
            after_stop: AfterStop::Idle,
            links: Vec::new(),
            update: None,
        }
    }

    /// 只有首次启动读取迁移结果。旧版诊断模式或迁移失败时先显示主机窗口，
    /// 等待用户主动启动或检查设置，不在 AppKit 启动回调中绕过该状态再次连接。
    fn initialize(&mut self, initial: InitialState) {
        self.update = Some(match initial {
            InitialState::Start => return self.start(false),
            InitialState::Stopped => json!({
                "phase":"stopped",
                "message":"上次未启动主机服务。确认连接配置后，点击启动服务即可扫码连接。"
            }),
            InitialState::Error(message) => json!({
                "phase":"error","message":message,"initial":true
            }),
        });
    }

    fn start(&mut self, update_approved: bool) {
        if self.stop.is_some() {
            return;
        }
        self.update = Some(if update_approved {
            json!({"phase":"repairing","message":"正在更新共享连接，完成后会自动连接。"})
        } else {
            json!({"phase":"starting","message":"正在检查 Codex App 和本机网络。"})
        });
        let (stop, shutdown) = watch::channel(false);
        self.stop = Some(stop);
        // 重启后重新读取同一用户目录，确保原生配置页保存的三项设置立即生效。
        let directory = self.directory.clone();
        let sender = self.sender.clone();
        std::thread::spawn(move || {
            let ready = sender.clone();
            let confirm = sender.clone();
            let notice = sender.clone();
            let ui = HostUi {
                shutdown,
                notice: Box::new(move |message| {
                    let _ = notice.send(Event::Notice(message));
                }),
                ready: Box::new(move |links, manager| {
                    let _ = ready.send(Event::Uploads(manager));
                    let _ = ready.send(Event::Ready(links));
                }),
                confirm: Box::new(move |prompt| answer_prompt(&confirm, prompt, update_approved)),
            };
            let result = run_host_worker(&directory, ui, |host, port| {
                let _ = sender.send(Event::Endpoint(host, port));
            });
            let _ = sender.send(Event::Finished(result));
        });
    }

    fn stop(&mut self, next: AfterStop) {
        self.uploads = None;
        self.after_stop = next;
        self.links.clear();
        self.update_reason = None;
        self.notice = None;
        // 关闭确认通道等价于拒绝，退出时不能让工作线程永远等待弹窗。
        self.pending.take();
        if let Some(stop) = &self.stop {
            stop.send_replace(true);
            self.update = Some(json!({"phase":"stopping","message":"正在断开手机连接…"}));
        } else {
            self.finished(Ok(()));
        }
    }

    fn finished(&mut self, result: codex_remote::error::Result<()>) {
        self.uploads = None;
        self.stop = None;
        self.endpoint = None;
        self.links.clear();
        self.update_reason = None;
        self.notice = None;
        self.pending.take();
        // 旧服务已释放启动锁和端口，此时才能启动下一轮或通知 AppKit 退出。
        self.update = Some(
            match std::mem::replace(&mut self.after_stop, AfterStop::Idle) {
                AfterStop::Restart => return self.start(false),
                AfterStop::Update => return self.start(true),
                AfterStop::Quit => json!({"phase":"quit"}),
                AfterStop::Idle => match result {
                    Ok(()) => json!({"phase":"stopped","message":"启动服务后即可扫码连接。"}),
                    Err(error) => json!({"phase":"error","message":error.message,
                        "binding":error.code == "HOST_BIND_FAILED"}),
                },
            },
        );
    }

    fn poll(&mut self) -> Value {
        while let Ok(event) = self.events.try_recv() {
            let stopping = self.stop.as_ref().is_some_and(|stop| *stop.borrow());
            match event {
                Event::Finished(result) => self.finished(if stopping { Ok(()) } else { result }),
                _ if stopping => continue,
                Event::Endpoint(host, port) => self.endpoint = Some((host, port)),
                Event::Uploads(manager) => self.uploads = Some(manager),
                Event::UpdateAvailable(reason) => self.update_reason = Some(reason),
                Event::Notice(message) => {
                    // 登录状态与手机连接相互独立。链接尚未生成时仅暂存提示；
                    // 生成后随当前地址一起更新，不干扰重启确认或正在编辑的配置。
                    self.notice = (!message.is_empty()).then_some(message);
                    self.show_links();
                }
                Event::Confirm(reason, reply) => {
                    if codex_remote::recovery_enabled() {
                        let _ = reply.send(false);
                        continue;
                    }
                    self.pending = Some(reply);
                    self.update = Some(json!({"phase":"confirm","message":reason}));
                }
                Event::Ready(links) => {
                    self.links = links;
                    self.show_links();
                }
            }
        }
        // 附件统计可独立返回，不重建二维码，也不覆盖尚未交给 AppKit 的连接通知。
        let mut update = self.update.take().unwrap_or_else(|| json!({}));
        if let Some(status) = self.uploads.as_mut().and_then(UploadManager::changed) {
            update["uploads"] = json!(status);
        }
        update
    }

    fn show_links(&mut self) {
        let Some(first) = self.links.first() else {
            return;
        };
        let mapped = self
            .custom
            .as_ref()
            .and_then(|s| custom_connection_link(s, first).ok());
        let links: Vec<_> = self.links.iter().chain(mapped.iter()).collect();
        let addresses: Vec<_> = links
            .iter()
            .map(|s| normalize_access_address(s).unwrap_or_default())
            .collect();
        let index = self
            .selected
            .as_ref()
            .and_then(|base| addresses.iter().position(|s| s == base))
            .unwrap_or_else(|| host_links::preferred_link_index(&self.links));
        let link = links[index];
        self.update = Some(json!({
            "phase":"ready","addresses":addresses,"index":index,"link":link,
            "update":self.update_reason.as_deref().unwrap_or(""),
            "notice":self.notice.unwrap_or_default(),
            "qr":qr_png(link).unwrap_or_default(),"custom":self.custom.as_deref().unwrap_or("")
        }));
    }

    fn handle(&mut self, action: Action) -> Result<Value, String> {
        use host_settings::{preflight, Document};
        let preview_only = matches!(&action, Action::Validate(_));
        match action {
            Action::Poll => return Ok(self.poll()),
            Action::Uploads { command } => {
                let status = self
                    .uploads
                    .as_mut()
                    .map(|manager| manager.request(command))
                    .unwrap_or_default();
                return Ok(json!(status));
            }
            Action::Start => self.start(false),
            Action::Stop => self.stop(AfterStop::Idle),
            Action::Quit => self.stop(AfterStop::Quit),
            // 从正在等待修复的界面重试时，放弃旧的确认请求，重新检查当前桌面。
            // 点击重试并不意味着允许终止当前的 Codex App。
            Action::Retry if self.pending.is_some() => self.stop(AfterStop::Restart),
            Action::Retry => self.start(false),
            Action::Update => {
                if self.update_reason.is_none() || self.links.is_empty() {
                    return Err("当前没有可用的连接更新。".into());
                }
                self.stop(AfterStop::Update);
            }
            Action::Confirm { allow } => {
                if let Some(reply) = self.pending.take() {
                    let _ = reply.send(allow);
                    self.update = Some(
                        json!({"phase":"repairing","message":"等待桌面应用重新打开，完成后会自动连接。"}),
                    );
                }
            }
            Action::Custom { address } => {
                if self.links.is_empty() {
                    return Err("服务尚未就绪。".into());
                }
                let base = host_links::save(&self.directory, &address)?;
                self.custom = Some(base.clone());
                self.selected = Some(base);
                self.show_links();
            }
            Action::Select { index } => {
                self.selected = if index == self.links.len() {
                    self.custom.clone()
                } else {
                    self.links
                        .get(index)
                        .and_then(|link| normalize_access_address(link).ok())
                };
                self.show_links();
            }
            Action::Settings => {
                // 启动严格读取设置，只有用户打开编辑页时才允许用默认值恢复。
                // 损坏的原记录留在磁盘，等到用户核对并确认保存后再由 Document 替换。
                let doc = Document::for_editing(&self.directory).map_err(|e| e.message)?;
                let v = &doc.values;
                let mut values = json!({
                    "host":v.host, "port":v.port.to_string(),
                    "password":v.password.as_deref().unwrap_or(""),
                });
                if doc.needs_recovery() {
                    values["recovery"] = json!(true);
                }
                self.document = Some(doc);
                return Ok(values);
            }
            Action::Validate(draft) | Action::Save(draft) => {
                let doc = self.document.as_ref().ok_or("请重新打开连接设置。")?;
                let values = match doc.validate(&draft).and_then(|values| {
                    preflight(&values, self.endpoint.as_ref())?;
                    Ok(values)
                }) {
                    Ok(values) => values,
                    Err(e) => return Ok(json!({"error":e.message,"field":e.field})),
                };
                // 确认之前只做无副作用的字段校验和端口试占。确认后重新校验，
                // 防止弹窗停留期间有其他进程占用端口或修改同一份配置。
                if preview_only {
                    return Ok(json!({}));
                }
                doc.save(values).map_err(|e| e.message)?;
                self.document = None;
                self.stop(AfterStop::Restart);
            }
        }
        Ok(json!({}))
    }
}

/// 健康的旧连接先继续工作，更新入口随二维码一起显示。即使本次已明确同意
/// 可选更新，若检查发现故障导致需要重启，仍另行等待用户确认，不复用授权。
fn answer_prompt(
    sender: &mpsc::Sender<Event>,
    prompt: RestartPrompt<'_>,
    update_approved: bool,
) -> bool {
    match prompt {
        RestartPrompt::AdapterUpdate(_) if update_approved => true,
        RestartPrompt::AdapterUpdate(reason) => {
            let _ = sender.send(Event::UpdateAvailable(reason.into()));
            false
        }
        RestartPrompt::Required(reason) => {
            let (reply, receive) = mpsc::sync_channel(1);
            sender.send(Event::Confirm(reason.into(), reply)).is_ok()
                && receive.recv().unwrap_or(false)
        }
    }
}

// 保留四个模块的静区，整数倍放大避免二维码边缘模糊。仅在地址变化时编码。
fn qr_png(link: &str) -> Option<String> {
    let qr = ConnectionQr::new(link).ok()?;
    let width = qr.size() as usize + 8;
    let scale = 512usize.div_ceil(width);
    let side = width * scale;
    let mut pixels = vec![255; side * side];
    for y in 0..qr.size() {
        for x in 0..qr.size() {
            if qr.module(x, y) {
                let offset = ((y as usize + 4) * side + x as usize + 4) * scale;
                for row in 0..scale {
                    let start = offset + row * side;
                    pixels[start..start + scale].fill(0);
                }
            }
        }
    }
    let mut png = Vec::new();
    PngEncoder::new(&mut png)
        .write_image(&pixels, side as u32, side as u32, ExtendedColorType::L8)
        .ok()?;
    Some(STANDARD.encode(png))
}

thread_local! {
    static CONTROLLER: RefCell<Option<Controller>> = const { RefCell::new(None) };
}

pub(super) fn run(directory: PathBuf, tray: bool, initial: InitialState) {
    extern "C" {
        fn cr_restore_host_permissions();
        fn cr_run(tray: bool, version: *const c_char);
    }
    const VERSION: &str = concat!(env!("CARGO_PKG_VERSION"), "\0");
    // initialize 可能立即启动服务。先恢复本机权限，确保菜单栏启动、自动重启和首次
    // 客户端查询均与偏好页一致。原生代码按依赖关系同步设置查看和发送，不传递对象指针。
    unsafe { cr_restore_host_permissions() };
    let mut controller = Controller::new(directory);
    controller.initialize(initial);
    CONTROLLER.set(Some(controller));
    // AppKit 主循环只在本线程同步调用下列 C 接口。
    unsafe { cr_run(tray, VERSION.as_ptr().cast()) };
    CONTROLLER.set(None);
}

/// 仅供本机开关同步调用。权限变更无需修改连接配置或重启工作线程，
/// 也不通过远程请求暴露写入口。
#[no_mangle]
extern "C" fn cr_set_dot_enabled(enabled: bool) {
    codex_remote::set_dot_enabled(enabled);
}

// 授权仅来自 AppKit 本机开关，不能通过远程 API 修改。
#[no_mangle]
extern "C" fn cr_set_recovery_enabled(enabled: bool) {
    codex_remote::set_recovery_enabled(enabled);
    if enabled {
        // 从本机等待确认切换到手机诊断，不能把打开开关视为同意关闭应用。
        CONTROLLER.with_borrow_mut(|state| {
            if let Some(host) = state {
                host.pending.take();
            }
        });
    }
}

/// 发送权限单独授权。服务会令旧的 Dot 页面失效，避免已打开的只读页面自动变为可写。
#[no_mangle]
extern "C" fn cr_set_dot_send_enabled(enabled: bool) {
    codex_remote::set_dot_send_enabled(enabled);
}

/// 图片随可执行文件分发，菜单栏与主窗口都能在不依赖 .app 资源目录的情况下显示。
/// 返回指针指向静态只读切片，AppKit 不应释放它。索引与 CRArtwork 枚举一一对应。
#[no_mangle]
unsafe extern "C" fn cr_artwork(index: u8, length: *mut usize) -> *const u8 {
    let bytes: &[u8] = match index {
        0 => include_bytes!("../assets/brand/host-logo.png"),
        1 => include_bytes!("../assets/brand/host-day.png"),
        2 => include_bytes!("../assets/brand/host-night.png"),
        3 => include_bytes!("../assets/brand/host-day-idle.png"),
        4 => include_bytes!("../assets/brand/host-night-idle.png"),
        _ => &[],
    };
    unsafe { *length = bytes.len() };
    bytes.as_ptr()
}

#[no_mangle]
unsafe extern "C" fn cr_request(input: *const c_char) -> *mut c_char {
    // 输入由 AppKit 保持有效直到本次调用结束，返回值由 cr_free 回收。
    if input.is_null() {
        return std::ptr::null_mut();
    }
    let bytes = unsafe { CStr::from_ptr(input) }.to_bytes();
    let result = CONTROLLER
        .with_borrow_mut(|state| {
            let action = serde_json::from_slice(bytes).map_err(|_| "无法解析窗口操作。")?;
            state.as_mut().ok_or("主机未初始化。")?.handle(action)
        })
        .unwrap_or_else(|error| json!({"error":error}));
    CString::new(result.to_string())
        .expect("JSON 已转义空字符")
        .into_raw()
}

#[no_mangle]
unsafe extern "C" fn cr_free(response: *mut c_char) {
    if !response.is_null() {
        drop(unsafe { CString::from_raw(response) });
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn appkit_upload_commands_are_local_and_disabled_until_ready() {
        let root = tempfile::tempdir().unwrap();
        let mut host = Controller::new(root.path().into());
        for command in [
            json!({"action":"uploads", "command":"refresh"}),
            json!({"action":"uploads", "command":"retain", "days":30}),
            json!({"action":"uploads", "command":"clear", "revision":1}),
        ] {
            let view = host
                .handle(serde_json::from_value(command).unwrap())
                .unwrap();
            assert_eq!(view["canClear"], false);
            assert_eq!(view["directory"], "");
            assert_eq!(view["days"], 0);
        }
        assert!(
            serde_json::from_value::<Action>(json!({"action":"uploads", "command":"clear"}))
                .is_err()
        );
        assert!(!root.path().join(".runtime").exists());
    }

    #[test]
    fn appkit_qr_visibility_and_settings_layout() {
        // AppKit 的窗口只能在主线程上创建。单独运行测试程序，避免在 Rust 测试工作线程
        // 中初始化 NSApplication，也不会影响本机正在运行的主机、用户配置或菜单栏。
        let dir = tempfile::tempdir().unwrap();
        // 未打包的 AppKit 程序按可执行文件名区分 NSUserDefaults 域。仅隔离临时路径
        // 无法阻止并行测试互相写入权限，每次运行使用新的名字。
        let exe = dir.path().join(format!("host-ui-{}", uuid::Uuid::new_v4()));
        let built = std::process::Command::new("clang")
            .args([
                "-fobjc-arc",
                "-framework",
                "AppKit",
                "-framework",
                "ServiceManagement",
                "tests/macos_settings.m",
                "-o",
            ])
            .arg(&exe)
            .status()
            .unwrap();
        assert!(built.success(), "无法构建 macOS 主机窗口测试");
        assert!(std::process::Command::new(exe).status().unwrap().success());
    }

    #[test]
    fn migration_that_requires_attention_does_not_start_a_worker() {
        let root = tempfile::tempdir().unwrap();
        let mut host = Controller::new(root.path().into());
        host.initialize(InitialState::Stopped);
        assert_eq!(host.poll()["phase"], "stopped");
        assert!(host.stop.is_none());
        host.initialize(InitialState::Error("需要检查连接配置。".into()));
        let state = host.poll();
        assert_eq!(state["phase"], "error");
        assert_eq!(state["message"], "需要检查连接配置。");
        assert!(host.stop.is_none());
    }

    #[test]
    fn artwork_is_embedded_and_decodes_with_matching_light_and_dark_sizes() {
        // 独立二进制不依赖 .app 的资源路径。各状态切换保持画布大小和像素比例。
        for index in 0..=4 {
            let mut length = 0;
            let pointer = unsafe { cr_artwork(index, &mut length) };
            let bytes = unsafe { std::slice::from_raw_parts(pointer, length) };
            let image = image::load_from_memory(bytes).unwrap();
            if index == 0 {
                assert_eq!(image.width(), image.height());
            } else {
                assert_eq!((image.width(), image.height()), (208, 312));
            }
        }
    }

    #[test]
    fn healthy_connection_keeps_qr_and_requires_an_explicit_update() {
        let root = tempfile::tempdir().unwrap();
        let mut host = Controller::new(root.path().into());
        let (stop, shutdown) = watch::channel(false);
        host.stop = Some(stop);
        assert!(host.handle(Action::Update).is_err());
        assert!(!answer_prompt(
            &host.sender,
            RestartPrompt::AdapterUpdate("可更新"),
            false
        ));
        host.sender
            .send(Event::Ready(vec![
                "http://192.168.1.8:3210/#token=first".into()
            ]))
            .unwrap();
        let state = host.poll();
        assert_eq!(state["phase"], "ready");
        assert_eq!(state["update"], "可更新");
        assert!(!state["qr"].as_str().unwrap().is_empty());
        assert!(!*shutdown.borrow());
        host.handle(Action::Update).unwrap();
        assert!(*shutdown.borrow());
        assert!(host.after_stop == AfterStop::Update);
        assert!(host.handle(Action::Update).is_err());
        assert!(answer_prompt(
            &host.sender,
            RestartPrompt::AdapterUpdate("可更新"),
            true
        ));
    }

    #[test]
    fn early_login_notice_waits_for_ready_and_expires_with_the_service() {
        let root = tempfile::tempdir().unwrap();
        let mut host = Controller::new(root.path().into());
        let (stop, shutdown) = watch::channel(false);
        host.stop = Some(stop);
        // 桌面检测和扫码服务有各自的就绪时间。先到的提示不能提前显示二维码、
        // 触发重启，或覆盖启动中的页面。
        host.sender.send(Event::Notice("请检查登录状态。")).unwrap();
        assert_eq!(host.poll(), json!({}));
        assert!(!*shutdown.borrow());
        let ready = || Event::Ready(vec!["http://127.0.0.1:3210/#token=example".into()]);
        host.sender.send(ready()).unwrap();
        let state = host.poll();
        assert_eq!(state["phase"], "ready");
        assert_eq!(state["notice"], "请检查登录状态。");
        assert!(!state["qr"].as_str().unwrap().is_empty());

        host.handle(Action::Stop).unwrap();
        host.sender.send(Event::Notice("过期提示")).unwrap();
        assert_eq!(host.poll()["phase"], "stopping");
        host.sender.send(Event::Finished(Ok(()))).unwrap();
        assert_eq!(host.poll()["phase"], "stopped");
        host.sender.send(ready()).unwrap();
        assert_eq!(host.poll()["notice"], "");
    }

    #[test]
    fn late_login_notice_preserves_qr_selected_address_and_update() {
        let root = tempfile::tempdir().unwrap();
        let mut host = Controller::new(root.path().into());
        let (stop, shutdown) = watch::channel(false);
        host.stop = Some(stop);
        host.sender
            .send(Event::UpdateAvailable("可更新".into()))
            .unwrap();
        host.sender
            .send(Event::Ready(vec![
                "http://127.0.0.1:3210/#token=example".into(),
                "http://192.168.1.8:3210/#token=example".into(),
            ]))
            .unwrap();
        assert_eq!(host.poll()["index"], 1);
        host.handle(Action::Select { index: 0 }).unwrap();
        let before = host.poll();
        host.sender.send(Event::Notice("登录检查超时。")).unwrap();
        let after = host.poll();
        assert_eq!(after["notice"], "登录检查超时。");
        for key in ["phase", "index", "link", "qr", "update"] {
            assert_eq!(after[key], before[key]);
        }
        assert!(!*shutdown.borrow());
        assert!(host.pending.is_none());
    }

    #[test]
    fn retry_discards_pending_confirmation_without_granting_desktop_restart() {
        let root = tempfile::tempdir().unwrap();
        let mut host = Controller::new(root.path().into());
        let (stop, shutdown) = watch::channel(false);
        host.stop = Some(stop);
        let (reply, answer) = mpsc::sync_channel(1);
        host.sender
            .send(Event::Confirm("需要修复".into(), reply))
            .unwrap();
        assert_eq!(host.poll()["phase"], "confirm");
        host.handle(Action::Retry).unwrap();
        assert!(answer.recv().is_err());
        assert!(*shutdown.borrow());
        assert!(host.after_stop == AfterStop::Restart);
    }

    #[test]
    fn binding_failure_offers_configuration_and_clears_stale_connection() {
        let root = tempfile::tempdir().unwrap();
        let mut host = Controller::new(root.path().into());
        let error =
            codex_remote::error::AppError::new(409, "端口被占用").with_code("HOST_BIND_FAILED");
        host.sender.send(Event::Finished(Err(error))).unwrap();
        let state = host.poll();
        assert_eq!(state["binding"], true);
        assert_eq!(state["phase"], "error");
        assert!(state.get("link").is_none() && state.get("qr").is_none());
    }

    #[test]
    fn ready_state_has_local_qr_and_rebuilds_custom_links_without_reusing_tokens() {
        let root = tempfile::tempdir().unwrap();
        let mut host = Controller::new(root.path().into());
        let ready = |token| {
            Event::Ready(vec![
                format!("http://127.0.0.1:3210/#token={token}"),
                format!("http://192.168.1.8:3210/#token={token}"),
            ])
        };
        host.sender.send(ready("first")).unwrap();
        let state = host.poll();
        assert_eq!(state["index"], 1);
        assert!(!state["addresses"].to_string().contains("token"));
        let bytes = STANDARD.decode(state["qr"].as_str().unwrap()).unwrap();
        let qr = image::load_from_memory(&bytes).unwrap().to_luma8();
        assert!(qr.width() >= 512 && qr.width() == qr.height());
        assert!(qr.rows().next().unwrap().all(|p| p[0] == 255));
        assert!(qr.pixels().any(|p| p[0] == 0));
        host.handle(Action::Custom {
            address: "https://host.example/#token=old".into(),
        })
        .unwrap();
        assert_eq!(host.poll()["link"], "https://host.example/#token=first");
        host.handle(Action::Stop).unwrap();
        let stopped = host.poll();
        assert_eq!(stopped["phase"], "stopped");
        assert!(stopped.get("link").is_none() && stopped.get("qr").is_none());
        host.sender.send(ready("second")).unwrap();
        assert_eq!(host.poll()["link"], "https://host.example/#token=second");
    }

    #[test]
    fn quit_cancels_pending_restart_and_waits_for_worker_to_release_resources() {
        let root = tempfile::tempdir().unwrap();
        let mut host = Controller::new(root.path().into());
        let (stop, shutdown) = watch::channel(false);
        host.stop = Some(stop);
        let (reply, answer) = mpsc::sync_channel(1);
        host.sender
            .send(Event::Confirm("等待重启".into(), reply))
            .unwrap();
        assert_eq!(host.poll()["phase"], "confirm");
        host.handle(Action::Quit).unwrap();
        assert!(*shutdown.borrow());
        assert!(answer.recv().is_err());
        host.sender
            .send(Event::Ready(vec!["http://localhost/#token=late".into()]))
            .unwrap();
        assert_eq!(host.poll()["phase"], "stopping");
        host.sender.send(Event::Finished(Ok(()))).unwrap();
        assert_eq!(host.poll()["phase"], "quit");
    }

    #[test]
    fn recovery_uses_defaults_only_after_the_user_confirms() {
        // 损坏记录只是进入恢复草稿的依据。预览和校验必须保留原始字节，
        // 用户直接确认未改动的默认值时，才允许替换该记录并请求启动服务。
        let root = tempfile::tempdir().unwrap();
        let path = root.path().join(host_settings::FILE_NAME);
        std::fs::write(&path, b"broken").unwrap();
        let mut host = Controller::new(root.path().into());
        let form = host.handle(Action::Settings).unwrap();
        assert_eq!(form["recovery"], true);
        let mut draft = json!({
            "action":"validate", "host":form["host"], "port":form["port"], "password":form["password"]
        });
        // 模拟端点和工作线程，测试不真正占用本机端口，也不拉起 Codex App。
        host.endpoint = Some(("0.0.0.0".into(), 3210));
        let (stop, shutdown) = watch::channel(false);
        host.stop = Some(stop);
        let preview = host
            .handle(serde_json::from_value(draft.clone()).unwrap())
            .unwrap();
        assert!(preview.get("error").is_none() && !*shutdown.borrow());
        assert_eq!(std::fs::read(&path).unwrap(), b"broken");
        draft["action"] = json!("save");
        host.handle(serde_json::from_value(draft).unwrap()).unwrap();
        assert!(*shutdown.borrow());
        let restored = host.handle(Action::Settings).unwrap();
        assert_eq!(restored.as_object().unwrap().len(), 3);
        assert!(restored.get("recovery").is_none());
        assert!(
            host_settings::Document::load(root.path()).unwrap().values
                == host_settings::Values::default()
        );
    }

    #[test]
    fn appkit_settings_use_only_three_editable_fields_and_validate_before_stopping() {
        let root = tempfile::tempdir().unwrap();
        let path = root.path().join(host_settings::FILE_NAME);
        let mut host = Controller::new(root.path().into());
        let form = host.handle(Action::Settings).unwrap();
        // 旧版设置未能迁移时可能没有新记录，恢复标记不属于可编辑字段。
        assert_eq!(form["recovery"], true);
        for field in ["host", "port", "password"] {
            assert!(form[field].is_string());
        }
        host.endpoint = Some(("127.0.0.1".into(), 3210));
        let (stop, shutdown) = watch::channel(false);
        host.stop = Some(stop);
        let mut draft = json!({"action":"save","host":"127.0.0.1","port":"0","password":"a-private-test-password"});
        let reply = host
            .handle(serde_json::from_value(draft.clone()).unwrap())
            .unwrap();
        assert_eq!(reply["field"], "port");
        assert!(!path.exists() && !*shutdown.borrow());
        draft["port"] = json!("3210");
        draft["action"] = json!("validate");
        let result = host
            .handle(serde_json::from_value(draft.clone()).unwrap())
            .unwrap();
        assert!(result.get("error").is_none());
        assert!(!path.exists() && !*shutdown.borrow());
        draft["action"] = json!("save");
        host.handle(serde_json::from_value(draft).unwrap()).unwrap();
        assert!(*shutdown.borrow());
        let restored = host.handle(Action::Settings).unwrap();
        assert_eq!(restored.as_object().unwrap().len(), 3);
        assert!(restored.get("recovery").is_none());
        let saved =
            host_settings::Document::load(root.path()).unwrap_or_else(|e| panic!("{}", e.message));
        assert_eq!(saved.values.host, "127.0.0.1");
        assert_eq!(saved.values.port, 3210);
        assert_eq!(
            saved.values.password.as_deref(),
            Some("a-private-test-password")
        );
        use std::os::unix::fs::PermissionsExt;
        assert_eq!(path.metadata().unwrap().permissions().mode() & 0o777, 0o600);
    }
}
