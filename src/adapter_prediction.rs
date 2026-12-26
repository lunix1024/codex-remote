//! 仅从桌面自己发起的下一句预测中提取建议。这里不请求模型、不读取会话历史，
//! 也不保存原始提示或完整回包。所有异常都只丢弃建议，绝不影响桌面协议转发。

use crate::prediction::Prediction;
use serde::Deserialize;
use serde_json::Value;
use std::collections::VecDeque;
use std::sync::Mutex;
use std::time::{Duration, Instant};

// 桌面采样通常数秒内完成。限制在途记录数和保留时间，避免取消丢失或服务端
// 未答复导致长期积累。嵌套 JSON 的限制为转义字符、置信度等额外字段留出空间。
const MAX_PENDING: usize = 64;
const PENDING_TTL: Duration = Duration::from_secs(60);
const MAX_RESULT_BYTES: usize = 64 * 1024;

struct Pending {
    // JSON-RPC 字符串 "1" 和整数 1 是不同编号，不能统一转成字符串再关联。
    id: Value,
    thread_id: String,
    turn_id: String,
    created: Instant,
}

#[derive(Deserialize)]
struct Suggestion {
    // 桌面允许返回 null 表示本轮无建议。这里仅接受字符串，其他情况直接跳过。
    suggestion: String,
}

/// 同一条桌面连接的两个转发方向共享一个短队列。二者在同一个 select! 内轮询，
/// 锁只保护同步查找和替换，绝不跨越 I/O 或等待主机消费。
#[derive(Default)]
pub(crate) struct PredictionTracker {
    pending: Mutex<VecDeque<Pending>>,
}

fn identifier(value: &Value) -> Option<&str> {
    value.as_str().filter(|id| {
        !id.is_empty()
            && id.len() <= 256
            && !id.chars().any(|c| c.is_whitespace() || c.is_control())
    })
}

impl PredictionTracker {
    /// 必须先登记、再把原请求发送给后端，否则快速响应可能在登记前返回。
    pub(crate) fn outgoing(&self, message: &Value) {
        let Some(method) = message["method"].as_str() else {
            // 桌面对服务端请求的回答可与桌面自己发出的请求同号，不能互相覆盖。
            return;
        };
        let Ok(mut pending) = self.pending.lock() else {
            return;
        };
        let params = &message["params"];
        let id = &message["id"];
        pending.retain(|item| item.created.elapsed() < PENDING_TTL);
        if method == "thread/sample/cancel" {
            pending.retain(|item| item.id != params["requestId"]);
        }
        // 若同一方向复用尚未完成的请求号，后续回包归属不再可靠，两者都跳过。
        if let Some(index) = pending.iter().position(|item| item.id == *id) {
            pending.remove(index);
            return;
        }
        if method != "thread/sample"
            || (params["threadSource"] != "composer_predictions"
                && params["turnTrigger"] != "composer_predictions")
            || !(id.is_i64() || id.is_u64() || identifier(id).is_some())
        {
            return;
        }
        let (Some(thread), Some(turn)) = (
            identifier(&params["threadId"]),
            identifier(&params["expectedTurnId"]),
        ) else {
            return;
        };
        // 同一会话只保留最新一次预测，慢到的上次采样不能覆盖新建议。
        pending.retain(|item| item.thread_id != thread);
        if pending.len() >= MAX_PENDING {
            pending.pop_front();
        }
        pending.push_back(Pending {
            id: id.clone(),
            thread_id: thread.to_owned(),
            turn_id: turn.to_owned(),
            created: Instant::now(),
        });
    }

    pub(crate) fn incoming(&self, message: &Value) -> Option<Prediction> {
        let mut pending = self.pending.lock().ok()?;
        if pending.is_empty() {
            return None;
        }
        // 通知和服务端主动请求都不是采样结果。即使携带相同 id 也不能消费在途项。
        if let Some(method) = message.get("method") {
            match method.as_str() {
                Some("account/updated") => pending.clear(),
                Some("turn/started" | "thread/archived" | "thread/closed") => {
                    let thread = &message["params"]["threadId"];
                    pending.retain(|item| item.thread_id != *thread);
                }
                _ => {}
            }
            return None;
        }
        let id = message.get("id")?;
        let index = pending.iter().position(|item| item.id == *id)?;
        // 包括错误、超时和无建议在内，每项请求只能被消费一次。
        let item = pending.remove(index)?;
        drop(pending);
        let result = &message["result"];
        if item.created.elapsed() >= PENDING_TTL
            || message.get("error").is_some()
            || result["sourceTurnId"] != item.turn_id
        {
            return None;
        }
        let text = result["text"].as_str()?;
        if text.len() > MAX_RESULT_BYTES {
            return None;
        }
        // 与桌面一样解析 result.text 内层 JSON，只取去掉首尾空白的 suggestion。
        // 不能回退到整个 text，它可能含有非展示字段、调试信息或其他任务的输出。
        let parsed: Suggestion = serde_json::from_str(text).ok()?;
        let prediction = Prediction {
            thread_id: item.thread_id,
            source_turn_id: item.turn_id,
            text: parsed.suggestion.trim().to_owned(),
        };
        prediction.valid().then_some(prediction)
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use serde_json::json;

    fn sample(id: Value, thread: &str) -> Value {
        json!({
            "method":"thread/sample","id":id,
            "params":{
                "threadId":thread,"expectedTurnId":"turn",
                "threadSource":"composer_predictions","prompt":"绝不转发的内部提示"
            }
        })
    }

    fn reply(id: Value) -> Value {
        json!({
            "id":id,
            "result":{
                "sourceTurnId":"turn","responseId":"内部编号",
                "text":r#"{"suggestion":"  继续处理。  ","confidence_score":0.8,"internal":"非展示字段"}"#
            }
        })
    }

    #[test]
    fn only_desktop_composer_samples_are_matched_by_typed_id() {
        let tracker = PredictionTracker::default();
        tracker.outgoing(&sample(json!("1"), "a"));
        let mut other = sample(json!(1), "b");
        other["params"]
            .as_object_mut()
            .unwrap()
            .remove("threadSource");
        other["params"]["turnTrigger"] = json!("composer_predictions");
        tracker.outgoing(&other);
        // 同一编号的审批请求与回答都不该影响桌面采样，回包顺序也不应影响归属。
        assert!(tracker
            .incoming(&json!({"method":"approve","id":1}))
            .is_none());
        tracker.outgoing(&json!({"id":1,"result":{}}));
        let result = tracker.incoming(&reply(json!(1))).unwrap();
        assert_eq!(result.thread_id, "b");
        assert_eq!(result.source_turn_id, "turn");
        assert_eq!(result.text, "继续处理。");
        assert!(tracker.incoming(&reply(json!(1))).is_none());
        assert_eq!(tracker.incoming(&reply(json!("1"))).unwrap().thread_id, "a");
        for (field, value) in [
            ("threadSource", json!("composer_predictions_extra")),
            ("threadSource", Value::Null),
            ("threadId", json!("")),
            ("expectedTurnId", json!("x".repeat(257))),
        ] {
            let mut invalid = sample(json!(2), "a");
            invalid["params"][field] = value;
            tracker.outgoing(&invalid);
            assert!(tracker.incoming(&reply(json!(2))).is_none());
        }
        let mut invalid = sample(json!(3), "a");
        invalid["method"] = json!("thread/fork");
        tracker.outgoing(&invalid);
        assert!(tracker.incoming(&reply(json!(3))).is_none());
    }

    #[test]
    fn errors_empty_suggestions_and_wrong_turn_are_consumed_without_publication() {
        let tracker = PredictionTracker::default();
        let mut wrong_turn = reply(json!(1));
        wrong_turn["result"]["sourceTurnId"] = json!("wrong");
        let mut error = reply(json!(1));
        error["error"] = json!({"message":"失败"});
        for response in [wrong_turn, error] {
            tracker.outgoing(&sample(json!(1), "a"));
            assert!(tracker.incoming(&response).is_none());
            assert!(tracker.incoming(&reply(json!(1))).is_none());
        }
        for text in [
            Value::Null,
            json!("未结构化文本"),
            json!(r#"{"suggestion":null}"#),
            json!(r#"{"suggestion":"  "}"#),
            json!(r#"{"suggestion":42}"#),
            json!(r#"{"suggestion":"a\u0000b"}"#),
            json!(json!({"suggestion":"x".repeat(8193)}).to_string()),
            json!(json!({"suggestion":"a","extra":"x".repeat(MAX_RESULT_BYTES)}).to_string()),
        ] {
            tracker.outgoing(&sample(json!(1), "a"));
            let mut response = reply(json!(1));
            response["result"]["text"] = text;
            assert!(tracker.incoming(&response).is_none());
        }
    }

    #[test]
    fn cancellation_new_turn_or_login_change_prevents_late_publication() {
        let tracker = PredictionTracker::default();
        tracker.outgoing(&sample(json!(1), "a"));
        tracker.outgoing(&sample(json!(2), "a"));
        assert!(tracker.incoming(&reply(json!(1))).is_none());
        tracker.outgoing(&json!({"method":"thread/sample/cancel","id":3,"params":{"requestId":2}}));
        assert!(tracker.incoming(&reply(json!(2))).is_none());
        tracker.outgoing(&sample(json!(4), "a"));
        tracker.outgoing(&sample(json!(5), "b"));
        tracker.incoming(&json!({"method":"turn/started","params":{"threadId":"a"}}));
        assert!(tracker.incoming(&reply(json!(4))).is_none());
        assert!(tracker.incoming(&reply(json!(5))).is_some());
        tracker.outgoing(&sample(json!(6), "b"));
        tracker.incoming(&json!({"method":"account/updated"}));
        assert!(tracker.incoming(&reply(json!(6))).is_none());
        tracker.outgoing(&sample(json!(7), "a"));
        tracker.outgoing(&json!({"method":"thread/read","id":7}));
        assert!(tracker.incoming(&reply(json!(7))).is_none());
    }

    #[test]
    fn matching_state_has_a_capacity_and_expiry() {
        let mut tracker = PredictionTracker::default();
        for id in 0..=MAX_PENDING {
            tracker.outgoing(&sample(json!(id), &format!("thread-{id}")));
        }
        assert_eq!(tracker.pending.get_mut().unwrap().len(), MAX_PENDING);
        assert!(tracker.incoming(&reply(json!(0))).is_none());
        // 模拟一个迟到的回包，不能为了触发清理而依赖下一次桌面发起请求。
        tracker.pending.get_mut().unwrap()[0].created -= PENDING_TTL;
        assert!(tracker.incoming(&reply(json!(1))).is_none());
        assert!(tracker.incoming(&reply(json!(MAX_PENDING))).is_some());
    }
}
