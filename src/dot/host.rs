//! 每台主机同一时刻只驱动一个本地 TUI。新连接不复用上一位查看者的历史。
use super::{outbound, preference, terminal, Access};
use crate::{
    desktop,
    error::{AppError, Result},
};
use serde_json::{json, Value};
use std::{
    path::PathBuf,
    sync::{Arc, Mutex},
    time::{Duration, Instant},
};
use tokio::sync::{watch, OnceCell, Semaphore};
use uuid::Uuid;

const LEASE_TTL: Duration = Duration::from_secs(60);

pub(crate) struct Host {
    binary: PathBuf,
    capable: OnceCell<bool>,
    slot: Arc<Semaphore>,
    active: Mutex<Option<Lease>>,
}

struct Lease {
    id: Uuid,
    cookie: String,
    renewed: Instant,
    outbox: Option<outbound::Outbox>,
}

impl Lease {
    fn current(&self, id: Uuid) -> bool {
        self.id == id && self.renewed.elapsed() < LEASE_TTL
    }
}

pub(crate) struct View {
    host: Arc<Host>,
    pub(crate) id: Uuid,
    pub(crate) preference: watch::Receiver<Access>,
    pub(crate) frames: watch::Receiver<Option<Value>>,
}

impl Host {
    pub(crate) fn uses_binary(&self, path: &std::path::Path) -> bool {
        self.binary == path
    }

    pub(crate) fn new(binary: PathBuf) -> Arc<Self> {
        Arc::new(Self {
            binary,
            capable: OnceCell::new(),
            slot: Arc::new(Semaphore::new(1)),
            active: Mutex::new(None),
        })
    }

    /// 查能力只执行内置 CLI 的本地功能清单，不开房间，不读取认证文件。
    /// 关闭时连清单也不查询；同一服务的并发状态请求只执行一次检查。
    pub(crate) async fn status(&self) -> Value {
        let setting = preference();
        let enabled = setting.borrow().enabled;
        let available = enabled
            && *self
                .capable
                .get_or_init(|| async {
                    desktop::is_bundled_binary(&self.binary)
                        && desktop::native_file(&self.binary).await.is_ok()
                        && terminal::supports_dot(&self.binary).await
                })
                .await;
        let access = *setting.borrow();
        json!({"enabled":access.enabled, "available":access.enabled && available,"canSend":access.send && available})
    }

    pub(crate) async fn open(
        self: &Arc<Self>,
        cookie: &str,
        account: watch::Receiver<()>,
        stopping: watch::Receiver<bool>,
    ) -> Result<View> {
        let preference = preference();
        if self.status().await["available"] != true {
            return Err(AppError::new(
                403,
                "此主机尚未允许查看 Dot，或内置 Codex 不支持 Dot。",
            ));
        }
        // 刷新时旧连接的关闭可能稍晚到达。只等它回收，不抢占别的客户端。
        let permit =
            tokio::time::timeout(Duration::from_secs(2), self.slot.clone().acquire_owned())
                .await
                .map_err(|_| AppError::new(409, "另一台设备正在查看 Dot，请稍后重试。"))?
                .map_err(|_| AppError::new(503, "主机正在关闭。"))?;
        desktop::native_file(&self.binary).await?;
        if preference.has_changed().unwrap_or(true) || !preference.borrow().enabled {
            return Err(AppError::new(403, "Dot 访问设置已变更，请重新打开。"));
        }
        let id = Uuid::new_v4();
        // 只给获准发送的这次查看分配本地输入通道。不能通过 HTTP 请求另起终端。
        let host = Arc::downgrade(self);
        let (outbox, inbox) = outbound::channel(move || {
            !account.has_changed().unwrap_or(true)
                && !*stopping.borrow()
                && host.upgrade().is_some_and(|host| {
                    host.active
                        .lock()
                        .unwrap()
                        .as_ref()
                        .is_some_and(|lease| lease.current(id))
                })
        });
        *self.active.lock().unwrap() = Some(Lease {
            id,
            cookie: cookie.to_owned(),
            renewed: Instant::now(),
            outbox: preference.borrow().send.then_some(outbox),
        });
        let (tx, frames) = watch::channel(None);
        let binary = self.binary.clone();
        let enabled = preference.clone();
        tokio::task::spawn_blocking(move || {
            let _permit = permit;
            // 持有信号量直至子进程确实退出。只保留最新快照，慢连接不积压正文。
            if tx.is_closed() || enabled.has_changed().unwrap_or(true) {
                return;
            }
            if let Err(message) = terminal::run(&binary, &tx, &enabled, inbox) {
                tx.send_replace(Some(json!({"kind":"error","message":message})));
            }
        });
        Ok(View {
            host: self.clone(),
            id,
            preference,
            frames,
        })
    }

    /// 发送与查看共用原有登录 Cookie 和查看编号。先在锁内完成去重登记，再异步等回显。
    pub(crate) async fn send(
        &self,
        cookie: &str,
        lease_id: String,
        request_id: String,
        text: String,
        authorized: impl Fn() -> bool + Send + Sync + 'static,
    ) -> Result<Value> {
        let request =
            Uuid::parse_str(&request_id).map_err(|_| AppError::new(400, "Dot 消息编号无效。"))?;
        let result = {
            let mut active = self.active.lock().unwrap();
            let Some(lease) = active.as_mut().filter(|lease| {
                lease.cookie == cookie
                    && Uuid::parse_str(&lease_id).is_ok_and(|id| lease.current(id))
            }) else {
                return Err(AppError::new(410, "Dot 查看已结束，请重新打开。"));
            };
            let outbox = lease
                .outbox
                .as_mut()
                .filter(|_| preference().borrow().send)
                .ok_or_else(|| AppError::new(403, "主机没有允许本次 Dot 对话发送消息。"))?;
            outbox.submit(request, text, authorized)?
        };
        let status = outbound::wait(result).await?;
        Ok(json!({"ok":true,"requestId":request_id,"status":status}))
    }

    /// 续期只确认客户端还在前台。绑定原登录会话和本次随机编号，旧请求不能续新页面。
    pub(crate) fn renew(&self, cookie: &str, id: &str) -> Result<()> {
        let mut active = self.active.lock().unwrap();
        if let Some(lease) = active.as_mut().filter(|lease| {
            lease.cookie == cookie
                && Uuid::parse_str(id).is_ok_and(|id| lease.current(id))
                && preference().borrow().enabled
        }) {
            lease.renewed = Instant::now();
            return Ok(());
        }
        Err(AppError::new(410, "Dot 查看已结束，请重新打开。"))
    }
}

impl View {
    pub(crate) fn valid(&self) -> bool {
        !self.preference.has_changed().unwrap_or(true)
            && self
                .host
                .active
                .lock()
                .unwrap()
                .as_ref()
                .is_some_and(|lease| lease.current(self.id))
    }
}

impl Drop for View {
    fn drop(&mut self) {
        // 关闭 frames 接收端即可中止终端任务。即使旧流的清理迟到，也不影响新连接。
        self.host
            .active
            .lock()
            .unwrap()
            .take_if(|lease| lease.id == self.id);
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn expired_view_cannot_resume_or_clear_a_new_view() {
        // 构造断网场景，无需等待一分钟，也不会启动真实 CLI 或改变全局主机偏好。
        let host = Host::new(PathBuf::new());
        let (_switch, preference) = watch::channel(Access {
            enabled: true,
            send: false,
        });
        let (_frames, frames) = watch::channel(None);
        let id = Uuid::new_v4();
        let view = View {
            host: host.clone(),
            id,
            preference,
            frames,
        };
        *host.active.lock().unwrap() = Some(Lease {
            id,
            cookie: "test".into(),
            outbox: None,
            renewed: Instant::now(),
        });
        assert!(view.valid());
        host.active.lock().unwrap().as_mut().unwrap().renewed -= LEASE_TTL;
        assert!(!view.valid());
        assert_eq!(host.renew("test", &id.to_string()).unwrap_err().status, 410);
        let next = Uuid::new_v4();
        *host.active.lock().unwrap() = Some(Lease {
            id: next,
            cookie: "test".into(),
            outbox: None,
            renewed: Instant::now(),
        });
        drop(view);
        assert!(host.active.lock().unwrap().as_ref().unwrap().current(next));
    }
}
