//! 单次查看内的发送通道。HTTP 端只能提交正文，不接受指定终端、房间或按键。
//! 每条消息只有本次终端能消费一次。请求超时、切换账号或丢失回显都不得重放。
use super::screen::Message;
use crate::error::{AppError, Result};
use sha2::{Digest, Sha256};
use std::{
    collections::HashMap,
    sync::{
        atomic::{AtomicBool, Ordering},
        Arc,
    },
    time::{Duration, Instant},
};
use tokio::sync::{mpsc, watch};
use uuid::Uuid;

pub(super) type Receipt = watch::Receiver<Option<Result<&'static str>>>;
// Windows 的终端写线程要在落笔前重查当前授权，不能只使用排队前的结果。
type Check = Arc<dyn Fn() -> bool + Send + Sync>;

pub(super) struct Outbox {
    ready: Arc<AtomicBool>,
    sender: mpsc::Sender<Request>,
    // 只在本次查看的内存里保留编号、内容摘要和结果。达到上限后要求重新打开，
    // 不能偷偷淘汰旧编号，否则迟到的重复请求可能再次触发发送。
    receipts: HashMap<Uuid, ([u8; 32], Receipt)>,
}

pub(super) struct Inbox {
    ready: Arc<AtomicBool>,
    receiver: mpsc::Receiver<Request>,
    connection: mpsc::WeakSender<Request>,
    active: Check,
}

pub(super) fn channel(active: impl Fn() -> bool + Send + Sync + 'static) -> (Outbox, Inbox) {
    let (sender, receiver) = mpsc::channel(1);
    let connection = sender.downgrade();
    let ready = Arc::new(AtomicBool::new(false));
    (
        Outbox {
            ready: ready.clone(),
            sender,
            receipts: HashMap::new(),
        },
        Inbox {
            ready,
            receiver,
            connection,
            active: Arc::new(active),
        },
    )
}

impl Inbox {
    pub(super) fn pending(&self) -> bool {
        !self.receiver.is_empty()
    }
    pub(super) fn set_ready(&self) {
        self.ready.store(true, Ordering::Release);
    }

    pub(super) fn next(&mut self) -> Option<Request> {
        self.receiver.try_recv().ok()
    }

    /// 不复制消息正文，也不延长发送端的寿命。登录核验可能阻塞，返回后再次
    /// 核对租约、连接及请求时限，再由调用者检查当前页面和本机权限。
    pub(super) fn write_check(&self, request: &Request) -> impl Fn() -> bool + Send + 'static {
        let connection = self.connection.clone();
        let active = self.active.clone();
        let authorized = request.authorized.clone();
        let started = request.started;
        move || {
            authorized()
                && active()
                && connection.strong_count() > 0
                && started.elapsed() < Duration::from_secs(6)
        }
    }
}

fn validate(text: String) -> Result<String> {
    let normalized = text.replace("\r\n", "\n");
    let text = normalized.trim();
    if text.is_empty() || text.chars().count() > 1000 {
        return Err(AppError::new(400, "Dot 消息需要 1 至 1000 个字符。"));
    }
    // 换行只在确认终端支持括号粘贴时才进入粘贴块。其余控制字符一律拒绝，
    // 包括转义序列、单独的回车和可提前终止粘贴的字节。
    if normalized.chars().any(|c| c.is_control() && c != '\n') || text.starts_with(['/', '!']) {
        return Err(AppError::new(
            400,
            "仅支持普通文字，不能包含控制字符或以 /、! 开头。",
        ));
    }
    if text
        .split_whitespace()
        .next_back()
        .is_some_and(|word| word.starts_with(['@', '$']))
    {
        return Err(AppError::new(
            400,
            "末尾的 @ 或 $ 可能打开补全菜单，请改为普通文字。",
        ));
    }
    Ok(text.to_owned())
}

impl Outbox {
    pub(super) fn submit(
        &mut self,
        id: Uuid,
        text: String,
        authorized: impl Fn() -> bool + Send + Sync + 'static,
    ) -> Result<Receipt> {
        let text = validate(text)?;
        let digest: [u8; 32] = Sha256::digest(text.as_bytes()).into();
        if let Some((old, result)) = self.receipts.get(&id) {
            if old != &digest {
                return Err(AppError::new(409, "同一消息编号不能提交不同内容。"));
            }
            return Ok(result.clone());
        }
        if self.receipts.len() >= 256 {
            return Err(AppError::new(409, "请刷新 Dot 对话后再发送。"));
        }
        if !self.ready.load(Ordering::Acquire)
            || self.receipts.values().any(|(_, r)| r.borrow().is_none())
        {
            return Err(AppError::new(409, "Dot 尚未就绪或上一条消息正在发送。"));
        }
        let (result, receipt) = watch::channel(None);
        let request = Request {
            id,
            text,
            result,
            started: Instant::now(),
            authorized: Arc::new(authorized),
            submitted: false,
        };
        self.sender
            .try_send(request)
            .map_err(|_| AppError::new(409, "Dot 连接不可用，请刷新后重试。"))?;
        self.receipts.insert(id, (digest, receipt.clone()));
        Ok(receipt)
    }
}

pub(super) async fn wait(mut receipt: Receipt) -> Result<&'static str> {
    // HTTP 连接中断不影响已经发出的操作。相同编号可取回结果，绝不驱动第二次回车。
    let outcome = tokio::time::timeout(Duration::from_secs(18), async {
        loop {
            if let Some(result) = receipt.borrow_and_update().clone() {
                return result;
            }
            if receipt.changed().await.is_err() {
                return Ok("unknown");
            }
        }
    })
    .await;
    outcome.unwrap_or(Ok("unknown"))
}

pub(super) struct Request {
    // POST 和独立事件流可能先后到达。取消只关联这次请求，不把草稿带入错误帧。
    pub(super) id: Uuid,
    pub(super) text: String,
    result: watch::Sender<Option<Result<&'static str>>>,
    started: Instant,
    authorized: Check,
    submitted: bool,
}

impl Request {
    pub(super) fn reject(self, reason: &'static str) {
        self.result
            .send_replace(Some(Err(AppError::new(409, reason))));
    }

    pub(super) fn mark_submitted(&mut self) {
        self.submitted = true;
    }

    pub(super) fn echoed(self) {
        self.result.send_replace(Some(Ok("echoed")));
    }
}

impl Drop for Request {
    fn drop(&mut self) {
        if self.result.borrow().is_none() {
            // 回车前可明确告知未发送。开始写入回车后，即使进程退出也不能宣称失败。
            let fallback = if self.submitted {
                Ok("unknown")
            } else {
                Err(AppError::new(
                    409,
                    "未能在 Dot 输入框中确认正文，未发送。请刷新后重试。",
                ))
            };
            self.result.send_replace(Some(fallback));
        }
    }
}

/// 只承认原有可见序列之后出现的本人消息。相同历史、旧消息重绘、Dot 自己的
/// 回复都不能作为发送凭据。屏幕无稳定 ID，无法判断的情况交给用户核对。
pub(super) fn has_echo(before: &[Message], after: &[Message], text: &str) -> bool {
    let overlap = (0..=before.len().min(after.len()))
        .rev()
        .find(|&n| before[before.len() - n..] == after[..n])
        .unwrap_or(0);
    let matches = |m: &&Message| m.mine && m.text == text;
    after[overlap..].iter().any(|m| matches(&m))
        && (overlap > 0
            || after.iter().filter(matches).count() > before.iter().filter(matches).count())
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn validate_only_accepts_text_with_safe_line_breaks() {
        assert_eq!(validate("  甲\r\n乙  ".into()).unwrap(), "甲\n乙");
        for text in [
            "\u{1b}[201~",
            "换\r行",
            "\t文字",
            "  /quit",
            "!pwd",
            "hi @a",
            "hi $tool",
            "\u{9b}",
            "   ",
        ] {
            assert!(validate(text.into()).is_err());
        }
        assert!(validate("字".repeat(1000)).is_ok());
        assert!(validate("字".repeat(1001)).is_err());
    }

    #[tokio::test]
    async fn view_loss_before_and_after_enter_have_different_outcomes() {
        let (mut outbox, mut inbox) = channel(|| true);
        let id = Uuid::new_v4();
        assert!(outbox.submit(id, "未就绪".into(), || true).is_err());
        inbox.set_ready();
        let result = outbox.submit(id, "无权发送".into(), || false).unwrap();
        let queued = inbox.next().unwrap();
        assert!(!inbox.write_check(&queued)());
        drop(queued);
        assert_eq!(wait(result).await.unwrap_err().status, 409);

        let second = Uuid::new_v4();
        let result = outbox.submit(second, "已提交".into(), || true).unwrap();
        let mut queued = inbox.next().unwrap();
        assert!(inbox.write_check(&queued)());
        assert!(outbox
            .submit(Uuid::new_v4(), "并发".into(), || true)
            .is_err());
        queued.mark_submitted();
        drop(queued);
        assert_eq!(wait(result).await.unwrap(), "unknown");
        let same = outbox.submit(second, "已提交".into(), || true).unwrap();
        assert_eq!(wait(same).await.unwrap(), "unknown");
        assert!(!inbox.pending());
    }

    #[test]
    fn queued_check_does_not_keep_a_closed_view_alive() {
        // 即使请求已经离开队列，断开查看后不能再由写线程消费回车。
        let (mut outbox, mut inbox) = channel(|| true);
        inbox.set_ready();
        outbox
            .submit(Uuid::new_v4(), "测试".into(), || true)
            .unwrap();
        let request = inbox.next().unwrap();
        let check = inbox.write_check(&request);
        assert!(check());
        drop(outbox);
        assert!(!check());
    }

    #[test]
    fn ignores_existing_text_or_another_speakers_reply() {
        let mine = Message {
            time: "09:41".into(),
            speaker: "you".into(),
            mine: true,
            text: "OK".into(),
        };
        let bot = Message {
            time: "09:42".into(),
            speaker: "dot".into(),
            mine: false,
            text: "OK".into(),
        };
        let before = vec![mine.clone(), bot.clone()];
        assert!(!has_echo(&before, &before, "OK"));
        assert!(!has_echo(&before, &[bot.clone(), bot.clone()], "OK"));
        assert!(has_echo(&before, &[bot, mine], "OK"));
    }
}
