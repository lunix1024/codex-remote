//! app-server 的单连接 JSON-RPC 客户端。
//!
//! 连接任务独占 WebSocket，业务请求只经过有界队列。每次连接拥有独立 epoch；
//! 断线时所有未确认请求转成“结果未知”，重连只恢复传输，绝不重放写操作。
use crate::error::{AppError, Result};
use crate::prediction::{Endpoint as PredictionEndpoint, Prediction};
use futures_util::{SinkExt, StreamExt};
use serde_json::{json, Value};
use std::{
    collections::HashMap,
    path::PathBuf,
    sync::{
        atomic::{AtomicBool, AtomicU64, Ordering},
        Arc, Mutex,
    },
    time::Duration,
};
use tokio::sync::{broadcast, mpsc, oneshot, watch, Notify};
use tokio_tungstenite::{
    connect_async_with_config,
    tungstenite::{
        client::IntoClientRequest,
        protocol::{Message, WebSocketConfig},
    },
};

#[derive(Clone, Debug)]
pub enum RpcEvent {
    Connected(u64),
    Disconnected(u64),
    Message(u64, Value),
    /// 独立于 JSON-RPC 通知；同名的普通后端消息不能冒充桌面采样回包。
    Prediction(u64, Prediction),
}

#[derive(Clone, PartialEq, Eq)]
struct Target {
    url: String,
    token: String,
    predictions: Option<PredictionEndpoint>,
}

struct Outbound {
    epoch: u64,
    value: Value,
}
struct Pending {
    epoch: u64,
    sender: oneshot::Sender<Result<Value>>,
}
struct Inner {
    // 地址和内部凭据作为一个整体替换，任何时刻只有 run 任务拥有业务连接。
    endpoint: watch::Sender<Option<Target>>,
    // 仅成功握手计数，失败重试不应让手机刚收到的故障确认立即失效。
    generation: AtomicU64,
    connected: AtomicBool,
    running: AtomicBool,
    epoch: AtomicU64,
    serial: AtomicU64,
    version: Mutex<Option<String>>,
    // 以桌面实际启动的后端为准，避免隔离实例的会话文件误写入当前登录用户的文稿。
    codex_home: Mutex<Option<PathBuf>>,
    writer: Mutex<Option<(u64, mpsc::Sender<Outbound>)>>,
    pending: Mutex<HashMap<String, Pending>>,
    events: broadcast::Sender<RpcEvent>,
    changed: Notify,
    stop: watch::Sender<bool>,
}

#[derive(Clone)]
pub struct Rpc {
    inner: Arc<Inner>,
}

/// HTTP 读取被取消时也移除等待项；请求一旦进入发送队列就不能撤回或重放。
struct PendingGuard {
    rpc: Rpc,
    id: String,
}
impl Drop for PendingGuard {
    fn drop(&mut self) {
        self.rpc.inner.pending.lock().unwrap().remove(&self.id);
    }
}

impl Rpc {
    pub fn new(url: String, token: String) -> Arc<Self> {
        Self::with_endpoint(Some((url, token)))
    }

    pub(crate) fn with_endpoint(endpoint: Option<(String, String)>) -> Arc<Self> {
        let (events, _) = broadcast::channel(1024);
        let (stop, _) = watch::channel(false);
        Arc::new(Self {
            inner: Arc::new(Inner {
                endpoint: watch::channel(endpoint.map(|(url, token)| Target {
                    url,
                    token,
                    predictions: None,
                }))
                .0,
                generation: AtomicU64::new(0),
                connected: AtomicBool::new(false),
                running: AtomicBool::new(false),
                epoch: AtomicU64::new(0),
                serial: AtomicU64::new(0),
                version: Mutex::new(None),
                codex_home: Mutex::new(None),
                writer: Mutex::new(None),
                pending: Mutex::new(HashMap::new()),
                events,
                changed: Notify::new(),
                stop,
            }),
        })
    }
    pub(crate) fn generation(&self) -> u64 {
        self.inner.generation.load(Ordering::SeqCst)
    }

    /// 复用既有 Bridge 和操作台账。切换地址只唤醒唯一的连接循环，绝不重放写请求。
    pub(crate) async fn attach(
        &self,
        connection: &crate::desktop::AttachedConnection,
    ) -> Result<()> {
        if !self.connected() {
            let target = Target {
                url: connection.url.clone(),
                token: connection.token.clone(),
                predictions: connection.predictions.clone(),
            };
            self.inner.endpoint.send_if_modified(|current| {
                if current.as_ref() == Some(&target) {
                    return false;
                }
                *current = Some(target);
                true
            });
        }
        self.connect().await
    }

    pub fn connected(&self) -> bool {
        // close 可能与握手完成同时发生；停止标记优先，禁止短暂恢复为可写状态。
        !*self.inner.stop.borrow() && self.inner.connected.load(Ordering::SeqCst)
    }
    pub fn epoch(&self) -> u64 {
        self.inner.epoch.load(Ordering::SeqCst)
    }
    pub fn version(&self) -> Option<String> {
        self.inner.version.lock().unwrap().clone()
    }
    pub(crate) fn codex_home(&self) -> Option<PathBuf> {
        self.inner.codex_home.lock().unwrap().clone()
    }
    pub fn subscribe(&self) -> broadcast::Receiver<RpcEvent> {
        self.inner.events.subscribe()
    }

    /// 并发 connect 共享同一个后台任务；调用者只等待握手，不会创建第二条连接。
    pub async fn connect(&self) -> Result<()> {
        if *self.inner.stop.borrow() {
            return Err(AppError::new(503, "Codex 连接已关闭"));
        }
        if !self.inner.running.swap(true, Ordering::SeqCst) {
            let this = self.clone();
            tokio::spawn(async move {
                this.run().await;
            });
        }
        tokio::time::timeout(Duration::from_secs(12), async {
            loop {
                let changed = self.inner.changed.notified();
                if self.connected() {
                    return Ok(());
                }
                if *self.inner.stop.borrow() {
                    return Err(AppError::new(503, "Codex 连接已关闭"));
                }
                changed.await;
            }
        })
        .await
        .map_err(|_| AppError::new(503, "无法连接桌面共享后端，请检查桌面是否仍在运行"))?
    }

    async fn run(&self) {
        let mut stop = self.inner.stop.subscribe();
        let mut endpoint = self.inner.endpoint.subscribe();
        loop {
            if *stop.borrow() {
                break;
            }
            let target = endpoint.borrow_and_update().clone();
            let Some(target) = target else {
                tokio::select! { _ = stop.changed() => {}, _ = endpoint.changed() => {} }
                continue;
            };
            tokio::select! {
                biased;
                _ = stop.changed() => {},
                _ = endpoint.changed() => {},
                _ = self.session(target) => {},
            }
            self.disconnected(self.epoch());
            if *stop.borrow() {
                break;
            }
            tokio::select! {
                _ = endpoint.changed() => {},
                _ = tokio::time::sleep(Duration::from_secs(2)) => {},
                _ = stop.changed() => {},
            }
        }
        self.inner.running.store(false, Ordering::SeqCst);
        self.inner.changed.notify_waiters();
    }

    async fn session(&self, target: Target) -> Result<()> {
        let Target {
            url,
            token,
            predictions,
        } = target;
        // 错误消息使用固定业务文案，底层握手错误可能包含带 Authorization 的请求。
        let mut request = url
            .into_client_request()
            .map_err(|_| AppError::new(503, "桌面连接地址无效"))?;
        request.headers_mut().insert(
            "Authorization",
            format!("Bearer {token}")
                .parse()
                .map_err(|_| AppError::new(503, "桌面连接凭据无效"))?,
        );
        let config = WebSocketConfig::default()
            .max_message_size(Some(32 * 1024 * 1024))
            .max_frame_size(Some(32 * 1024 * 1024));
        let (mut socket, _) = tokio::time::timeout(
            Duration::from_secs(5),
            connect_async_with_config(request, Some(config), false),
        )
        .await
        .map_err(|_| AppError::new(503, "连接桌面后端超时"))?
        .map_err(|_| AppError::new(503, "无法连接桌面后端"))?;
        let epoch = self.inner.epoch.fetch_add(1, Ordering::SeqCst) + 1;
        let init_id = format!("host-init-{epoch}");
        socket.send(Message::Text(json!({ "id":init_id, "method":"initialize", "params": {
            "clientInfo": {"name":"codex_remote_host", "title":"Codex Remote", "version":env!("CARGO_PKG_VERSION")},
            "capabilities":{"experimentalApi":true,"requiredHumanApproval":true}
        }}).to_string().into())).await.map_err(|_| AppError::new(503, "桌面初始化发送失败"))?;
        let result = tokio::time::timeout(Duration::from_secs(10), async {
            loop {
                match socket.next().await {
                    Some(Ok(Message::Text(text))) => {
                        let value: Value = serde_json::from_str(&text)
                            .map_err(|_| AppError::new(502, "桌面返回了无效协议消息"))?;
                        if value.get("id") == Some(&Value::String(init_id.clone())) {
                            if value.get("error").is_some() {
                                return Err(AppError::new(503, "桌面拒绝初始化共享连接"));
                            }
                            return Ok(value.get("result").cloned().unwrap_or(Value::Null));
                        }
                        let _ = self.inner.events.send(RpcEvent::Message(epoch, value));
                    }
                    Some(Ok(Message::Ping(bytes))) => {
                        socket
                            .send(Message::Pong(bytes))
                            .await
                            .map_err(|_| AppError::new(503, "桌面连接中断"))?;
                    }
                    Some(Ok(Message::Pong(_))) => {}
                    _ => return Err(AppError::new(503, "桌面初始化期间连接中断")),
                }
            }
        })
        .await
        .map_err(|_| AppError::new(503, "桌面初始化超时"))??;
        socket
            .send(Message::Text(
                json!({"method":"initialized"}).to_string().into(),
            ))
            .await
            .map_err(|_| AppError::new(503, "桌面初始化发送失败"))?;
        let (sender, mut outgoing) = mpsc::channel::<Outbound>(128);
        *self.inner.version.lock().unwrap() = result
            .get("userAgent")
            .and_then(Value::as_str)
            .map(str::to_owned);
        // 每次握手都覆盖旧值，缺失时不能沿用另一个实例的目录。
        *self.inner.codex_home.lock().unwrap() = result["codexHome"].as_str().map(Into::into);
        *self.inner.writer.lock().unwrap() = Some((epoch, sender));
        self.inner.generation.fetch_add(1, Ordering::SeqCst);
        self.inner.connected.store(true, Ordering::SeqCst);
        let _ = self.inner.events.send(RpcEvent::Connected(epoch));
        self.inner.changed.notify_waiters();
        // 只有本次共享连接握手成功后才接收预测，不等待附加通道就绪。主连接结束时
        // 直接丢弃这个 future，确保切换桌面实例不会继续收到上个实例的建议。
        let listen = || {
            PredictionEndpoint::listen(predictions.clone(), |prediction| {
                let _ = self
                    .inner
                    .events
                    .send(RpcEvent::Prediction(epoch, prediction));
            })
        };
        let suggestions = listen();
        tokio::pin!(suggestions);
        loop {
            tokio::select! {
                never = &mut suggestions => match never {},
                next = outgoing.recv() => {
                    let Some(next) = next else { break; };
                    if next.epoch != epoch { continue; }
                    socket.send(Message::Text(next.value.to_string().into())).await.map_err(|_| AppError::unknown(503,"Codex 连接中断，操作结果待确认"))?;
                },
                next = socket.next() => {
                    match next {
                        Some(Ok(Message::Text(text))) => {
                            let value: Value = serde_json::from_str(&text).map_err(|_| AppError::new(502,"桌面返回了无效协议消息"))?;
                            if value.get("id").is_some() && value.get("method").is_none() {
                                if let Some(id) = value["id"].as_str() {
                                    if let Some(pending) = self.inner.pending.lock().unwrap().remove(id) {
                                        if pending.epoch == epoch {
                                            let result = if let Some(error) = value.get("error") {
                                                Err(AppError::new(if error["code"].as_i64() == Some(-32602) {400} else {409}, error["message"].as_str().unwrap_or("Codex 拒绝了该操作")))
                                            } else { Ok(value.get("result").cloned().unwrap_or(Value::Null)) };
                                            let _ = pending.sender.send(result);
                                        }
                                    }
                                }
                            } else {
                                // 换号时仅清空 Bridge 缓存还不够。旧 TCP 缓冲中可能已有未读建议，
                                // 先关闭该连接，再由新连接只接收换号后产生的结果。
                                if value["method"] == "account/updated" && value.get("id").is_none() {
                                    suggestions.set(listen());
                                }
                                let _ = self.inner.events.send(RpcEvent::Message(epoch,value));
                            }
                        },
                        Some(Ok(Message::Ping(bytes))) => { socket.send(Message::Pong(bytes)).await.map_err(|_| AppError::new(503,"桌面连接中断"))?; },
                        Some(Ok(Message::Pong(_))) => {},
                        _ => break,
                    }
                }
            }
        }
        Ok(())
    }

    fn disconnected(&self, epoch: u64) {
        self.inner.connected.store(false, Ordering::SeqCst);
        *self.inner.writer.lock().unwrap() = None;
        let pending = std::mem::take(&mut *self.inner.pending.lock().unwrap());
        for (_, request) in pending {
            let _ = request.sender.send(Err(AppError::unknown(
                503,
                "Codex 连接中断，操作结果待确认",
            )));
        }
        let _ = self.inner.events.send(RpcEvent::Disconnected(epoch));
        self.inner.changed.notify_waiters();
    }

    pub async fn call(&self, method: &str, params: Value) -> Result<Value> {
        self.call_timeout(method, params, Duration::from_secs(30))
            .await
    }

    pub async fn call_timeout(
        &self,
        method: &str,
        params: Value,
        timeout: Duration,
    ) -> Result<Value> {
        let (epoch, writer) = self
            .inner
            .writer
            .lock()
            .unwrap()
            .clone()
            .filter(|_| self.connected())
            .ok_or_else(|| AppError::new(503, "Codex 尚未连接"))?;
        let id = format!(
            "host-{epoch}-{}",
            self.inner.serial.fetch_add(1, Ordering::SeqCst)
        );
        let (sender, receiver) = oneshot::channel();
        self.inner
            .pending
            .lock()
            .unwrap()
            .insert(id.clone(), Pending { epoch, sender });
        let _guard = PendingGuard {
            rpc: self.clone(),
            id: id.clone(),
        };
        // 登记和入队之间若断线，旧队列会关闭；从不把这次消息重新送入新连接队列。
        let value = json!({"id":id,"method":method,"params":params});
        let result = tokio::time::timeout(timeout, async {
            writer
                .send(Outbound { epoch, value })
                .await
                .map_err(|_| AppError::unknown(503, "Codex 连接中断，操作结果待确认"))?;
            receiver
                .await
                .map_err(|_| AppError::unknown(503, "Codex 连接中断，操作结果待确认"))?
        })
        .await
        .unwrap_or_else(|_| {
            Err(AppError::unknown(
                504,
                "请求超时，结果待确认；请核对会话后再操作",
            ))
        });
        self.inner.pending.lock().unwrap().remove(&id);
        result
    }

    pub async fn respond(&self, id: Value, result: Value) -> Result<()> {
        self.respond_at(self.epoch(), id, result).await
    }
    pub async fn respond_at(&self, expected_epoch: u64, id: Value, result: Value) -> Result<()> {
        let (epoch, sender) = self
            .inner
            .writer
            .lock()
            .unwrap()
            .clone()
            .filter(|(epoch, _)| self.connected() && *epoch == expected_epoch)
            .ok_or_else(|| AppError::new(409, "连接已失效，请重新核对请求"))?;
        tokio::time::timeout(
            Duration::from_secs(5),
            sender.send(Outbound {
                epoch,
                value: json!({"id":id,"result":result}),
            }),
        )
        .await
        .map_err(|_| AppError::unknown(504, "审批发送超时，结果待确认"))?
        .map_err(|_| AppError::unknown(503, "审批连接已断开，结果待确认"))
    }
    pub fn close(&self) {
        self.inner.stop.send_replace(true);
        self.disconnected(self.epoch());
    }
}

#[cfg(test)]
pub(crate) mod test_support {
    use super::*;
    use tokio::net::TcpListener;
    use tokio_tungstenite::accept_async;
    pub type Calls = Arc<Mutex<Vec<Value>>>;
    /// 测试只连接临时回环 WebSocket；模型、账号和真实桌面都不会参与。
    pub async fn mock(
        handler: impl Fn(&str, &Value) -> Value + Send + Sync + 'static,
    ) -> (
        Arc<Rpc>,
        broadcast::Sender<Value>,
        Calls,
        tokio::task::JoinHandle<()>,
    ) {
        let listener = TcpListener::bind("127.0.0.1:0").await.unwrap();
        let address = listener.local_addr().unwrap();
        let (events, _) = broadcast::channel::<Value>(128);
        let event_source = events.clone();
        let calls = Arc::new(Mutex::new(Vec::new()));
        let saved = calls.clone();
        let handler = Arc::new(handler);
        let home = tempfile::tempdir().unwrap();
        let task = tokio::spawn(async move {
            while let Ok((socket, _)) = listener.accept().await {
                let mut events = event_source.subscribe();
                let handler = handler.clone();
                let calls = saved.clone();
                let codex_home = home.path().join(".codex");
                tokio::spawn(async move {
                    let mut ws = accept_async(socket).await.unwrap();
                    loop {
                        tokio::select! {
                            event=events.recv()=>{if let Ok(event)=event {
                                if event.is_null() { let _ = ws.close(None).await; break; }
                                if ws.send(Message::Text(event.to_string().into())).await.is_err(){break;}
                            }},
                            input=ws.next()=>{
                                let Some(Ok(Message::Text(text)))=input else {break;}; let message:Value=serde_json::from_str(&text).unwrap();
                                calls.lock().unwrap().push(message.clone());
                                if let Some(method)=message["method"].as_str() {
                                    if message.get("id").is_none(){continue;}
                                    let mut response=if method=="initialize"{json!({"result":{"userAgent":"mock-runtime","codexHome":codex_home}})}else{handler(method,&message["params"])};
                                    if response.is_null(){continue;}
                                    response["id"]=message["id"].clone();
                                    if ws.send(Message::Text(response.to_string().into())).await.is_err(){break;}
                                }
                            }
                        }
                    }
                });
            }
        });
        let rpc = Rpc::new(format!("ws://{address}"), "test-token".into());
        rpc.connect().await.unwrap();
        (rpc, events, calls, task)
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    async fn wait_for_call(calls: &test_support::Calls, method: &str) {
        tokio::time::timeout(Duration::from_secs(2), async {
            loop {
                if calls.lock().unwrap().iter().any(|c| c["method"] == method) {
                    return;
                }
                tokio::time::sleep(Duration::from_millis(5)).await;
            }
        })
        .await
        .unwrap();
    }
    #[tokio::test]
    async fn concurrent_connect_and_calls_use_one_initialized_socket() {
        let (rpc, _, calls, task) = test_support::mock(|_, params| json!({"result":params})).await;
        let (a, b) = tokio::join!(rpc.connect(), rpc.connect());
        a.unwrap();
        b.unwrap();
        assert_eq!(
            rpc.call("echo", json!({"x":1})).await.unwrap(),
            json!({"x":1})
        );
        assert_eq!(
            calls
                .lock()
                .unwrap()
                .iter()
                .filter(|v| v["method"] == "initialize")
                .count(),
            1
        );
        rpc.close();
        task.abort();
    }
    #[tokio::test]
    async fn timeout_is_unknown_and_does_not_replay_request() {
        let (rpc, _, calls, task) = test_support::mock(|_, _| Value::Null).await;
        let error = rpc
            .call_timeout("turn/start", json!({}), Duration::from_millis(30))
            .await
            .unwrap_err();
        assert!(error.uncertain);
        assert_eq!(error.status, 504);
        tokio::time::sleep(Duration::from_millis(50)).await;
        assert_eq!(
            calls
                .lock()
                .unwrap()
                .iter()
                .filter(|v| v["method"] == "turn/start")
                .count(),
            1
        );
        rpc.close();
        task.abort();
    }
    #[tokio::test]
    async fn stale_approval_epoch_is_rejected_before_sending() {
        let (rpc, _, calls, task) = test_support::mock(|_, _| json!({"result":{}})).await;
        assert_eq!(
            rpc.respond_at(rpc.epoch() + 1, json!(7), json!({"decision":"accept"}))
                .await
                .unwrap_err()
                .status,
            409
        );
        assert!(!calls
            .lock()
            .unwrap()
            .iter()
            .any(|v| v.get("result").is_some()));
        rpc.close();
        task.abort();
    }
    #[tokio::test]
    async fn disconnect_marks_pending_unknown_and_reconnect_never_replays_it() {
        let (rpc, events, calls, task) = test_support::mock(|method, _| {
            if method == "turn/start" {
                Value::Null
            } else {
                json!({"result":{"ready":true}})
            }
        })
        .await;
        let epoch = rpc.epoch();
        let writer = rpc.clone();
        let pending =
            tokio::spawn(async move { writer.call("turn/start", json!({"input":"once"})).await });
        wait_for_call(&calls, "turn/start").await;
        events.send(Value::Null).unwrap();
        let error = pending.await.unwrap().unwrap_err();
        assert!(error.uncertain);
        rpc.connect().await.unwrap();
        assert!(rpc.epoch() > epoch);
        assert_eq!(
            rpc.call("check", json!({})).await.unwrap(),
            json!({"ready":true})
        );
        assert_eq!(
            calls
                .lock()
                .unwrap()
                .iter()
                .filter(|c| c["method"] == "turn/start")
                .count(),
            1
        );
        assert_eq!(
            rpc.respond_at(epoch, json!(1), json!({}))
                .await
                .unwrap_err()
                .status,
            409
        );
        rpc.close();
        task.abort();
    }
    #[tokio::test]
    async fn cancelling_a_read_releases_pending_state_without_resending() {
        let (rpc, _, calls, task) = test_support::mock(|_, _| Value::Null).await;
        let reader = rpc.clone();
        let reading = tokio::spawn(async move {
            reader
                .call("thread/read", json!({"threadId":"cancelled"}))
                .await
        });
        wait_for_call(&calls, "thread/read").await;
        reading.abort();
        let _ = reading.await;
        assert!(rpc.inner.pending.lock().unwrap().is_empty());
        assert_eq!(
            calls
                .lock()
                .unwrap()
                .iter()
                .filter(|c| c["method"] == "thread/read")
                .count(),
            1
        );
        rpc.close();
        task.abort();
    }
}
