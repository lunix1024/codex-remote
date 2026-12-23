//! Dot 私有事件流。一个响应对应一次查看，不订阅普通线程，也不提供终端按键入口。
use super::{
    ApiState, Event, Infallible, IntoResponse, KeepAlive, ReceiverStream, Response, Result, Sse,
};
use serde_json::json;
use std::time::Duration;
use tokio::sync::mpsc;

pub(super) async fn open(state: ApiState, cookie: String) -> Result<Response> {
    let mut account = state.bridge.account_changes();
    let mut view = state
        .dot()
        .open(&cookie, account.clone(), state.stopping.clone())
        .await?;
    let (sender, receiver) = mpsc::channel::<std::result::Result<Event, Infallible>>(3);
    tokio::spawn(async move {
        let mut stopping = state.stopping.clone();
        let mut check = tokio::time::interval(Duration::from_secs(1));
        let mut initial = true;
        loop {
            // 先订阅再核对，覆盖检查过程中登出、停止或本机撤销访问的竞态。
            let changed = state.session_changed.notified();
            tokio::pin!(changed);
            changed.as_mut().enable();
            if *stopping.borrow()
                || account.has_changed().unwrap_or(true)
                || !view.valid()
                || !state.auth.authenticated(&cookie).await
            {
                break;
            }
            let event = if initial {
                initial = false;
                json!({"kind":"loading", "lease":view.id.to_string(), "canSend":view.preference.borrow().send})
            } else {
                tokio::select! {
                    biased;
                    _ = sender.closed() => break,
                    _ = stopping.changed() => break,
                    _ = account.changed() => break,
                    _ = view.preference.changed() => break,
                    _ = &mut changed => continue,
                    _ = check.tick() => continue,
                    next = view.frames.changed() => {
                        if next.is_err() { break; }
                        let Some(frame) = view.frames.borrow_and_update().clone() else { continue };
                        frame
                    }
                }
            };
            if !state.auth.authenticated(&cookie).await
                || *stopping.borrow()
                || account.has_changed().unwrap_or(true)
                || !view.valid()
            {
                break;
            }
            // 传输层不积压历史。错误只包含本机预定义的提示，不能返回终端原始报错。
            let end = event["kind"] == "error";
            if sender
                .try_send(Ok(Event::default().data(event.to_string())))
                .is_err()
                || end
            {
                break;
            }
        }
    });
    Ok(Sse::new(ReceiverStream::new(receiver))
        .keep_alive(KeepAlive::new().interval(Duration::from_secs(15)))
        .into_response())
}
