//! 原生连接配置表单控制器。读取和保存通过数据层完成，窗口线程只管理输入与状态。
//! 保存成功后才停止旧服务；等待旧线程释放端口后再启动，整个过程不关闭 Codex 桌面。
use super::super::host_settings::{self, Document, Draft, Failure, Field};
use super::*;
use std::path::PathBuf;
use windows_sys::Win32::UI::Input::KeyboardAndMouse::SetFocus;

pub(super) const HOST: usize = 120;
pub(super) const PORT: usize = 121;
pub(super) const PASSWORD: usize = 122;
pub(super) const REVEAL: usize = 123;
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

    fn recovering(&self) -> bool {
        self.document.as_ref().is_some_and(Document::needs_recovery)
    }
}

pub(super) unsafe fn load(w: &mut Window, force: bool) {
    w.visual.navigate(visual::Page::Configuration);
    // 用户从故障页重试后，旧设置可能已成功导入。重新进入空白恢复页时重新读取，
    // 但有真实编辑的草稿仍须保留，除非用户明确同意重新加载。
    if w.form.document.is_some() && !force && (!w.form.recovering() || changed(w)) {
        w.layout();
        return;
    }
    if w.form.busy() {
        return;
    }
    // 只有编辑页允许在设置缺失或损坏时提供待确认的默认值。启动线程仍严格读取，
    // 用户点下确认前，不写盘、不使用默认值开启监听。
    match Document::for_editing(&w.form.directory) {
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
    // 标题在创建控件时已固定，刷新只替换三个可编辑值。口令始终先遮挡，再写回控件。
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
    SendMessageW(
        GetDlgItem(w.hwnd, PASSWORD as i32),
        EM_SETCUEBANNER,
        1,
        wide("留空则每次启动自动生成").as_ptr() as isize,
    );
    note(w, document.values.password.is_some());
    w.form.document = Some(document);
    w.form.error = None;
    draft_message(w);
    sync(w);
}

/// 说明应与用户将要保存的口令策略一致，固定口令不会每次重启都随机变化。
unsafe fn note(w: &Window, fixed: bool) {
    let message = if fixed {
        "重启时手机会断开。地址或口令更改后，请用手机重新扫码。"
    } else {
        "重启后会生成新口令，旧链接将失效。请用手机重新扫码。"
    };
    SetWindowTextW(GetDlgItem(w.hwnd, 244), wide(message).as_ptr());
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

/// 直接对比原生编辑框和加载时的快照。即使输入后又改回原值也不会误触重启或丢弃提示。
pub(super) unsafe fn changed(w: &Window) -> bool {
    let Some(document) = &w.form.document else {
        return false;
    };
    let values = &document.values;
    visual::text(GetDlgItem(w.hwnd, HOST as i32)) != values.host
        || visual::text(GetDlgItem(w.hwnd, PORT as i32)) != values.port.to_string()
        || visual::text(GetDlgItem(w.hwnd, PASSWORD as i32))
            != values.password.as_deref().unwrap_or("")
}

/// 恢复模式允许直接采纳默认值。离开页面仍只比较三个实际字段，未编辑时无需确认放弃。
unsafe fn can_save(w: &Window) -> bool {
    w.form.recovering() || changed(w)
}

unsafe fn draft_message(w: &Window) {
    if w.form.recovering() {
        visual::form_message(w, "原设置未载入，请核对监听地址、端口和口令后保存。", true);
    } else if changed(w) {
        visual::form_message(w, "有未保存的更改。", false);
    } else {
        visual::form_message(w, "", false);
    }
}

pub(super) unsafe fn sync(w: &Window) {
    let busy = w.form.busy() || w.connection.busy();
    // 未成功读取设置时没有可供比较的快照。此时允许重试读取，防止空表单覆盖已有值。
    let loaded = w.form.document.is_some();
    for (id, editable) in [
        (HOST, loaded),
        (PORT, loaded),
        (PASSWORD, loaded),
        (
            REVEAL,
            loaded && GetWindowTextLengthW(GetDlgItem(w.hwnd, PASSWORD as i32)) > 0,
        ),
        (SAVE, can_save(w)),
        (RELOAD, true),
    ] {
        EnableWindow(GetDlgItem(w.hwnd, id as i32), (!busy && editable) as i32);
    }
    SetWindowTextW(
        GetDlgItem(w.hwnd, SAVE as i32),
        wide(match w.form.phase {
            Phase::Idle if w.form.recovering() && w.stop.is_none() => "保存并启动服务",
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
        draft_message(w);
        if id == PASSWORD {
            let fixed = GetWindowTextLengthW(GetDlgItem(w.hwnd, PASSWORD as i32)) > 0;
            note(w, fixed);
        }
        sync(w);
        InvalidateRect(w.hwnd, null(), 0);
    }
}

pub(super) unsafe fn command(w: &mut Window, id: usize) {
    if w.form.busy() {
        return;
    }
    match id {
        RELOAD => load(w, true),
        SAVE => save(w, false),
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
        _ => {}
    }
}

pub(super) unsafe fn save(w: &mut Window, confirmed: bool) {
    if w.form.busy() || w.connection.busy() || w.closing || !can_save(w) {
        return;
    }
    let Some(document) = w.form.document.clone() else {
        return;
    };
    let draft = Draft {
        host: visual::text(GetDlgItem(w.hwnd, HOST as i32)),
        port: visual::text(GetDlgItem(w.hwnd, PORT as i32)),
        password: visual::text(GetDlgItem(w.hwnd, PASSWORD as i32)),
    };
    let values = match document.validate(&draft) {
        Ok(values) => values,
        Err(error) => {
            show_failure(w, error);
            return;
        }
    };
    // 校验错误先在原字段旁反馈。只有用户确认断开手机后，才执行预检和原子保存。
    conceal(w);
    if !confirmed {
        if document.needs_recovery() {
            // 恢复时即使完全未编辑也必须先确认，不能把损坏的设置静默替换为默认值。
            visual::ask(
                w,
                SAVE,
                "保存并启用新设置？",
                "原设置未载入。确认后会用当前地址、端口和口令替换原设置，并启动服务。",
                "保存并启用",
            );
        } else {
            visual::ask(
                w,
                SAVE,
                "保存并重启服务？",
                &visual::text(GetDlgItem(w.hwnd, 244)),
                "保存并重启",
            );
        }
        return;
    }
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
                w.visual.navigate(visual::Page::Connection);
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
