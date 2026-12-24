//! 远程客户端只能消费主机最近一次诊断签发的操作。进程路径、启动参数和
//! 桥接凭据全部来自本机；诊断本身只读，不会因为连接失败而自动重启应用。
use crate::{
    auth::Auth,
    desktop::{self, AttachedConnection, DesktopInstallation},
    desktop_process,
    error::{AppError, Result},
    rpc::Rpc,
};
use serde::Deserialize;
use serde_json::{json, Value};
use std::{
    path::PathBuf,
    sync::{Arc, LazyLock},
    time::Duration,
};
use tokio::sync::{watch, Mutex};
use uuid::Uuid;

static PERMISSION: LazyLock<watch::Sender<bool>> = LazyLock::new(|| watch::channel(false).0);

/// 仅由本机偏好设置调用。关闭后再打开也会让此前的确认失效。
pub fn set_enabled(value: bool) {
    PERMISSION.send_if_modified(|current| {
        let changed = *current != value;
        *current = value;
        changed
    });
}

pub fn enabled() -> bool {
    *PERMISSION.borrow()
}

#[derive(Clone, Copy, Debug, PartialEq, Eq, Deserialize, serde::Serialize)]
#[serde(rename_all = "lowercase")]
enum Action {
    Start,
    Restart,
}

#[derive(Deserialize)]
#[serde(rename_all = "camelCase", deny_unknown_fields)]
struct Request {
    ticket: String,
    action: Action,
    #[serde(default)]
    confirm_restart: bool,
}

#[derive(Clone)]
struct Offer {
    ticket: String,
    action: Action,
    executable: PathBuf,
    generation: u64,
    permission: watch::Receiver<bool>,
}

impl Offer {
    fn valid(&self, rpc: &Rpc) -> bool {
        !rpc.connected()
            && self.generation == rpc.generation()
            && !self.permission.has_changed().unwrap_or(true)
            && *self.permission.borrow()
    }

    fn authorize(&self, request: &Request, rpc: &Rpc) -> Result<()> {
        if !self.valid(rpc) || self.ticket != request.ticket || self.action != request.action {
            return Err(stale());
        }
        if self.action == Action::Restart && !request.confirm_restart {
            return Err(AppError::new(
                409,
                "请先确认重启桌面应用，运行中的任务可能中断。",
            ));
        }
        Ok(())
    }
}

fn stale() -> AppError {
    AppError::new(409, "连接状态已改变，请查看最新的修复提示。")
}

#[derive(Clone)]
pub(crate) struct Snapshot {
    phase: &'static str,
    message: &'static str,
    offer: Option<Offer>,
}

impl Snapshot {
    fn new(phase: &'static str, message: &'static str) -> Self {
        Self {
            phase,
            message,
            offer: None,
        }
    }
}

enum Diagnosis {
    Reuse(AttachedConnection),
    Repair(Action, DesktopInstallation),
}

/// 网关与桌面分开存活。每轮服务只有一个互斥门，定时探测与用户操作不能同时改连。
pub(crate) struct Recovery {
    runtime: PathBuf,
    rpc: Arc<Rpc>,
    gate: Arc<Mutex<()>>,
    state: watch::Sender<Snapshot>,
    stopping: watch::Receiver<bool>,
    #[cfg(any(windows, target_os = "macos"))]
    pub(crate) dot: watch::Sender<Arc<crate::dot::Host>>,
}

impl Recovery {
    pub(crate) fn new(
        runtime: PathBuf,
        rpc: Arc<Rpc>,
        stopping: watch::Receiver<bool>,
    ) -> Arc<Self> {
        Arc::new(Self {
            runtime,
            rpc,
            stopping,
            gate: Arc::new(Mutex::new(())),
            state: watch::channel(Snapshot::new(
                "starting",
                "主机已连接，正在准备 Codex 桌面。",
            ))
            .0,
            #[cfg(any(windows, target_os = "macos"))]
            dot: watch::channel(crate::dot::Host::new(PathBuf::new())).0,
        })
    }

    pub(crate) fn subscribe(&self) -> watch::Receiver<Snapshot> {
        self.state.subscribe()
    }

    pub(crate) fn status(&self) -> Value {
        if self.rpc.connected() {
            return Value::Null;
        }
        let current = self.state.borrow();
        if let Some(offer) = &current.offer {
            if offer.valid(&self.rpc) {
                // 由主机声明本轮重启行为。客户端只展示风险，不能通过请求选择结束方式或传入 PID。
                return json!({"phase":"available","message":current.message,
                    "action":offer.action,"ticket":offer.ticket,
                    "forceStop":cfg!(windows) && offer.action == Action::Restart});
            }
        } else if current.phase != "connected" {
            return json!({"phase":current.phase,"message":current.message});
        }
        json!({"phase":"checking","message":"主机已连接，正在重新检测 Codex 桌面。"})
    }

    fn publish(&self, phase: &'static str, message: &'static str) {
        self.state.send_if_modified(|current| {
            if current.phase == phase && current.message == message {
                return false;
            }
            *current = Snapshot::new(phase, message);
            true
        });
    }

    pub(crate) async fn attach(&self, target: &AttachedConnection) -> Result<()> {
        self.publish("connecting", "正在连接 Codex 桌面…");
        #[cfg(any(windows, target_os = "macos"))]
        // 同一安装切换端口无需替换独立的 Dot 阅览会话。
        if !self.dot.borrow().uses_binary(&target.binary) {
            self.dot
                .send_replace(crate::dot::Host::new(target.binary.clone()));
        }
        self.rpc.attach(target).await?;
        self.publish("connected", "");
        Ok(())
    }

    async fn diagnose(&self) -> Result<Diagnosis> {
        match desktop::reusable(&self.runtime).await {
            Ok(Some(connection)) => return Ok(Diagnosis::Reuse(connection)),
            // 仅握手失败可以继续核验桌面。记录损坏、权限异常等不能推断为需要重启。
            Ok(None) => {}
            Err(error) if error.code == desktop::DESKTOP_RESTART_REQUIRED => {}
            Err(error) => return Err(error),
        }
        let installation = desktop::check().await?;
        let running = desktop_process::running(&installation.executable)?;
        Ok(Diagnosis::Repair(
            if running {
                Action::Restart
            } else {
                Action::Start
            },
            installation,
        ))
    }

    /// 先给原地址的自动重连和桌面自身启动留出时间。两轮相同的进程检查才提供
    /// 操作，避免把短暂退出、更新或切换端口误报成可重启故障。
    pub(crate) async fn monitor(&self) {
        let mut permission = PERMISSION.subscribe();
        let mut previous = None;
        let mut generation = self.rpc.generation();
        loop {
            tokio::select! {
                _ = tokio::time::sleep(Duration::from_secs(5)) => {}
                _ = permission.changed() => { previous = None; }
            }
            let Ok(_guard) = self.gate.try_lock() else {
                previous = None;
                continue;
            };
            if self.rpc.connected() || generation != self.rpc.generation() {
                previous = None;
                generation = self.rpc.generation();
                self.publish("connected", "");
                continue;
            }
            let result = self.diagnose().await;
            if self.rpc.connected() || generation != self.rpc.generation() {
                continue;
            }
            match result {
                Ok(Diagnosis::Reuse(target)) => {
                    previous = None;
                    if self.attach(&target).await.is_err() {
                        self.publish("checking", "正在尝试重新连接 Codex 桌面…");
                    }
                }
                Ok(Diagnosis::Repair(action, installation)) => {
                    let candidate = (action, installation.executable);
                    let stable = previous.as_ref() == Some(&candidate);
                    previous = Some(candidate.clone());
                    if !enabled() {
                        self.publish(
                            "disabled",
                            "主机已连接，Codex 桌面离线。可在电脑偏好设置中开启远程修复。",
                        );
                    } else if !stable {
                        self.publish("checking", "主机已连接，正在重新检测 Codex 桌面。");
                    } else {
                        self.offer(action, candidate.1, generation);
                    }
                }
                Err(_) => {
                    previous = None;
                    self.publish(
                        "manual",
                        "无法核验 Codex 安装、连接记录或进程权限，请在电脑上检查。",
                    );
                }
            }
        }
    }

    fn offer(&self, action: Action, executable: PathBuf, generation: u64) {
        self.state.send_if_modified(|current| {
            if current.offer.as_ref().is_some_and(|old| {
                old.valid(&self.rpc) && old.action == action && old.executable == executable
            }) {
                return false;
            }
            let message = match action {
                Action::Start => "主机已连接，Codex 桌面已退出。",
                // 旧客户端也会展示主机下发的消息，在用户点修复前说明 Windows 的实际行为。
                Action::Restart if cfg!(windows) => {
                    "共享连接已失效。确认后将立即强制结束并重启 Codex，未保存的内容可能丢失。"
                }
                Action::Restart => "主机已连接，Codex 桌面的共享连接已失效。",
            };
            *current = Snapshot {
                phase: "available",
                message,
                offer: Some(Offer {
                    ticket: Uuid::new_v4().to_string(),
                    action,
                    executable,
                    generation,
                    permission: PERMISSION.subscribe(),
                }),
            };
            true
        });
    }

    /// 接收即消耗本轮票据。HTTP 断开不取消已经确认的动作，禁止客户端超时后自动重放。
    pub(crate) async fn request(
        self: &Arc<Self>,
        data: Value,
        auth: Arc<Auth>,
        cookie: String,
    ) -> Result<()> {
        if !enabled() {
            return Err(AppError::new(403, "电脑未开启远程修复。"));
        }
        let request: Request =
            serde_json::from_value(data).map_err(|_| AppError::new(400, "修复参数无效。"))?;
        // 只允许当下有效的请求短暂等待正在进行的只读探测。取得锁后重新读取，
        // 若另一台手机已消费票据，或探测发现故障消失，就不再执行。
        let validate = || {
            let offer = self.state.borrow().offer.clone().ok_or_else(stale)?;
            offer.authorize(&request, &self.rpc)?;
            Ok::<Offer, AppError>(offer)
        };
        validate()?;
        let guard = tokio::time::timeout(Duration::from_secs(6), self.gate.clone().lock_owned())
            .await
            .map_err(|_| AppError::new(409, "正在检查连接，请稍后再试。"))?;
        let offer = validate()?;
        if *self.stopping.borrow() || !auth.authenticated(&cookie).await {
            return Err(AppError::new(401, "主机登录已失效。"));
        }
        self.publish("verifying", "正在重新核验桌面状态…");
        let this = self.clone();
        tokio::spawn(async move {
            let _guard = guard;
            let mut stop = this.stopping.clone();
            if *stop.borrow() {
                return;
            }
            tokio::select! {
                biased;
                _ = stop.changed() => {}
                result = this.execute(offer, &auth, &cookie) => {
                    if let Err(message) = result {
                        this.publish("failed", message);
                    }
                }
            }
        });
        Ok(())
    }

    async fn execute(
        &self,
        offer: Offer,
        auth: &Auth,
        cookie: &str,
    ) -> std::result::Result<(), &'static str> {
        let changed = "状态已改变，已取消修复。正在重新检测。";
        let target = match self.diagnose().await.map_err(|_| changed)? {
            // 确认框打开期间已经恢复时，最多重新附加，不再操作桌面进程。
            Diagnosis::Reuse(target) => target,
            Diagnosis::Repair(action, installation) => {
                let exe =
                    std::env::current_exe().map_err(|_| "无法核验主机程序，请在电脑上检查。")?;
                if action != offer.action
                    || installation.executable != offer.executable
                    || !auth.authenticated(cookie).await
                    || *self.stopping.borrow()
                    || !offer.valid(&self.rpc)
                {
                    return Err(changed);
                }
                let result = match action {
                    Action::Start => {
                        self.publish("launching", "正在启动 Codex 桌面并等待共享连接…");
                        desktop::start_desktop(&self.runtime, &exe, &installation).await
                    }
                    Action::Restart => {
                        // 只在重启票据、确认、登录态和安装路径全部复核通过后结束桌面。
                        // 重新打开前仍会检查是否已有新实例，失败时保留原共享连接记录。
                        self.publish(
                            "restarting",
                            if cfg!(windows) {
                                "正在强制结束已核验的桌面进程…"
                            } else {
                                "正在等待桌面应用正常退出…"
                            },
                        );
                        desktop_process::stop(&installation.executable)
                            .await
                            .map_err(|_| {
                                "无法确认桌面已退出，请在电脑上检查 Codex 或 ChatGPT 的进程和权限后重试。"
                            })?;
                        self.publish("launching", "正在重新打开 Codex 桌面并等待共享连接…");
                        desktop::reopen(&self.runtime, &exe, &installation).await
                    }
                };
                result.map_err(|_| "修复未完成。请检查桌面是否已完全退出、安装和权限是否正常。")?
            }
        };
        self.attach(&target)
            .await
            .map_err(|_| "桌面握手未完成，正在重新检测。")
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[tokio::test]
    async fn only_current_explicitly_confirmed_fault_can_be_consumed_once() {
        let root = tempfile::tempdir().unwrap();
        // 即使所有授权校验均通过，损坏的本地记录也会阻止进程发现与实际启动。
        std::fs::write(root.path().join("desktop-current.json"), b"invalid").unwrap();
        let (_stop, stopping) = watch::channel(false);
        let rpc = Rpc::with_endpoint(None);
        let recovery = Recovery::new(root.path().into(), rpc, stopping);
        let (auth, password) = Auth::open_with_password(root.path(), None).await.unwrap();
        let cookie = auth.login("local", json!(password), false).await.unwrap();
        let submit = |data| recovery.request(data, auth.clone(), cookie.clone());
        let target = root.path().join("fixture");
        assert_eq!(submit(json!({})).await.unwrap_err().status, 403);
        set_enabled(true);
        recovery.offer(Action::Start, target.clone(), 0);
        assert_eq!(recovery.status()["forceStop"], false);
        let issue = || {
            recovery.offer(Action::Restart, target.clone(), 0);
            json!({"ticket":recovery.status()["ticket"],"action":"restart","confirmRestart":true})
        };
        let stale = issue();
        set_enabled(false);
        set_enabled(true);
        assert_eq!(submit(stale).await.unwrap_err().status, 409);
        let current = issue();
        assert_eq!(recovery.status()["forceStop"], cfg!(windows));
        #[cfg(windows)]
        assert!(recovery.status()["message"]
            .as_str()
            .unwrap()
            .contains("强制结束"));
        for (key, value, code) in [
            ("ticket", json!("wrong"), 409),
            ("action", json!("start"), 409),
            ("confirmRestart", json!(false), 409),
            ("forceStop", json!(true), 400),
            ("pid", json!(1234), 400),
            ("command", json!("anything"), 400),
        ] {
            let mut request = current.clone();
            request[key] = value;
            assert_eq!(submit(request).await.unwrap_err().status, code);
        }
        assert_eq!(
            recovery
                .request(current.clone(), auth.clone(), String::new())
                .await
                .unwrap_err()
                .status,
            401
        );
        let (first, second) = tokio::join!(submit(current.clone()), submit(current.clone()));
        assert_ne!(first.is_ok(), second.is_ok());
        let guard = recovery.gate.lock().await;
        assert_eq!(recovery.status()["phase"], "failed");
        drop(guard);
        assert_eq!(submit(current).await.unwrap_err().status, 409);
        set_enabled(false);
    }
}
