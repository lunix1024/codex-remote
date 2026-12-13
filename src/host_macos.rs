//! AppKit 在主线程显示窗口，工作线程与 Windows 窗口一样只运行共享的 Rust 主机。
//! JSON 只在进程内跨越 C 接口，不额外监听控制端口，也不通过命令行传递口令。
use super::{
    application_directory, host_links, host_settings, run_host_worker, EnvironmentConfig, HostUi,
};
use base64::{engine::general_purpose::STANDARD, Engine};
use codex_remote::{
    connection_qr::{custom_connection_link, normalize_access_address, ConnectionQr},
    desktop::RestartPrompt,
};
use image::{codecs::png::PngEncoder, ExtendedColorType, ImageEncoder};
use serde::Deserialize;
use serde_json::{json, Value};
use std::{
    cell::RefCell,
    ffi::{c_char, CStr, CString, OsString},
    os::unix::fs::DirBuilderExt,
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
    Confirm { allow: bool },
    Poll,
    Select { index: usize },
    Custom { address: String },
    Settings,
    Save(host_settings::Draft),
}

enum Event {
    Endpoint(String, u16),
    Ready(Vec<String>),
    Confirm(String, bool, mpsc::SyncSender<bool>),
    Finished(Result<(), String>),
}

#[derive(PartialEq)]
enum AfterStop {
    Idle,
    Restart,
    Quit,
}

struct Controller {
    args: Vec<OsString>,
    directory: PathBuf,
    document: Option<host_settings::Document>,
    endpoint: Option<(String, u16)>,
    events: mpsc::Receiver<Event>,
    sender: mpsc::Sender<Event>,
    stop: Option<watch::Sender<bool>>,
    pending: Option<mpsc::SyncSender<bool>>,
    after_stop: AfterStop,
    links: Vec<String>,
    custom: Option<String>,
    selected: Option<String>,
    update: Option<Value>,
}

impl Controller {
    fn new(args: Vec<OsString>, directory: PathBuf) -> Self {
        let (sender, events) = mpsc::channel();
        let custom = host_links::load(&directory).unwrap_or_default();
        Self {
            args,
            directory,
            sender,
            events,
            custom: custom.clone(),
            selected: custom,
            document: None,
            endpoint: None,
            stop: None,
            pending: None,
            after_stop: AfterStop::Idle,
            links: Vec::new(),
            update: None,
        }
    }

    fn start(&mut self) {
        if self.stop.is_some() {
            return;
        }
        self.update = Some(json!({"phase":"starting","message":"正在连接桌面…"}));
        let (stop, shutdown) = watch::channel(false);
        self.stop = Some(stop);
        let args = self.args.clone();
        let sender = self.sender.clone();
        std::thread::spawn(move || {
            let ready = sender.clone();
            let confirm = sender.clone();
            let ui = HostUi {
                shutdown,
                ready: Box::new(move |links| {
                    let _ = ready.send(Event::Ready(links));
                }),
                confirm: Box::new(move |prompt| {
                    let (reason, optional) = match prompt {
                        RestartPrompt::Required(s) => (s, false),
                        RestartPrompt::AdapterUpdate(s) => (s, true),
                    };
                    let (reply, receive) = mpsc::sync_channel(1);
                    confirm
                        .send(Event::Confirm(reason.into(), optional, reply))
                        .is_ok()
                        && receive.recv().unwrap_or(false)
                }),
            };
            let result = run_host_worker(&args, ui, |host, port| {
                let _ = sender.send(Event::Endpoint(host, port));
            });
            let _ = sender.send(Event::Finished(result.map_err(|e| e.to_string())));
        });
    }

    fn stop(&mut self, next: AfterStop) {
        self.after_stop = next;
        self.links.clear();
        // 关闭确认通道等价于拒绝，退出时不能让工作线程永远等待弹窗。
        self.pending.take();
        if let Some(stop) = &self.stop {
            stop.send_replace(true);
            self.update = Some(json!({"phase":"stopping","message":"正在断开手机连接…"}));
        } else {
            self.finished(Ok(()));
        }
    }

    fn finished(&mut self, result: Result<(), String>) {
        self.stop = None;
        self.endpoint = None;
        self.links.clear();
        self.pending.take();
        // 旧服务已释放启动锁和端口，此时才能启动下一轮或通知 AppKit 退出。
        self.update = Some(
            match std::mem::replace(&mut self.after_stop, AfterStop::Idle) {
                AfterStop::Restart => return self.start(),
                AfterStop::Quit => json!({"phase":"quit"}),
                AfterStop::Idle => match result {
                    Ok(()) => json!({"phase":"stopped","message":"启动服务后即可扫码连接。"}),
                    Err(message) => json!({"phase":"error","message":message}),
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
                Event::Confirm(reason, optional, reply) => {
                    self.pending = Some(reply);
                    self.update =
                        Some(json!({"phase":"confirm","message":reason,"optional":optional}));
                }
                Event::Ready(links) => {
                    self.links = links;
                    self.show_links();
                }
            }
        }
        self.update.take().unwrap_or_else(|| json!({}))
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
            "qr":qr_png(link).unwrap_or_default(),"custom":self.custom.as_deref().unwrap_or("")
        }));
    }

    fn handle(&mut self, action: Action) -> Result<Value, String> {
        use host_settings::{preflight, Document};
        match action {
            Action::Poll => return Ok(self.poll()),
            Action::Start => self.start(),
            Action::Stop => self.stop(AfterStop::Idle),
            Action::Quit => self.stop(AfterStop::Quit),
            Action::Confirm { allow } => {
                if let Some(reply) = self.pending.take() {
                    let _ = reply.send(allow);
                    self.update = Some(json!({"phase":"starting","message":"正在检查桌面连接…"}));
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
                let doc = Document::load(&self.directory, &self.args, EnvironmentConfig::current())
                    .map_err(|e| e.message)?;
                let v = &doc.values;
                let values = json!({
                    "host":v.host, "port":v.port.to_string(),"web":v.web,"open":v.open,
                    "password":if doc.overrides.password { "" } else { v.password.as_deref().unwrap_or("") },
                    "locked":doc.overrides,
                });
                self.document = Some(doc);
                return Ok(values);
            }
            Action::Save(draft) => {
                let doc = self.document.as_ref().ok_or("请重新打开连接设置。")?;
                let values = match doc.validate(&draft).and_then(|values| {
                    preflight(&values, self.endpoint.as_ref())?;
                    Ok(values)
                }) {
                    Ok(values) => values,
                    Err(e) => return Ok(json!({"error":e.message,"field":e.field})),
                };
                std::fs::DirBuilder::new()
                    .recursive(true)
                    .mode(0o700)
                    .create(&self.directory)
                    .map_err(|_| "无法创建配置目录。")?;
                doc.save(values).map_err(|e| e.message)?;
                self.document = None;
                self.stop(AfterStop::Restart);
            }
        }
        Ok(json!({}))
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

pub(super) fn run(args: Vec<OsString>, tray: bool) {
    extern "C" {
        fn cr_run(tray: bool, icon: *const u8, length: usize);
    }
    // 菜单栏和窗口共用品牌预览图，直接运行独立二进制时也不依赖 .app 资源目录。
    const ICON: &[u8] = include_bytes!("../assets/brand/icon-preview.png");
    let directory = application_directory(&std::env::current_exe().expect("无法读取程序路径"));
    CONTROLLER.set(Some(Controller::new(args, directory)));
    // AppKit 主循环只在本线程同步调用下列两个 C 接口。
    unsafe { cr_run(tray, ICON.as_ptr(), ICON.len()) };
    CONTROLLER.set(None);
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
    fn ready_state_has_local_qr_and_rebuilds_custom_links_without_reusing_tokens() {
        let root = tempfile::tempdir().unwrap();
        let mut host = Controller::new(vec![], root.path().into());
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
        let mut host = Controller::new(vec![], root.path().into());
        let (stop, shutdown) = watch::channel(false);
        host.stop = Some(stop);
        let (reply, answer) = mpsc::sync_channel(1);
        host.sender
            .send(Event::Confirm("等待重启".into(), false, reply))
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
    fn appkit_settings_preserve_locked_fields_and_validate_before_stopping() {
        let root = tempfile::tempdir().unwrap();
        let path = root.path().join("codex-remote.json");
        let mut host = Controller::new(vec![], root.path().into());
        // 避免读取测试环境中的真实启动参数和口令。
        host.document = Some(
            host_settings::Document::load(
                root.path(),
                &["--host".into(), "127.0.0.1".into()],
                EnvironmentConfig::default(),
            )
            .unwrap_or_else(|e| panic!("{}", e.message)),
        );
        host.endpoint = Some(("127.0.0.1".into(), 3210));
        let (stop, shutdown) = watch::channel(false);
        host.stop = Some(stop);
        let mut draft = json!({"action":"save","host":"other","port":"0","password":"a-private-test-password","web":true,"open":false});
        let reply = host
            .handle(serde_json::from_value(draft.clone()).unwrap())
            .unwrap();
        assert_eq!(reply["field"], "port");
        assert!(!path.exists() && !*shutdown.borrow());
        draft["port"] = json!("3210");
        host.handle(serde_json::from_value(draft).unwrap()).unwrap();
        assert!(*shutdown.borrow());
        let saved: Value = serde_json::from_slice(&std::fs::read(&path).unwrap()).unwrap();
        assert!(saved.get("host").is_none());
        assert_eq!(saved["web"], true);
        use std::os::unix::fs::PermissionsExt;
        assert_eq!(path.metadata().unwrap().permissions().mode() & 0o777, 0o600);
    }

    #[test]
    fn packaged_configuration_is_outside_the_signed_bundle() {
        let exe =
            std::path::Path::new("/Applications/Codex Remote.app/Contents/MacOS/codex-remote");
        assert_eq!(
            application_directory(exe),
            std::env::home_dir()
                .unwrap()
                .join("Library/Application Support/Codex Remote")
        );
    }
}
