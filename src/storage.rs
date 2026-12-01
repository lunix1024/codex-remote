use crate::error::{AppError, Result};
use serde_json::{json, Map, Value};
use sha2::{Digest, Sha256};
use std::{
    collections::HashMap,
    future::Future,
    path::{Path, PathBuf},
    sync::Arc,
    time::{SystemTime, UNIX_EPOCH},
};
use tokio::{
    fs,
    io::AsyncWriteExt,
    sync::{watch, Mutex},
};

/// 只写本项目元数据。临时文件和目标位于同一目录，完整写入后原子替换；
/// 每次使用唯一文件名，避免并发保存不同记录时互相覆盖尚未提交的临时内容。
pub async fn write_json(path: &Path, value: &Value) -> Result<()> {
    let parent = path
        .parent()
        .ok_or_else(|| AppError::internal("记录文件缺少父目录"))?;
    fs::create_dir_all(parent).await?;
    let temporary = parent.join(format!(".codex-remote-{}.tmp", uuid::Uuid::new_v4()));
    let result = async {
        let mut options = fs::OpenOptions::new();
        options.write(true).create_new(true);
        #[cfg(unix)]
        options.mode(0o600);
        let mut file = options.open(&temporary).await?;
        let mut contents = serde_json::to_vec_pretty(value)?;
        contents.push(b'\n');
        file.write_all(&contents).await?;
        file.sync_all().await?;
        drop(file);
        fs::rename(&temporary, path).await?;
        Ok(())
    }
    .await;
    if result.is_err() {
        let _ = fs::remove_file(&temporary).await;
    }
    result
}

pub fn now_ms() -> u64 {
    SystemTime::now()
        .duration_since(UNIX_EPOCH)
        .unwrap_or_default()
        .as_millis() as u64
}

/// 旧版 Node 使用 JSON.stringify(payload) 计算指纹。保持原字符串键顺序、
/// JavaScript 整数键排序和数字格式，迁移后才能识别旧操作，而不会把重试当作新内容。
/// HTTP 层仍必须按旧版的字段构造顺序建立 payload，不可用自动排序的 Map 替代。
pub fn payload_fingerprint(value: &Value) -> Result<String> {
    fn array_index(key: &str) -> Option<u32> {
        let value: u32 = key.parse().ok()?;
        (value != u32::MAX && value.to_string() == key).then_some(value)
    }
    fn stringify(value: &Value, output: &mut String) -> Result<()> {
        match value {
            Value::Object(fields) => {
                let mut indexed: Vec<_> = fields
                    .iter()
                    .filter_map(|(key, value)| array_index(key).map(|index| (index, key, value)))
                    .collect();
                indexed.sort_by_key(|(index, _, _)| *index);
                let fields = indexed
                    .into_iter()
                    .map(|(_, key, value)| (key, value))
                    .chain(fields.iter().filter(|(key, _)| array_index(key).is_none()));
                output.push('{');
                for (index, (key, value)) in fields.enumerate() {
                    if index != 0 {
                        output.push(',');
                    }
                    output.push_str(&serde_json::to_string(key)?);
                    output.push(':');
                    stringify(value, output)?;
                }
                output.push('}');
            }
            Value::Array(items) => {
                output.push('[');
                for (index, item) in items.iter().enumerate() {
                    if index != 0 {
                        output.push(',');
                    }
                    stringify(item, output)?;
                }
                output.push(']');
            }
            Value::Number(number) => {
                // JSON.parse 在 JavaScript 中把所有数值转换为 IEEE-754 double，
                // 包括超出安全整数范围的输入；这里按相同语义处理旧指纹。
                let number = number
                    .as_f64()
                    .ok_or_else(|| AppError::new(400, "操作负载包含无效数字"))?;
                let mut buffer = ryu_js::Buffer::new();
                output.push_str(buffer.format(number));
            }
            _ => output.push_str(&serde_json::to_string(value)?),
        }
        Ok(())
    }
    let mut serialized = String::new();
    stringify(value, &mut serialized)?;
    Ok(format!("{:x}", Sha256::digest(serialized.as_bytes())))
}

type Completion = watch::Receiver<Option<Result<Value>>>;
struct State {
    entries: Map<String, Value>,
    running: HashMap<String, Completion>,
}

/// 写操作先保存 pending 再发送。各操作可以并发执行，保存动作串行化；
/// 同一编号共享一个完成通知。HTTP 客户端断开不会取消已经受理的业务 Future。
pub struct OperationStore {
    path: PathBuf,
    state: Mutex<State>,
    save_gate: Mutex<()>,
}

impl OperationStore {
    pub async fn open(path: PathBuf) -> Result<Arc<Self>> {
        let value: Value = match fs::read(&path).await {
            Ok(bytes) => serde_json::from_slice(&bytes)
                .map_err(|_| AppError::internal("操作记录格式损坏，请检查本机运行目录"))?,
            Err(error) if error.kind() == std::io::ErrorKind::NotFound => json!({}),
            Err(_) => return Err(AppError::internal("无法读取操作记录，请检查本机运行目录")),
        };
        let mut entries = value
            .as_object()
            .cloned()
            .ok_or_else(|| AppError::internal("操作记录必须是 JSON 对象"))?;
        for entry in entries.values_mut() {
            if !entry.is_object() {
                return Err(AppError::internal("操作记录条目格式无效"));
            }
            if entry["status"] == "pending" {
                entry["status"] = json!("unknown");
            }
        }
        let store = Arc::new(Self {
            path,
            state: Mutex::new(State {
                entries,
                running: HashMap::new(),
            }),
            save_gate: Mutex::new(()),
        });
        store.save().await?;
        Ok(store)
    }

    async fn save(&self) -> Result<()> {
        // 在取得保存锁之后再生成快照，避免较晚完成的旧快照覆盖较新的成功结果。
        let _serial = self.save_gate.lock().await;
        let snapshot = Value::Object(self.state.lock().await.entries.clone());
        write_json(&self.path, &snapshot).await
    }

    pub async fn get(&self, id: &str) -> Option<Value> {
        self.state.lock().await.entries.get(id).cloned()
    }

    pub async fn execute<F>(self: &Arc<Self>, id: &str, payload: Value, action: F) -> Result<Value>
    where
        F: Future<Output = Result<Value>> + Send + 'static,
    {
        if !(16..=100).contains(&id.len())
            || !id
                .bytes()
                .all(|byte| byte.is_ascii_alphanumeric() || byte == b'_' || byte == b'-')
        {
            return Err(AppError::new(400, "缺少有效的操作编号"));
        }
        let fingerprint = payload_fingerprint(&payload)?;
        let mut state = self.state.lock().await;
        let mut receiver;
        if let Some(previous) = state.entries.get(id) {
            if previous["fingerprint"] != fingerprint {
                return Err(AppError::new(409, "同一个操作编号不能用于不同内容"));
            }
            if let Some(running) = state.running.get(id) {
                receiver = running.clone();
            } else if previous["status"] == "succeeded" {
                return Ok(previous["result"].clone());
            } else {
                let failed = previous["status"] == "failed";
                let message = if failed {
                    previous["error"].as_str().unwrap_or("上次操作已失败")
                } else {
                    "上次操作结果待确认，请核对会话后再决定"
                };
                let mut error = AppError::new(409, message);
                error.code = if failed {
                    "OPERATION_FAILED"
                } else {
                    "RESULT_UNKNOWN"
                }
                .into();
                return Err(error);
            }
        } else {
            let (sender, new_receiver) = watch::channel(None);
            receiver = new_receiver;
            state.entries.insert(
                id.into(),
                json!({ "fingerprint": fingerprint, "status": "pending", "createdAt": now_ms() }),
            );
            state.running.insert(id.into(), receiver.clone());
            let store = Arc::clone(self);
            let id = id.to_owned();
            // action 是惰性的 Future；只有首次受理路径才会 poll 它，重复请求直接丢弃自己的 Future。
            tokio::spawn(async move {
                let result = store.perform(&id, action).await;
                sender.send_replace(Some(result));
                store.state.lock().await.running.remove(&id);
            });
        }
        drop(state);
        loop {
            if let Some(result) = receiver.borrow().clone() {
                return result;
            }
            if receiver.changed().await.is_err() {
                return Err(AppError::unknown(503, "操作处理已中断，结果待确认"));
            }
        }
    }

    async fn perform<F>(&self, id: &str, action: F) -> Result<Value>
    where
        F: Future<Output = Result<Value>> + Send + 'static,
    {
        if self.save().await.is_err() {
            let message = "无法保存操作记录，请检查磁盘后再操作";
            let mut state = self.state.lock().await;
            let entry = state.entries.get_mut(id).expect("已登记的操作必须存在");
            entry["status"] = json!("failed");
            entry["error"] = json!(message);
            return Err(AppError::new(503, message));
        }
        // 单独等待业务任务的 JoinHandle，把意外 panic 也归入 unknown，保证不重放副作用。
        let result = tokio::spawn(action)
            .await
            .unwrap_or_else(|_| Err(AppError::unknown(500, "操作处理异常，结果待确认")));
        {
            let mut state = self.state.lock().await;
            let entry = state.entries.get_mut(id).expect("已登记的操作必须存在");
            match &result {
                Ok(value) => {
                    entry["status"] = json!("succeeded");
                    entry["result"] = value.clone();
                }
                Err(error) => {
                    entry["status"] = json!(if error.uncertain { "unknown" } else { "failed" });
                    entry["error"] = json!(error.message);
                }
            }
            entry["updatedAt"] = json!(now_ms());
        }
        if self.save().await.is_err() && result.is_ok() {
            // 上游已接受时，磁盘故障不能伪装为业务失败。内存保留真实结果；
            // 若立即重启，磁盘原有 pending 将变为 unknown，仍然不会再次发送。
            eprintln!("操作已成功，但结果记录未落盘；重启后需核对会话。");
        }
        result
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use std::sync::atomic::{AtomicUsize, Ordering};
    use tokio::sync::oneshot;

    async fn store() -> (tempfile::TempDir, Arc<OperationStore>) {
        let directory = tempfile::tempdir().unwrap();
        let store = OperationStore::open(directory.path().join("operations.json"))
            .await
            .unwrap();
        (directory, store)
    }

    #[test]
    fn javascript_fingerprint_keeps_legacy_key_and_number_rules() {
        let value: Value = serde_json::from_str(r#"{"action":"respond","id":"request","response":{"10":1.0,"2":-0.0,"x":1e20,"y":1e-7,"z":9007199254740993}}"#).unwrap();
        // 此字符串是同一负载经 Node JSON.stringify 的结果，覆盖整数键和数值表现差异。
        let legacy = r#"{"action":"respond","id":"request","response":{"2":0,"10":1,"x":100000000000000000000,"y":1e-7,"z":9007199254740992}}"#;
        assert_eq!(
            payload_fingerprint(&value).unwrap(),
            format!("{:x}", Sha256::digest(legacy.as_bytes()))
        );
    }

    #[tokio::test]
    async fn concurrent_retries_execute_once_and_reuse_persisted_result() {
        let (directory, store) = store().await;
        let count = Arc::new(AtomicUsize::new(0));
        let (entered, started) = oneshot::channel();
        let (release, wait) = oneshot::channel();
        let task_store = store.clone();
        let executions = count.clone();
        let first = tokio::spawn(async move {
            task_store
                .execute(
                    "operation-same-001",
                    json!({"text":"消息正文不写入台账"}),
                    async move {
                        executions.fetch_add(1, Ordering::SeqCst);
                        entered.send(()).unwrap();
                        wait.await.unwrap();
                        Ok(json!({"turnId":"one"}))
                    },
                )
                .await
        });
        started.await.unwrap();
        let mut retries = Vec::new();
        for _ in 0..8 {
            let store = store.clone();
            let count = count.clone();
            retries.push(tokio::spawn(async move {
                store
                    .execute(
                        "operation-same-001",
                        json!({"text":"消息正文不写入台账"}),
                        async move {
                            count.fetch_add(1, Ordering::SeqCst);
                            Ok(json!({"turnId":"duplicate"}))
                        },
                    )
                    .await
            }));
        }
        release.send(()).unwrap();
        assert_eq!(first.await.unwrap().unwrap(), json!({"turnId":"one"}));
        for retry in retries {
            assert_eq!(retry.await.unwrap().unwrap(), json!({"turnId":"one"}));
        }
        let path = directory.path().join("operations.json");
        let restarted = OperationStore::open(path.clone()).await.unwrap();
        assert_eq!(
            restarted
                .execute(
                    "operation-same-001",
                    json!({"text":"消息正文不写入台账"}),
                    async {
                        panic!("不得重放");
                    }
                )
                .await
                .unwrap(),
            json!({"turnId":"one"})
        );
        assert_eq!(count.load(Ordering::SeqCst), 1);
        assert!(!fs::read_to_string(path).await.unwrap().contains("消息正文"));
    }

    #[tokio::test]
    async fn changed_payload_is_rejected_while_original_runs() {
        let (_directory, store) = store().await;
        let (entered, started) = oneshot::channel();
        let (release, wait) = oneshot::channel();
        let original = store.clone();
        let first = tokio::spawn(async move {
            original
                .execute(
                    "operation-conflict-1",
                    json!({"text":"first"}),
                    async move {
                        entered.send(()).unwrap();
                        wait.await.unwrap();
                        Ok(json!(true))
                    },
                )
                .await
        });
        started.await.unwrap();
        assert_eq!(
            store
                .execute("operation-conflict-1", json!({"text":"second"}), async {
                    panic!("冲突动作不能执行");
                })
                .await
                .unwrap_err()
                .status,
            409
        );
        release.send(()).unwrap();
        first.await.unwrap().unwrap();
    }

    #[tokio::test]
    async fn cancelled_http_waiter_does_not_cancel_accepted_operation() {
        let (_directory, store) = store().await;
        let (entered, started) = oneshot::channel();
        let (release, wait) = oneshot::channel();
        let task_store = store.clone();
        let request = tokio::spawn(async move {
            task_store
                .execute("operation-cancel-001", json!({"text":"one"}), async move {
                    entered.send(()).unwrap();
                    wait.await.unwrap();
                    Ok(json!({"done":true}))
                })
                .await
        });
        started.await.unwrap();
        request.abort();
        release.send(()).unwrap();
        assert_eq!(
            store
                .execute("operation-cancel-001", json!({"text":"one"}), async {
                    panic!("不得重发");
                })
                .await
                .unwrap(),
            json!({"done":true})
        );
    }

    #[tokio::test]
    async fn unknown_and_failed_results_remain_non_replayable_after_restart() {
        let (directory, store) = store().await;
        assert!(
            store
                .execute("operation-unknown-1", json!({}), async {
                    Err(AppError::unknown(504, "超时"))
                })
                .await
                .unwrap_err()
                .uncertain
        );
        assert_eq!(
            store
                .execute("operation-failed-01", json!({}), async {
                    Err(AppError::new(409, "轮次过期"))
                })
                .await
                .unwrap_err()
                .status,
            409
        );
        let restarted = OperationStore::open(directory.path().join("operations.json"))
            .await
            .unwrap();
        for (id, code) in [
            ("operation-unknown-1", "RESULT_UNKNOWN"),
            ("operation-failed-01", "OPERATION_FAILED"),
        ] {
            assert_eq!(
                restarted
                    .execute(id, json!({}), async {
                        panic!("不得重发");
                    })
                    .await
                    .unwrap_err()
                    .code,
                code
            );
        }
    }

    #[tokio::test]
    async fn legacy_pending_record_is_saved_as_unknown_without_execution() {
        let directory = tempfile::tempdir().unwrap();
        let path = directory.path().join("operations.json");
        let payload = json!({"action":"send","id":"thread","text":"one","expectedTurnId":null,"expectedControlTarget":"shared"});
        let legacy = json!({"operation-legacy-01":{"fingerprint":payload_fingerprint(&payload).unwrap(),"status":"pending","createdAt":1}});
        write_json(&path, &legacy).await.unwrap();
        let store = OperationStore::open(path.clone()).await.unwrap();
        assert_eq!(
            store.get("operation-legacy-01").await.unwrap()["status"],
            "unknown"
        );
        assert_eq!(
            store
                .execute("operation-legacy-01", payload, async {
                    panic!("不得重放旧操作");
                })
                .await
                .unwrap_err()
                .code,
            "RESULT_UNKNOWN"
        );
        let persisted: Value = serde_json::from_slice(&fs::read(path).await.unwrap()).unwrap();
        assert_eq!(persisted["operation-legacy-01"]["status"], "unknown");
    }

    #[tokio::test]
    async fn disk_error_before_dispatch_prevents_action_and_after_success_preserves_success() {
        let (directory, store) = store().await;
        // 用目录占住目标文件，模拟不能提交 pending；仅影响测试独有的临时目录。
        fs::remove_file(&store.path).await.unwrap();
        fs::create_dir(&store.path).await.unwrap();
        let error = store
            .execute("operation-no-disk-1", json!({}), async {
                panic!("pending未落盘不能发出动作");
            })
            .await
            .unwrap_err();
        assert_eq!(error.status, 503);
        fs::remove_dir(&store.path).await.unwrap();
        let path = store.path.clone();
        let result = store
            .execute("operation-post-disk", json!({}), async move {
                fs::remove_file(&path).await.unwrap();
                fs::create_dir(&path).await.unwrap();
                Ok(json!({"accepted":true}))
            })
            .await
            .unwrap();
        assert_eq!(result, json!({"accepted":true}));
        assert_eq!(
            store.get("operation-post-disk").await.unwrap()["status"],
            "succeeded"
        );
        assert_eq!(
            store
                .execute("operation-post-disk", json!({}), async {
                    panic!("已成功不得重发");
                })
                .await
                .unwrap(),
            result
        );
        drop(directory);
    }
}
