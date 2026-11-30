//! 将项目 ID 与全部根目录的有序会话流合并，兼容历史会话缺失 projectId 的情况。
//! 游标只在当前 RPC 实例内有效；浏览器拿到随机引用，无法注入上游分页参数。
use crate::{
    error::{AppError, Result},
    rpc::Rpc,
};
use base64::{engine::general_purpose::URL_SAFE_NO_PAD, Engine};
use serde_json::{json, Value};
use std::{
    collections::{HashMap, HashSet, VecDeque},
    sync::Arc,
    time::{Duration, Instant},
};
use tokio::sync::Mutex;

const PAGE_SIZE: usize = 40;
const CACHE_LIMIT: usize = 96;
#[derive(Clone)]
struct Stream {
    params: Value,
    cursor: Option<String>,
    buffer: VecDeque<Value>,
    done: bool,
    visited: HashSet<String>,
}
#[derive(Clone)]
struct PageState {
    streams: Vec<Stream>,
    seen: HashSet<String>,
    carry: Option<Value>,
}
struct Entry {
    state: PageState,
    signature: String,
    result: Option<Value>,
}
struct Cached {
    expires: Instant,
    entry: Arc<Mutex<Entry>>,
}
pub struct Catalog {
    rpc: Arc<Rpc>,
    cache: Mutex<HashMap<String, Cached>>,
}

impl Catalog {
    pub fn new(rpc: Arc<Rpc>) -> Self {
        Self {
            rpc,
            cache: Mutex::new(HashMap::new()),
        }
    }
    async fn save(&self, state: PageState, signature: String) -> String {
        let mut cache = self.cache.lock().await;
        let now = Instant::now();
        cache.retain(|_, entry| entry.expires > now);
        while cache.len() >= CACHE_LIMIT {
            if let Some(oldest) = cache
                .iter()
                .min_by_key(|(_, entry)| entry.expires)
                .map(|(id, _)| id.clone())
            {
                cache.remove(&oldest);
            } else {
                break;
            }
        }
        let id = format!(
            "catalog-v1_{}",
            URL_SAFE_NO_PAD.encode(rand::random::<[u8; 24]>())
        );
        cache.insert(
            id.clone(),
            Cached {
                expires: now + Duration::from_secs(300),
                entry: Arc::new(Mutex::new(Entry {
                    state,
                    signature,
                    result: None,
                })),
            },
        );
        id
    }
    async fn ensure_head(&self, stream: &mut Stream, epoch: u64) -> Result<()> {
        while stream.buffer.is_empty() && !stream.done {
            let mut params = stream.params.clone();
            if let Some(cursor) = &stream.cursor {
                params["cursor"] = json!(cursor);
            }
            let page = self.rpc.call("thread/list", params).await?;
            if !self.rpc.connected() || self.rpc.epoch() != epoch {
                return Err(AppError::new(409, "连接已变化，请重新加载列表"));
            }
            let rows = page["data"]
                .as_array()
                .filter(|rows| rows.iter().all(|row| row["id"].is_string()))
                .ok_or_else(|| AppError::new(502, "Codex 返回的会话列表格式不正确"))?;
            let next = match page.get("nextCursor") {
                None | Some(Value::Null) => None,
                Some(Value::String(value)) if value.is_empty() => None,
                Some(Value::String(value)) => Some(value.clone()),
                _ => return Err(AppError::new(502, "Codex 返回了无效的分页游标")),
            };
            if let Some(next) = &next {
                if !stream.visited.insert(next.clone()) {
                    return Err(AppError::new(502, "Codex 返回了重复的分页游标"));
                }
            }
            stream.buffer.extend(rows.iter().cloned());
            stream.done = next.is_none();
            stream.cursor = next;
        }
        Ok(())
    }
    async fn take_next(&self, state: &mut PageState, epoch: u64) -> Result<Option<Value>> {
        loop {
            // 各流独立取头；只有当前缓冲消费完才翻页，不会提前推进而漏掉另一流的数据。
            for stream in &mut state.streams {
                self.ensure_head(stream, epoch).await?;
            }
            let mut selected: Option<usize> = None;
            for (index, stream) in state.streams.iter().enumerate() {
                if let Some(row) = stream.buffer.front() {
                    if selected.is_none()
                        || recency(row)
                            > recency(state.streams[selected.unwrap()].buffer.front().unwrap())
                    {
                        selected = Some(index);
                    }
                }
            }
            let Some(index) = selected else {
                return Ok(None);
            };
            let row = state.streams[index].buffer.pop_front().unwrap();
            if state.seen.insert(row["id"].as_str().unwrap().to_owned()) {
                return Ok(Some(row));
            }
        }
    }
    async fn build_page(
        &self,
        mut state: PageState,
        signature: String,
        epoch: u64,
    ) -> Result<Value> {
        let mut data = Vec::new();
        if let Some(carry) = state.carry.take() {
            data.push(carry);
        }
        while data.len() < PAGE_SIZE {
            match self.take_next(&mut state, epoch).await? {
                Some(row) => data.push(row),
                None => break,
            }
        }
        // 预读一个唯一条目，保证 nextCursor 表示真实还有数据，同时把该条目留给下一页。
        state.carry = self.take_next(&mut state, epoch).await?;
        let next = if state.carry.is_some() {
            Some(self.save(state, signature).await)
        } else {
            None
        };
        Ok(json!({"data":data,"nextCursor":next}))
    }
    pub async fn list(&self, options: Value, project: Option<&Value>) -> Result<Value> {
        let project_id = options["projectId"].as_str().filter(|id| !id.is_empty());
        if let Some(id) = project_id {
            if project.and_then(|p| p["id"].as_str()) != Some(id) {
                return Err(AppError::new(400, "所选项目不存在，请刷新项目列表"));
            }
        }
        let mut roots = Vec::new();
        if project_id.is_some() {
            if let Some(project) = project {
                for path in project["roots"]
                    .as_array()
                    .into_iter()
                    .flatten()
                    .filter_map(|root| root["path"].as_str())
                    .chain(project["path"].as_str())
                {
                    if !path.is_empty() && !roots.iter().any(|existing| existing == path) {
                        roots.push(path.to_owned());
                    }
                }
            }
        }
        let search = options["search"]
            .as_str()
            .filter(|s| !s.is_empty())
            .map(|s| s.chars().take(200).collect::<String>());
        let archived = options["archived"] == json!(true) || options["archived"] == json!("true");
        let epoch = self.rpc.epoch();
        let signature=json!({"projectId":project_id,"roots":roots,"search":search,"archived":archived,"epoch":epoch}).to_string();
        if let Some(cursor) = options
            .get("cursor")
            .filter(|value| !value.is_null() && **value != json!(""))
        {
            let id = cursor
                .as_str()
                .filter(|id| valid_cursor(id))
                .ok_or_else(|| AppError::new(400, "会话分页游标格式不正确，请重新加载"))?;
            let entry = {
                let mut cache = self.cache.lock().await;
                cache.retain(|_, entry| entry.expires > Instant::now());
                cache
                    .get(id)
                    .map(|entry| entry.entry.clone())
                    .ok_or_else(|| with_code(409, "会话分页已过期，请刷新列表", "CURSOR_EXPIRED"))?
            };
            // 同一游标的并发/重复访问串行读取同一缓存结果；失败时保持原状态，允许重试读取。
            let mut entry = entry.lock().await;
            if entry.signature != signature {
                return Err(with_code(
                    409,
                    "查询条件或连接已变化，请重新加载列表",
                    "CURSOR_MISMATCH",
                ));
            }
            if let Some(result) = &entry.result {
                return Ok(result.clone());
            }
            let result = self
                .build_page(entry.state.clone(), signature, epoch)
                .await?;
            entry.result = Some(result.clone());
            return Ok(result);
        }
        let mut common = json!({"limit":PAGE_SIZE,"sortKey":"updated_at","sortDirection":"desc","archived":archived,
            "useStateDbOnly":true,"modelProviders":[],"sourceKinds":["cli","vscode","appServer","exec","unknown"]});
        if let Some(search) = search {
            common["searchTerm"] = json!(search);
        }
        let mut sources = Vec::new();
        if let Some(id) = project_id {
            let mut canonical = common.clone();
            canonical["projectId"] = json!(id);
            sources.push(canonical);
            if !roots.is_empty() {
                common["cwd"] = json!(roots);
                sources.push(common);
            }
        } else {
            sources.push(common);
        }
        let state = PageState {
            streams: sources
                .into_iter()
                .map(|params| Stream {
                    params,
                    cursor: None,
                    buffer: VecDeque::new(),
                    done: false,
                    visited: HashSet::new(),
                })
                .collect(),
            seen: HashSet::new(),
            carry: None,
        };
        self.build_page(state, signature, epoch).await
    }
}
fn recency(row: &Value) -> f64 {
    row.get("updatedAt")
        .or_else(|| row.get("createdAt"))
        .and_then(|v| {
            v.as_f64()
                .or_else(|| v.as_str().and_then(|s| s.parse().ok()))
        })
        .filter(|n| n.is_finite())
        .unwrap_or(0.0)
}
fn valid_cursor(cursor: &str) -> bool {
    cursor.strip_prefix("catalog-v1_").is_some_and(|s| {
        s.len() == 32
            && s.bytes()
                .all(|b| b.is_ascii_alphanumeric() || b == b'-' || b == b'_')
    })
}
fn with_code(status: u16, message: &str, code: &str) -> AppError {
    let mut error = AppError::new(status, message);
    error.code = code.into();
    error
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::rpc::test_support;
    fn dataset() -> Vec<Value> {
        (0..120).map(|i|json!({"id":format!("thread-{i}"),"name":if i%7==0{"needle"}else{"普通会话"},
        "updatedAt":10000-i,"projectId":if i%5<2{Some("selected")}else{None},"cwd":match i%5{1|3=>"D:/root-one",2=>"D:/root-two",_=>"D:/outside"},"archived":false,"source":"exec"})).collect()
    }
    async fn setup() -> (
        Arc<Rpc>,
        Catalog,
        Value,
        test_support::Calls,
        tokio::task::JoinHandle<()>,
    ) {
        let rows = dataset();
        let (rpc,_,calls,task)=test_support::mock(move|method,p|{
            assert_eq!(method,"thread/list");assert_eq!(p["useStateDbOnly"],true);assert_eq!(p["modelProviders"],json!([]));
            assert_eq!(p["sourceKinds"],json!(["cli","vscode","appServer","exec","unknown"]));
            let filtered:Vec<_>=rows.iter().filter(|r|r["archived"]==p["archived"]
                &&(p.get("projectId").is_none()||r["projectId"]==p["projectId"])
                &&(p.get("cwd").is_none()||p["cwd"].as_array().unwrap().contains(&r["cwd"]))
                &&(p.get("searchTerm").is_none()||r["name"].as_str().unwrap().contains(p["searchTerm"].as_str().unwrap()))).cloned().collect();
            let offset=p["cursor"].as_str().map(|s|s.parse::<usize>().unwrap()).unwrap_or(0);let end=(offset+40).min(filtered.len());
            json!({"result":{"data":filtered[offset..end],"nextCursor":if end<filtered.len(){Some(end.to_string())}else{None}}})
        }).await;
        let catalog = Catalog::new(rpc.clone());
        let project = json!({"id":"selected","path":"D:/root-one","roots":[{"path":"D:/root-one"},{"path":"D:/root-two"}]});
        (rpc, catalog, project, calls, task)
    }
    #[tokio::test]
    async fn merges_project_and_all_roots_with_cross_page_deduplication() {
        let (rpc, catalog, project, calls, task) = setup().await;
        let mut rows = Vec::new();
        let mut options = json!({"projectId":"selected"});
        loop {
            let page = catalog.list(options.clone(), Some(&project)).await.unwrap();
            rows.extend(page["data"].as_array().unwrap().iter().cloned());
            if page["nextCursor"].is_null() {
                break;
            }
            options["cursor"] = page["nextCursor"].clone();
        }
        let expected: Vec<_> = dataset()
            .into_iter()
            .filter(|r| {
                r["projectId"] == "selected"
                    || r["cwd"] == "D:/root-one"
                    || r["cwd"] == "D:/root-two"
            })
            .collect();
        assert_eq!(rows, expected);
        assert!(calls
            .lock()
            .unwrap()
            .iter()
            .any(|c| c["params"]["cwd"] == json!(["D:/root-one", "D:/root-two"])));
        rpc.close();
        task.abort();
    }
    #[tokio::test]
    async fn concurrent_cursor_reads_reuse_page_and_reject_changed_query() {
        let (rpc, catalog, project, calls, task) = setup().await;
        let first = catalog
            .list(json!({"projectId":"selected"}), Some(&project))
            .await
            .unwrap();
        let options = json!({"projectId":"selected","cursor":first["nextCursor"]});
        let (a, b) = tokio::join!(
            catalog.list(options.clone(), Some(&project)),
            catalog.list(options.clone(), Some(&project))
        );
        assert_eq!(a.unwrap(), b.unwrap());
        let count = calls.lock().unwrap().len();
        catalog.list(options.clone(), Some(&project)).await.unwrap();
        assert_eq!(calls.lock().unwrap().len(), count);
        let mut wrong = options.clone();
        wrong["search"] = json!("changed");
        assert_eq!(
            catalog.list(wrong, Some(&project)).await.unwrap_err().code,
            "CURSOR_MISMATCH"
        );
        let other = Catalog::new(rpc.clone());
        assert_eq!(
            other.list(options, Some(&project)).await.unwrap_err().code,
            "CURSOR_EXPIRED"
        );
        assert_eq!(
            catalog
                .list(json!({"cursor":"{bad}"}), None)
                .await
                .unwrap_err()
                .status,
            400
        );
        rpc.close();
        task.abort();
    }
    #[tokio::test]
    async fn search_archive_and_unknown_project_do_not_expand_scope() {
        let (rpc, catalog, project, _, task) = setup().await;
        let page = catalog
            .list(
                json!({"projectId":"selected","search":"needle"}),
                Some(&project),
            )
            .await
            .unwrap();
        assert!(page["data"]
            .as_array()
            .unwrap()
            .iter()
            .all(|r| r["name"] == "needle"));
        assert!(catalog
            .list(
                json!({"projectId":"selected","archived":"true"}),
                Some(&project)
            )
            .await
            .unwrap()["data"]
            .as_array()
            .unwrap()
            .is_empty());
        assert_eq!(
            catalog
                .list(json!({"projectId":"missing"}), None)
                .await
                .unwrap_err()
                .status,
            400
        );
        rpc.close();
        task.abort();
    }
}
