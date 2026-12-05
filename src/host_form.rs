//! 原生连接配置表单控制器。读取和保存通过数据层完成，窗口线程只管理输入与状态。
//! 保存成功后才停止旧服务；等待旧线程释放端口后再启动，整个过程不关闭 Codex 桌面。
use super::super::{
    host_settings::{self, Document, Draft, Failure, Field},
    EnvironmentConfig,
};
use super::*;
use std::path::PathBuf;
use windows_sys::Win32::UI::Input::KeyboardAndMouse::SetFocus;

pub(super) const HOST: usize = 120;
pub(super) const PORT: usize = 121;
pub(super) const PASSWORD: usize = 122;
pub(super) const REVEAL: usize = 123;
pub(super) const WEB: usize = 124;
pub(super) const OPEN: usize = 125;
pub(super) const SAVE: usize = 126;
pub(super) const RELOAD: usize = 127;
pub(super) const MESSAGE: i32 = 251;

#[derive(Clone, Copy, PartialEq, Eq)]
pub(super) enum Phase {
    Idle,
    Saving,
    Restarting,
}
pub(super) struct Editor {
    pub directory: PathBuf,
    pub document: Option<Document>,
    pub phase: Phase,
    pub web: bool,
    pub open: bool,
    pub revealed: bool,
    pub error: Option<Field>,
    pub restart_requested: bool,
    pub save_worker: Option<std::thread::JoinHandle<()>>,
    pub current_endpoint: Option<(String, u16)>,
}
impl Editor {
    pub fn new(directory: PathBuf) -> Self {
        Self {
            directory,
            document: None,
            phase: Phase::Idle,
            web: false,
            open: false,
            revealed: false,
            error: None,
            restart_requested: false,
            save_worker: None,
            current_endpoint: None,
        }
    }
    pub fn busy(&self) -> bool {
        self.phase != Phase::Idle
    }
}

pub(super) unsafe fn load(w: &mut Window, force: bool) {
    w.visual.navigate(visual::Page::Configuration);
    if w.form.document.is_some() && !force {
        w.layout();
        return;
    }
    if w.form.busy() {
        return;
    }
    let environment = EnvironmentConfig {
        host: std::env::var("HOST").ok(),
        port: std::env::var("PORT").ok(),
        password: std::env::var("CODEX_REMOTE_PASSWORD").ok(),
    };
    match Document::load(&w.form.directory, &w.args, environment) {
        Ok(document) => populate(w, document),
        Err(error) => {
            show_failure(w, error);
            sync(w);
        }
    }
    w.layout();
}

unsafe fn populate(w: &mut Window, document: Document) {
    conceal(w);
    for (id, value) in [
        (HOST, document.values.host.clone()),
        (PORT, document.values.port.to_string()),
        (
            PASSWORD,
            document.values.password.clone().unwrap_or_default(),
        ),
    ] {
        SetWindowTextW(GetDlgItem(w.hwnd, id as i32), wide(value).as_ptr());
    }
    w.form.web = document.values.web;
    w.form.open = document.values.open;
    let locked = &document.overrides;
    SetWindowTextW(
        GetDlgItem(w.hwnd, 240),
        wide(if locked.host {
            "监听地址（只读）"
        } else {
            "监听地址"
        })
        .as_ptr(),
    );
    SetWindowTextW(
        GetDlgItem(w.hwnd, 241),
        wide(if locked.port {
            "端口（只读）"
        } else {
            "端口"
        })
        .as_ptr(),
    );
    SetWindowTextW(
        GetDlgItem(w.hwnd, 242),
        wide(if locked.password {
            "固定访问口令（只读）"
        } else {
            "固定访问口令（可选）"
        })
        .as_ptr(),
    );
    for (id, locked, title) in [
        (247, locked.web, "网页访问"),
        (249, locked.open, "启动时打开网页"),
    ] {
        SetWindowTextW(
            GetDlgItem(w.hwnd, id),
            wide(if locked {
                format!("{title}（只读）")
            } else {
                title.to_owned()
            })
            .as_ptr(),
        );
    }
    let note = if locked.any() {
        "标有“只读”的项目由启动参数或环境变量控制。"
    } else {
        ""
    };
    w.form.document = Some(document);
    w.form.error = None;
    visual::form_message(w, note, false);
    sync(w);
}

pub(super) unsafe fn conceal(w: &mut Window) {
    w.form.revealed = false;
    SendMessageW(
        GetDlgItem(w.hwnd, PASSWORD as i32),
        EM_SETPASSWORDCHAR,
        0x25CF,
        0,
    );
    SetWindowTextW(GetDlgItem(w.hwnd, REVEAL as i32), wide("显示").as_ptr());
    InvalidateRect(GetDlgItem(w.hwnd, PASSWORD as i32), null(), 0);
}

pub(super) unsafe fn sync(w: &Window) {
    let busy = w.form.busy() || w.connection.busy();
    let document = w.form.document.as_ref();
    for (id, editable) in [
        (HOST, document.is_some_and(|d| !d.overrides.host)),
        (PORT, document.is_some_and(|d| !d.overrides.port)),
        (PASSWORD, document.is_some_and(|d| !d.overrides.password)),
        (WEB, document.is_some_and(|d| !d.overrides.web)),
        (
            OPEN,
            document.is_some_and(|d| !d.overrides.open) && w.form.web,
        ),
        (
            REVEAL,
            GetWindowTextLengthW(GetDlgItem(w.hwnd, PASSWORD as i32)) > 0,
        ),
        (SAVE, document.is_some()),
        (RELOAD, true),
    ] {
        EnableWindow(GetDlgItem(w.hwnd, id as i32), (!busy && editable) as i32);
    }
    for (id, checked, name) in [
        (WEB, w.form.web, "网页访问"),
        (OPEN, w.form.open, "启动时打开网页"),
    ] {
        let handle = GetDlgItem(w.hwnd, id as i32);
        SetPropW(
            handle,
            wide("remote-checked").as_ptr(),
            checked as usize as HANDLE,
        );
        SetWindowTextW(
            handle,
            wide(format!(
                "{name}：{}",
                if checked { "已开启" } else { "已关闭" }
            ))
            .as_ptr(),
        );
        InvalidateRect(handle, null(), 0);
    }
    SetWindowTextW(
        GetDlgItem(w.hwnd, 250),
        wide(if !w.form.web {
            "开启网页访问后可用"
        } else {
            "服务就绪后打开本机网页"
        })
        .as_ptr(),
    );
    SetWindowTextW(
        GetDlgItem(w.hwnd, SAVE as i32),
        wide(match w.form.phase {
            Phase::Idle => "保存并重启服务",
            Phase::Saving => "正在保存…",
            Phase::Restarting => "正在重启服务…",
        })
        .as_ptr(),
    );
    // 配置应用过程中暂停其他启停入口，避免旧、新服务交错启动；退出操作仍然保留。
    EnableWindow(w.start, (!busy && w.stop.is_none()) as i32);
    EnableWindow(
        w.stop_button,
        (!busy && w.stop.is_some() && !w.stopping) as i32,
    );
}

pub(super) unsafe fn input_changed(w: &mut Window, id: usize, notification: usize) {
    if notification == EN_SETFOCUS as usize || notification == EN_KILLFOCUS as usize {
        InvalidateRect(w.hwnd, null(), 0);
    }
    if notification == EN_CHANGE as usize && !w.form.busy() {
        w.form.error = None;
        visual::form_message(w, "有未保存的更改。", false);
        sync(w);
        InvalidateRect(w.hwnd, null(), 0);
    }
    let _ = id;
}

pub(super) unsafe fn command(w: &mut Window, id: usize) {
    if w.form.busy() {
        return;
    }
    match id {
        RELOAD => load(w, true),
        SAVE => save(w),
        REVEAL => {
            w.form.revealed = !w.form.revealed;
            SendMessageW(
                GetDlgItem(w.hwnd, PASSWORD as i32),
                EM_SETPASSWORDCHAR,
                if w.form.revealed { 0 } else { 0x25CF },
                0,
            );
            SetWindowTextW(
                GetDlgItem(w.hwnd, REVEAL as i32),
                wide(if w.form.revealed { "隐藏" } else { "显示" }).as_ptr(),
            );
            InvalidateRect(GetDlgItem(w.hwnd, PASSWORD as i32), null(), 0);
        }
        WEB => {
            w.form.web = !w.form.web;
            if !w.form.web {
                w.form.open = false;
            }
            w.form.error = None;
            visual::form_message(w, "有未保存的更改。", false);
            sync(w);
        }
        OPEN => {
            if w.form.web {
                w.form.open = !w.form.open;
                w.form.error = None;
                visual::form_message(w, "有未保存的更改。", false);
                sync(w);
            }
        }
        _ => {}
    }
}

unsafe fn save(w: &mut Window) {
    let Some(document) = w.form.document.clone() else {
        return;
    };
    let draft = Draft {
        host: visual::text(GetDlgItem(w.hwnd, HOST as i32)),
        port: visual::text(GetDlgItem(w.hwnd, PORT as i32)),
        password: visual::text(GetDlgItem(w.hwnd, PASSWORD as i32)),
        web: w.form.web,
        open: w.form.open,
    };
    let values = match document.validate(&draft) {
        Ok(values) => values,
        Err(error) => {
            show_failure(w, error);
            return;
        }
    };
    conceal(w);
    w.form.phase = Phase::Saving;
    w.form.error = None;
    visual::form_message(w, "正在校验监听地址并保存配置…", false);
    sync(w);
    let sender = w.sender.clone();
    let endpoint = w.form.current_endpoint.clone();
    // 磁盘同步与地址解析放到后台，界面保持响应；任何失败都不会停止当前服务。
    w.form.save_worker = Some(std::thread::spawn(move || {
        let result = host_settings::preflight(&values, endpoint.as_ref())
            .and_then(|()| document.save(values));
        let _ = sender.send(Event::SettingsSaved(result));
    }));
}

pub(super) unsafe fn show_failure(w: &mut Window, error: Failure) {
    w.form.error = Some(error.field);
    visual::form_message(w, &error.message, true);
    let id = match error.field {
        Field::Host => HOST,
        Field::Port => PORT,
        Field::Password => PASSWORD,
        Field::Web => WEB,
        Field::General => SAVE,
    };
    SetFocus(GetDlgItem(w.hwnd, id as i32));
    InvalidateRect(w.hwnd, null(), 0);
}

pub(super) unsafe fn saved(w: &mut Window, result: std::result::Result<Document, Failure>) {
    if let Some(worker) = w.form.save_worker.take() {
        let _ = worker.join();
    }
    match result {
        Ok(document) => {
            populate(w, document);
            if w.closing {
                w.form.phase = Phase::Idle;
            } else {
                w.form.phase = Phase::Restarting;
                visual::form_message(w, "配置已保存，正在重启连接服务…", false);
                if w.stop.is_some() {
                    w.form.restart_requested = true;
                    w.request_stop();
                } else {
                    w.begin();
                }
            }
        }
        Err(error) => {
            w.form.phase = Phase::Idle;
            show_failure(w, error);
        }
    }
    sync(w);
    if w.closing && w.stop.is_none() {
        DestroyWindow(w.hwnd);
    }
}

pub(super) unsafe fn service_ready(w: &mut Window) {
    if w.form.phase == Phase::Restarting {
        w.form.phase = Phase::Idle;
        w.form.restart_requested = false;
        visual::form_message(w, "配置已生效，主机服务已重新就绪。", false);
    }
    sync(w);
}

/// 服务等待顶部卡片的修复确认时，配置已经保存，表单不应继续占用启停操作。
pub(super) unsafe fn needs_connection_repair(w: &mut Window) {
    if w.form.phase == Phase::Restarting {
        w.form.phase = Phase::Idle;
        w.form.restart_requested = false;
        visual::form_message(w, "配置已保存，请到连接页面完成连接修复。", false);
    }
}

pub(super) unsafe fn service_failed(w: &mut Window, message: &str) {
    if w.form.phase == Phase::Restarting {
        w.form.phase = Phase::Idle;
        w.form.restart_requested = false;
        show_failure(
            w,
            Failure::new(
                Field::General,
                format!("配置已保存，但服务未能启动：{message}"),
            ),
        );
    }
    sync(w);
}
