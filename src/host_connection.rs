//! 顶部连接卡片的状态与恢复流程。启动提示不打开模态窗口，也不隐式同意重启桌面。
//! 真实故障、可选更新和修复进度分别呈现；只有卡片上的明确确认才授权一次桌面重启。
use super::*;

#[derive(Clone, Copy, PartialEq, Eq)]
pub(super) enum Phase {
    Preparing,
    Ready,
    UpdateAvailable,
    Fault,
    ConfirmRestart,
    Repairing,
    // 用户已确认修复，但桌面仍停留在托盘。等待期间保留取消入口，不重复请求关闭。
    WaitingForExit,
    Stopping,
    Stopped,
}

pub(super) struct State {
    pub phase: Phase,
    pub reason: String,
    pub bind_error: bool,
    update_available: bool,
    pending: Option<mpsc::SyncSender<bool>>,
    confirm_origin: Option<Phase>,
    pub restart_requested: bool,
    pub restart_authorized: bool,
}
impl Default for State {
    fn default() -> Self {
        Self {
            phase: Phase::Preparing,
            reason: String::new(),
            bind_error: false,
            update_available: false,
            pending: None,
            confirm_origin: None,
            restart_requested: false,
            restart_authorized: false,
        }
    }
}
impl State {
    pub fn busy(&self) -> bool {
        matches!(self.phase, Phase::Repairing | Phase::WaitingForExit)
    }
    pub fn animated(&self) -> bool {
        matches!(self.phase, Phase::Preparing | Phase::Repairing)
    }
    pub fn warning(&self) -> bool {
        matches!(
            self.phase,
            Phase::UpdateAvailable | Phase::ConfirmRestart | Phase::WaitingForExit
        )
    }
    pub fn fault(&self) -> bool {
        self.phase == Phase::Fault
    }
    pub fn awaiting_restart(&self) -> bool {
        self.pending.is_some()
    }
    pub fn action_available(&self) -> bool {
        matches!(self.phase, Phase::Fault | Phase::UpdateAvailable)
    }
    /// 先拒绝等待中的确认，再停止工作线程，防止线程堵在同步回复通道上无法退出。
    pub fn cancel_pending(&mut self) {
        if let Some(reply) = self.pending.take() {
            let _ = reply.send(false);
        }
        self.confirm_origin = None;
    }
}

/// 回调运行在后台。健康旧桥接直接继续使用，并把更新入口留在状态卡片；故障等待页面操作。
/// 用户在本轮修复前明确确认后，仅本轮允许走原有的桌面重启流程。
pub(super) fn confirm_prompt(
    sender: &mpsc::Sender<Event>,
    prompt: RestartPrompt<'_>,
    authorized: bool,
) -> bool {
    match prompt {
        // 可选更新只授权同一轮的桥接更新。若连接已变为其他故障，重新向用户说明原因。
        RestartPrompt::AdapterUpdate(_) if authorized => true,
        RestartPrompt::AdapterUpdate(_) => {
            let _ = sender.send(Event::UpdateAvailable);
            false
        }
        RestartPrompt::Required(reason) => {
            let (reply, response) = mpsc::sync_channel(1);
            if sender
                .send(Event::Confirm {
                    reason: reason.into(),
                    reply,
                })
                .is_err()
            {
                return false;
            }
            response.recv().unwrap_or(false)
        }
    }
}

pub(super) unsafe fn starting(w: &mut Window) {
    w.connection.cancel_pending();
    w.connection.update_available = false;
    w.connection.reason.clear();
    w.connection.bind_error = false;
    if !w.connection.busy() {
        w.connection.phase = Phase::Preparing;
    }
    render(w);
}
pub(super) unsafe fn ready(w: &mut Window) {
    w.connection.phase = if w.connection.update_available {
        Phase::UpdateAvailable
    } else {
        Phase::Ready
    };
    w.connection.restart_requested = false;
    w.connection.restart_authorized = false;
    render(w);
}
pub(super) unsafe fn offer_update(w: &mut Window) {
    w.connection.update_available = true;
    if !w.addresses.is_empty() {
        w.connection.phase = Phase::UpdateAvailable;
        render(w);
    }
}
pub(super) unsafe fn require_restart(
    w: &mut Window,
    reason: String,
    reply: mpsc::SyncSender<bool>,
) {
    w.connection.cancel_pending();
    w.connection.pending = Some(reply);
    w.connection.bind_error = false;
    w.connection.reason = reason;
    w.connection.phase = Phase::Fault;
    // 配置已保存但连接需要人工修复时，解除表单“正在重启”的占用，避免修复按钮被锁死。
    form::needs_connection_repair(w);
    form::conceal(w);
    w.visual.navigate(visual::Page::Connection);
    render(w);
}
pub(super) unsafe fn failed(w: &mut Window, reason: &str) {
    w.connection.cancel_pending();
    w.connection.phase = Phase::Fault;
    w.connection.reason = reason.into();
    w.connection.restart_requested = false;
    w.connection.restart_authorized = false;
    render(w);
}
/// 只有明确确认过的修复流程可以进入等待。忽略重复通知和就绪后才到达的进度，
/// 避免过期的“取消等待”按钮停止已经连好的服务，也不打断用户正在浏览的其他页面。
pub(super) unsafe fn exit_wait(w: &mut Window, waiting: bool) {
    w.connection.phase = match (w.connection.phase, waiting) {
        (Phase::Repairing, true) => Phase::WaitingForExit,
        (Phase::WaitingForExit, false) => Phase::Repairing,
        _ => return,
    };
    render(w);
}
pub(super) unsafe fn stopping(w: &mut Window) {
    w.connection.cancel_pending();
    // 可选更新在重启服务时保留修复进度；用户取消等待时则立即撤下退出提示。
    if w.connection.phase != Phase::Repairing {
        w.connection.phase = Phase::Stopping;
    }
    render(w);
}
pub(super) unsafe fn stopped(w: &mut Window) {
    w.connection.cancel_pending();
    w.connection.phase = Phase::Stopped;
    w.connection.restart_requested = false;
    w.connection.restart_authorized = false;
    render(w);
}

pub(super) unsafe fn command(w: &mut Window, id: usize) {
    if id == CANCEL_REPAIR && w.connection.phase == Phase::WaitingForExit {
        // 等待时仍需锁住配置和二次启动，只有取消可以越过 busy 检查。
        // 仅通知当前工作线程停止，不再给 ChatGPT 发关闭消息，也不沿用本次重启授权。
        if !w.closing && !w.stopping {
            w.connection.restart_requested = false;
            w.connection.restart_authorized = false;
            w.request_stop();
        }
        return;
    }
    if w.closing || w.form.busy() || w.connection.busy() {
        return;
    }
    match id {
        REPAIR if w.connection.action_available() => {
            if w.connection.pending.is_some() || w.connection.phase == Phase::UpdateAvailable {
                w.connection.confirm_origin = Some(w.connection.phase);
                w.connection.phase = Phase::ConfirmRestart;
                render(w);
                // 避免连续按回车误触桌面重启。确认操作必须由用户主动选择。
                SetFocus(GetDlgItem(w.hwnd, CANCEL_REPAIR as i32));
            } else {
                // 一般故障先重新检查和连接；不会因为“一键修复”就直接终止桌面任务。
                w.connection.phase = Phase::Repairing;
                if w.stop.is_some() {
                    w.connection.restart_requested = true;
                    w.request_stop();
                } else {
                    w.begin();
                }
                render(w);
            }
        }
        CANCEL_REPAIR if w.connection.phase == Phase::ConfirmRestart => {
            w.connection.phase = w.connection.confirm_origin.take().unwrap_or(Phase::Fault);
            render(w);
            SetFocus(GetDlgItem(w.hwnd, REPAIR as i32));
        }
        CONFIRM_REPAIR if w.connection.phase == Phase::ConfirmRestart => {
            w.connection.phase = Phase::Repairing;
            w.connection.confirm_origin = None;
            if let Some(reply) = w.connection.pending.take() {
                // 原工作线程正在等待确认，直接放行，不并行创建第二个连接线程。
                if reply.send(true).is_err() {
                    failed(w, "原连接检查已结束，请再次点击一键修复。");
                    return;
                }
            } else {
                // 可选更新必须先等主机端口与运行锁释放，再以本次确认启动更新流程。
                w.connection.restart_authorized = true;
                if w.stop.is_some() {
                    w.connection.restart_requested = true;
                    w.request_stop();
                } else {
                    w.begin();
                }
            }
            render(w);
        }
        _ => {}
    }
}

/// 文案和按钮状态由明确阶段驱动，不再通过匹配状态文字来猜测连接是否故障。
pub(super) unsafe fn render(w: &Window) {
    let (title, description) = match w.connection.phase {
        Phase::Preparing => ("正在准备连接", "正在检查电脑上的共享连接，请稍候…"),
        Phase::Ready => ("服务已就绪", "在手机继续同一场对话。"),
        Phase::UpdateAvailable => ("服务已就绪", "当前连接正常。可在空闲时更新共享连接。"),
        Phase::Fault => ("连接需要修复", w.connection.reason.as_str()),
        Phase::ConfirmRestart => (
            "修复前请确认",
            "将关闭并重新打开 Codex App，可能中断正在执行的任务。",
        ),
        Phase::Repairing => ("正在修复连接", "正在重新检查并恢复共享连接，请稍候…"),
        Phase::WaitingForExit => (
            "等待 ChatGPT 退出",
            "任务结束后，在 ChatGPT 中按 Ctrl+Q，\n或右键 ChatGPT 托盘图标选择“退出”。\n退出后将自动重连。",
        ),
        Phase::Stopping => ("正在停止服务", "正在断开手机连接，电脑上的任务继续运行。"),
        Phase::Stopped => (
            "服务已停止",
            "点击启动服务，重新接回手机。电脑上的任务继续运行。",
        ),
    };
    let title = if w.form.phase == form::Phase::Restarting
        && matches!(w.connection.phase, Phase::Preparing | Phase::Stopping)
    {
        "正在重启服务"
    } else {
        title
    };
    // 账号提示只占用已就绪页面的副标题，不替换重启确认、修复进度和故障原因。
    // 从确认页返回时重新使用本轮提示，保留用户原先选择的地址和可选更新入口。
    let notice = match w.connection.phase {
        Phase::Ready | Phase::UpdateAvailable => w.account_notice,
        _ => None,
    };
    SetWindowTextW(w.status, wide(title).as_ptr());
    SetWindowTextW(w.detail, wide(notice.unwrap_or(description)).as_ptr());
    SetWindowTextW(
        GetDlgItem(w.hwnd, REPAIR as i32),
        wide(if w.connection.phase == Phase::UpdateAvailable {
            "更新连接"
        } else if w.connection.fault() && !w.connection.awaiting_restart() {
            "重试连接"
        } else {
            "一键修复"
        })
        .as_ptr(),
    );
    // 与重启确认共用同一个原生按钮。离开等待阶段即恢复原文案和可用状态。
    let waiting = w.connection.phase == Phase::WaitingForExit;
    SetWindowTextW(
        GetDlgItem(w.hwnd, CANCEL_REPAIR as i32),
        wide(if waiting { "取消等待" } else { "取消" }).as_ptr(),
    );
    for id in [REPAIR, CONFIRM_REPAIR, CANCEL_REPAIR, CONNECTION_SETTINGS] {
        let enabled = if waiting {
            id == CANCEL_REPAIR && !w.closing && !w.stopping
        } else {
            !w.form.busy() && !w.connection.busy()
        };
        EnableWindow(GetDlgItem(w.hwnd, id as i32), enabled as i32);
    }
    if let Some(message) = notice {
        w.update_tray(&format!(
            "Codex Remote · {title} · {}",
            message.replace('\n', " ")
        ));
    } else {
        w.update_tray(&format!("Codex Remote · {title}"));
    }
    form::sync(w);
    w.layout();
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn optional_bridge_update_continues_without_waiting_for_ui() {
        let (sender, events) = mpsc::channel();
        assert!(!confirm_prompt(
            &sender,
            RestartPrompt::AdapterUpdate("可选更新"),
            false
        ));
        assert!(matches!(events.try_recv(), Ok(Event::UpdateAvailable)));
        assert!(events.try_recv().is_err());
    }

    #[test]
    fn required_restart_waits_for_an_explicit_card_response() {
        let (sender, events) = mpsc::channel();
        let worker = std::thread::spawn(move || {
            confirm_prompt(&sender, RestartPrompt::Required("尚未共享连接"), false)
        });
        let Event::Confirm { reply, .. } = events
            .recv_timeout(std::time::Duration::from_secs(1))
            .unwrap()
        else {
            panic!("应等待卡片处理故障");
        };
        assert!(!worker.is_finished(), "故障不能未经确认就重启桌面");
        reply.send(false).unwrap();
        assert!(!worker.join().unwrap());
    }

    #[test]
    fn update_approval_is_scoped_to_an_optional_update() {
        let (sender, events) = mpsc::channel();
        assert!(confirm_prompt(
            &sender,
            RestartPrompt::AdapterUpdate("可选更新"),
            true
        ));
        assert!(events.try_recv().is_err());
        let worker = std::thread::spawn(move || {
            confirm_prompt(&sender, RestartPrompt::Required("新的连接故障"), true)
        });
        let Event::Confirm { reply, .. } = events
            .recv_timeout(std::time::Duration::from_secs(2))
            .unwrap()
        else {
            panic!("更新许可不能代替故障修复确认");
        };
        reply.send(false).unwrap();
        assert!(!worker.join().unwrap());
    }
}
