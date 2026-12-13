use crate::{
    auth::Auth,
    bridge::Bridge,
    desktop::AttachedConnection,
    error::{AppError, Result},
    rpc::Rpc,
    storage::OperationStore,
};
use axum::{
    body::{to_bytes, Body},
    extract::{ConnectInfo, Request, State},
    http::{HeaderMap, HeaderValue, StatusCode},
    response::{
        sse::{Event, KeepAlive},
        IntoResponse, Response, Sse,
    },
    routing::any,
    Json, Router,
};
use serde_json::{json, Value};
use std::{
    convert::Infallible,
    future::Future,
    net::{IpAddr, Ipv4Addr, Ipv6Addr, SocketAddr, TcpListener},
    path::PathBuf,
    sync::Arc,
    time::Duration,
};
use tokio::sync::{broadcast, mpsc, watch, Notify};
use tokio_stream::wrappers::ReceiverStream;

/// 网关只持有一条到桌面后端的连接，没有创建/结束 app-server 的权限。
/// 监听器由启动入口提前绑定，确保端口冲突在打开桌面前被发现。
pub struct Config {
    pub runtime: PathBuf,
    pub host: String,
    pub port: u16,
    pub tls: Option<(PathBuf, PathBuf)>,
    /// 默认主机只向 APP 提供 API；显式启用后才向浏览器提供内嵌网页及静态资源。
    pub web_enabled: bool,
    pub open_browser: bool,
    /// None 表示本次启动生成随机口令；固定值由入口解析，网关不再隐式读取环境。
    pub password: Option<String>,
}

#[derive(Clone)]
struct WebState {
    auth: Arc<Auth>,
    bridge: Arc<Bridge>,
    operations: Arc<OperationStore>,
    uploads: Arc<crate::uploads::UploadStore>,
    download_streams: Arc<tokio::sync::Semaphore>,
    secure: bool,
    web_enabled: bool,
    host_name: String,
    session_changed: Arc<Notify>,
    stopping: watch::Receiver<bool>,
}

impl WebState {
    async fn status(&self) -> Value {
        let mut status = self.bridge.status().await;
        status["hostName"] = Value::String(self.host_name.clone());
        status["executionMode"] = Value::String("desktop-shared".into());
        status
    }
}

impl IntoResponse for AppError {
    fn into_response(self) -> Response {
        (
            StatusCode::from_u16(self.status).unwrap_or(StatusCode::INTERNAL_SERVER_ERROR),
            Json(self.json()),
        )
            .into_response()
    }
}

fn cookie(headers: &HeaderMap) -> String {
    headers
        .get("cookie")
        .and_then(|value| value.to_str().ok())
        .unwrap_or("")
        .to_string()
}

/// Cookie 鉴权的所有接口都校验浏览器来源；普通脚本仍须拥有有效登录态。
fn verify_origin(headers: &HeaderMap, secure: bool) -> Result<()> {
    if headers
        .get("sec-fetch-site")
        .is_some_and(|value| value == "cross-site")
    {
        return Err(AppError::new(403, "不接受跨站请求"));
    }
    if let Some(origin) = headers.get("origin") {
        let host = headers
            .get("host")
            .and_then(|value| value.to_str().ok())
            .ok_or_else(|| AppError::new(403, "请求来源不匹配"))?;
        let expected = format!("{}://{}", if secure { "https" } else { "http" }, host);
        if origin != expected.as_str() {
            return Err(AppError::new(403, "请求来源不匹配"));
        }
    }
    Ok(())
}

async fn body(request: Request) -> Result<Value> {
    if !request
        .headers()
        .get("content-type")
        .and_then(|value| value.to_str().ok())
        .is_some_and(|value| value.starts_with("application/json"))
    {
        return Err(AppError::new(415, "请求必须使用 JSON"));
    }
    let bytes = to_bytes(request.into_body(), 512 * 1024)
        .await
        .map_err(|_| AppError::new(413, "请求内容过大"))?;
    let value: Value =
        serde_json::from_slice(&bytes).map_err(|_| AppError::new(400, "JSON 格式不正确"))?;
    if !value.is_object() {
        return Err(AppError::new(400, "JSON 格式不正确"));
    }
    Ok(value)
}

fn field(value: &Value, key: &str) -> Result<String> {
    value
        .get(key)
        .and_then(Value::as_str)
        .map(str::to_owned)
        .ok_or_else(|| AppError::new(400, format!("缺少有效字段：{key}")))
}

fn json_response(value: Value) -> Response {
    Json(value).into_response()
}

/// 原件下载统一编码文件名，防止路径和引号注入 HTTP 响应头。
fn download_response(body: Body, size: u64, path: &str) -> Result<Response> {
    let mut response = Response::new(body);
    let name = path.rsplit(['/', '\\']).next().unwrap_or("attachment");
    let encoded = url::form_urlencoded::byte_serialize(name.as_bytes())
        .collect::<String>()
        .replace('+', "%20");
    response.headers_mut().insert(
        "content-type",
        HeaderValue::from_static("application/octet-stream"),
    );
    response.headers_mut().insert(
        "content-length",
        HeaderValue::from_str(&size.to_string()).unwrap(),
    );
    response.headers_mut().insert(
        "content-disposition",
        HeaderValue::from_str(&format!(
            "attachment; filename=\"attachment\"; filename*=UTF-8''{encoded}"
        ))
        .map_err(|_| AppError::new(400, "附件文件名无效。"))?,
    );
    Ok(response)
}

/// SSE 每个连接使用独立有界队列；失去事件时要求重新读取快照，不补发写操作。
async fn events(state: WebState, session_cookie: String, timeline: bool) -> Response {
    let mut incoming = state.bridge.subscribe();
    let (sender, receiver) = mpsc::channel::<std::result::Result<Event, Infallible>>(64);
    tokio::spawn(async move {
        let mut stopping = state.stopping.clone();
        let mut heartbeat = tokio::time::interval(Duration::from_secs(15));
        for value in [
            json!({"kind":"status","data":state.status().await}),
            json!({"kind":"resync"}),
        ] {
            if *stopping.borrow() || !state.auth.authenticated(&session_cookie).await {
                return;
            }
            if sender
                .send(Ok(Event::default().data(value.to_string())))
                .await
                .is_err()
            {
                return;
            }
        }
        loop {
            // 先登记登出通知再检查 Cookie，避免鉴权结束与开始等待之间的丢唤醒窗口。
            let session_changed = state.session_changed.notified();
            tokio::pin!(session_changed);
            session_changed.as_mut().enable();
            if *stopping.borrow() || !state.auth.authenticated(&session_cookie).await {
                break;
            }
            let value = tokio::select! {
                _ = sender.closed() => break,
                _ = stopping.changed() => break,
                _ = &mut session_changed => continue,
                _ = heartbeat.tick() => continue,
                message = incoming.recv() => match message {
                    Ok(mut event) => {
                        if event["kind"] == "status" { event["data"] = state.status().await; }
                        event
                    },
                    Err(broadcast::error::RecvError::Lagged(_)) => json!({"kind":"resync"}),
                    Err(broadcast::error::RecvError::Closed) => break,
                }
            };
            let value = if timeline {
                let Some(value) = crate::timeline::event(value) else {
                    continue;
                };
                value
            } else {
                value
            };
            // 等待协议事件期间也可能发生登出；进入发送队列前再核对授权。
            if *stopping.borrow() || !state.auth.authenticated(&session_cookie).await {
                break;
            }
            // 慢客户端不能无限占用内存；关闭流后浏览器会重新建立连接并校准历史。
            if sender
                .try_send(Ok(Event::default().data(value.to_string())))
                .is_err()
            {
                break;
            }
        }
    });
    Sse::new(ReceiverStream::new(receiver))
        .keep_alive(KeepAlive::new().interval(Duration::from_secs(15)))
        .into_response()
}

async fn dispatch(state: WebState, peer: SocketAddr, request: Request) -> Result<Response> {
    let path = request.uri().path().to_string();
    let query: Value = Value::Object(
        url::form_urlencoded::parse(request.uri().query().unwrap_or("").as_bytes())
            .map(|(key, value)| (key.into_owned(), Value::String(value.into_owned())))
            .collect(),
    );
    let method = request.method().as_str().to_string();
    if !path.starts_with("/api/") {
        // APP 直接调用 /api/，不需要下载网页。默认在静态资源匹配前拒绝整个网页入口，
        // 同时关闭首页、脚本和样式，避免只是不打开浏览器但仍然对外提供完整网页。
        if !state.web_enabled {
            return Err(AppError::new(404, "当前仅提供 APP 连接，网页入口未开启。"));
        }
        if method != "GET" && method != "HEAD" {
            return Err(AppError::new(405, "不支持此请求方法"));
        }
        // 编译时嵌入固定三份静态资源，任何 URL 都无法读取运行记录、源码或主机文件。
        let (bytes, content_type): (&'static [u8], &str) = match path.as_str() {
            "/" | "/index.html" => (
                include_bytes!("../public/index.html"),
                "text/html; charset=utf-8",
            ),
            "/app.js" => (
                include_bytes!("../public/app.js"),
                "text/javascript; charset=utf-8",
            ),
            "/styles.css" => (
                include_bytes!("../public/styles.css"),
                "text/css; charset=utf-8",
            ),
            _ => return Err(AppError::new(404, "页面不存在")),
        };
        let mut response = Response::new(if method == "HEAD" {
            Body::empty()
        } else {
            Body::from(bytes)
        });
        response
            .headers_mut()
            .insert("content-type", HeaderValue::from_str(content_type).unwrap());
        response
            .headers_mut()
            .insert("cache-control", HeaderValue::from_static("no-cache"));
        return Ok(response);
    }
    verify_origin(request.headers(), state.secure)?;
    let session_cookie = cookie(request.headers());
    if path == "/api/session" && method == "GET" {
        return Ok(json_response(
            json!({"authenticated":state.auth.authenticated(&session_cookie).await}),
        ));
    }
    if path == "/api/login" && method == "POST" {
        let value = body(request).await?;
        let set_cookie = state
            .auth
            .login(
                &peer.ip().to_string(),
                value["password"].clone(),
                state.secure,
            )
            .await?;
        let mut response = json_response(json!({"ok":true}));
        response.headers_mut().insert(
            "set-cookie",
            HeaderValue::from_str(&set_cookie)
                .map_err(|_| AppError::internal("登录会话生成失败"))?,
        );
        return Ok(response);
    }
    if !state.auth.authenticated(&session_cookie).await {
        return Err(AppError::new(401, "请先输入访问口令"));
    }
    if path == "/api/logout" && method == "POST" {
        body(request).await?;
        let value = state.auth.logout(&session_cookie).await;
        state.session_changed.notify_waiters();
        let mut response = json_response(json!({"ok":true}));
        response
            .headers_mut()
            .insert("set-cookie", HeaderValue::from_str(&value).unwrap());
        return Ok(response);
    }
    if path == "/api/status" && method == "GET" {
        return Ok(json_response(state.status().await));
    }
    if path == "/api/codex-info" && method == "GET" {
        return Ok(json_response(state.bridge.codex_info().await?));
    }
    if path == "/api/events" && method == "GET" {
        let timeline = query["view"] == "timeline";
        return Ok(events(state, session_cookie, timeline).await);
    }
    if path == "/api/projects" && method == "GET" {
        return Ok(json_response(state.bridge.projects().await?));
    }
    // 只在登录校验后开放目录浏览，不复用可读取文件内容的附件接口。
    if path == "/api/project-directories" && method == "GET" {
        let directory = query["path"].as_str().unwrap_or_default().to_owned();
        return Ok(json_response(
            crate::project_directories::list(directory).await?,
        ));
    }
    if path == "/api/projects" && method == "POST" {
        let value = body(request).await?;
        let operation = field(&value, "operationId")?;
        let directory = field(&value, "path")?;
        let name = field(&value, "name")?.trim().to_owned();
        if name.is_empty() || name.chars().any(char::is_control) {
            return Err(AppError::new(400, "请输入有效的项目名称。"));
        }
        let payload = json!({"action":"create-project","path":directory,"name":name});
        let bridge = state.bridge.clone();
        let key = operation.clone();
        return Ok(json_response(
            state
                .operations
                .execute(&operation, payload, async move {
                    bridge.create_project(name, directory, key).await
                })
                .await?,
        ));
    }
    if path == "/api/files/info" && method == "GET" {
        let size = state
            .bridge
            .attachment_info(&field(&query, "path")?)
            .await?;
        if !state.auth.authenticated(&session_cookie).await {
            return Err(AppError::new(401, "登录已失效，请重新登录。"));
        }
        return Ok(json_response(
            json!({"size":size,"confirmationThreshold":crate::attachments::MAX_FILE_BYTES}),
        ));
    }
    if path == "/api/files" && method == "GET" {
        // 复用上面的来源与 Cookie 检查；不允许静态文件路由绕过鉴权访问主机目录。
        // 只有显式 download=1 才返回原始文件，禁止与压缩预览混用。
        let download = match query.get("download") {
            None => false,
            Some(value) if value == "1" && query.get("preview").is_none() => true,
            _ => return Err(AppError::new(400, "下载参数无效，不能同时请求预览。")),
        };
        let requested_path = field(&query, "path")?;
        if download {
            let slot = state
                .download_streams
                .clone()
                .acquire_owned()
                .await
                .map_err(|_| AppError::new(503, "附件下载服务已停止。"))?;
            let confirmed = query
                .get("confirmedSize")
                .map(|value| {
                    value
                        .as_str()
                        .and_then(|v| v.parse::<u64>().ok())
                        .ok_or_else(|| AppError::new(400, "下载确认大小无效。"))
                })
                .transpose()?;
            let original = state
                .bridge
                .attachment_download(&requested_path, confirmed)
                .await?;
            if !state.auth.authenticated(&session_cookie).await {
                return Err(AppError::new(401, "登录已失效，请重新登录。"));
            }
            let (body, size) = match original {
                crate::attachments::Download::Buffered(bytes) => {
                    let size = bytes.len() as u64;
                    (Body::from(bytes), size)
                }
                crate::attachments::Download::Stream(file) => {
                    let size = file.size;
                    let auth = state.auth.clone();
                    // 背压控制磁盘读取，每次只保留 64 KiB；注销或后端重连会终止后续传输。
                    let stream = futures_util::stream::try_unfold(
                        (file, auth, session_cookie, slot),
                        |(mut file, auth, cookie, slot)| async move {
                            if !auth.authenticated(&cookie).await {
                                return Err(std::io::Error::other("登录已失效"));
                            }
                            Ok(file
                                .chunk()
                                .await?
                                .map(|bytes| (bytes, (file, auth, cookie, slot))))
                        },
                    );
                    (Body::from_stream(stream), size)
                }
            };
            return download_response(body, size, &requested_path);
        }
        let mut attachment = state.bridge.attachment(&requested_path).await?;
        let mut preview_headers = None;
        if query["preview"] == "image" {
            let preview = crate::image_preview::prepare(attachment).await?;
            preview_headers = Some((preview.original_bytes, preview.compressed));
            attachment = preview.attachment;
        }
        // 文件可能在并发限额中排队；退出登录后不再把排队完成的正文发给旧会话。
        if !state.auth.authenticated(&session_cookie).await {
            return Err(AppError::new(401, "登录已失效，请重新输入访问口令。"));
        }
        let mut response = Response::new(Body::from(attachment.bytes));
        response.headers_mut().insert(
            "content-type",
            HeaderValue::from_static(attachment.content_type),
        );
        if let Some((original_bytes, compressed)) = preview_headers {
            response.headers_mut().insert(
                "x-image-original-bytes",
                HeaderValue::from_str(&original_bytes.to_string()).unwrap(),
            );
            response.headers_mut().insert(
                "x-image-preview",
                HeaderValue::from_static(if compressed { "compressed" } else { "original" }),
            );
        }
        // handle 统一补充 no-store 与 nosniff，所有附件响应都禁止缓存和 MIME 猜测。
        return Ok(response);
    }
    if path == "/api/session-options" && method == "GET" {
        return Ok(json_response(state.bridge.session_options().await?));
    }
    if path == "/api/threads" && method == "GET" {
        return Ok(json_response(state.bridge.list(query).await?));
    }
    if path == "/api/threads" && method == "POST" {
        let value = body(request).await?;
        let operation = field(&value, "operationId")?;
        // 省略、null 与空字符串都代表明确“不归属项目”，在进入台账前归一为 None。
        // 三种写法重试同一 operationId 时因此命中同一记录，不会重复创建或误报冲突；
        // 数字、布尔或对象不能悄悄降级为无项目，非空字符串仍交给 Bridge 校验项目。
        let project_id = match value.get("projectId") {
            None | Some(Value::Null) => None,
            Some(Value::String(id)) if id.is_empty() => None,
            Some(Value::String(id)) => Some(id.clone()),
            _ => return Err(AppError::new(400, "项目编号必须为字符串或 null")),
        };
        let settings = value.get("settings").cloned().unwrap_or(Value::Null);
        // 在进入操作台账前统一默认值，旧客户端重试和显式默认值保持同一语义。
        let canonical = crate::session_settings::validate(&settings, true)?;
        let payload = json!({"action":"create","projectId":project_id,"settings":canonical});
        let bridge = state.bridge.clone();
        return Ok(json_response(
            state
                .operations
                .execute(&operation, payload, async move {
                    bridge
                        .create_with_settings(project_id.as_deref(), settings)
                        .await
                })
                .await?,
        ));
    }
    let segments: Vec<&str> = path.trim_start_matches('/').split('/').collect();
    if segments.len() >= 3 && segments[0] == "api" && segments[1] == "threads" {
        let id = segments[2].to_string();
        if id.is_empty()
            || !id
                .bytes()
                .all(|byte| byte.is_ascii_alphanumeric() || byte == b'-')
        {
            return Err(AppError::new(404, "接口不存在"));
        }
        if method == "GET" && segments.len() == 3 {
            return Ok(json_response(if query["view"] == "timeline" {
                state.bridge.timeline_detail(&id).await?
            } else if query["view"] == "summary" {
                state.bridge.summary_detail(&id).await?
            } else {
                state.bridge.detail(&id).await?
            }));
        }
        if method == "POST" && segments.len() == 5 && segments[3] == "attachments" {
            state.bridge.require_attachment_target(&id).await?;
            if request
                .headers()
                .get("content-type")
                .and_then(|v| v.to_str().ok())
                != Some("application/octet-stream")
            {
                return Err(AppError::new(415, "上传附件必须使用二进制正文"));
            }
            let _permit = state.uploads.permit().await?;
            let name = field(&query, "name")?;
            let uploaded = state
                .uploads
                .put_stream(
                    &id,
                    segments[4],
                    &name,
                    query["image"] == "1",
                    request.into_body(),
                )
                .await?;
            if !state.auth.authenticated(&session_cookie).await {
                return Err(AppError::new(401, "登录已失效，请重新登录"));
            }
            return Ok(json_response(json!({"attachment":uploaded})));
        }
        if method == "POST" && segments.len() == 4 && segments[3] == "execute-plan" {
            let value = body(request).await?;
            let operation = field(&value, "operationId")?;
            let source = field(&value, "sourceTurnId")?;
            let item = field(&value, "planItemId")?;
            if source.is_empty() || item.is_empty() || source.len() > 200 || item.len() > 200 {
                return Err(AppError::new(400, "计划来源编号无效"));
            }
            let bridge = state.bridge.clone();
            let plans = state.operations.clone();
            let payload =
                json!({"action":"execute-plan","id":id,"sourceTurnId":source,"planItemId":item});
            return Ok(json_response(
                state
                    .operations
                    .execute(&operation, payload, async move {
                        bridge.execute_plan(&id, &source, &item, plans).await
                    })
                    .await?,
            ));
        }
        if method == "POST" && segments.len() == 4 && segments[3] == "settings" {
            let value = body(request).await?;
            let operation = field(&value, "operationId")?;
            let settings = value.get("settings").cloned().unwrap_or(Value::Null);
            let canonical = crate::session_settings::validate(&settings, false)?;
            let payload = json!({"action":"settings","id":id,"settings":canonical});
            let bridge = state.bridge.clone();
            return Ok(json_response(
                state
                    .operations
                    .execute(&operation, payload, async move {
                        bridge.update_settings(&id, settings).await
                    })
                    .await?,
            ));
        }
        if method == "GET" && segments.len() == 4 && segments[3] == "turns" {
            return Ok(json_response(if query["view"] == "timeline" {
                state
                    .bridge
                    .timeline_turns(&id, query["cursor"].as_str())
                    .await?
            } else if query["view"] == "summary" {
                state
                    .bridge
                    .summary_turns(&id, query["cursor"].as_str())
                    .await?
            } else {
                state.bridge.turns(&id, query["cursor"].as_str()).await?
            }));
        }
        // 与所有历史读取共用现有登录鉴权；轮次标识只作为结构化 RPC 参数传递。
        if method == "GET"
            && segments.len() == 7
            && segments[3] == "turns"
            && segments[5] == "items"
        {
            for value in [segments[4], segments[6]] {
                if value.is_empty()
                    || value.len() > 256
                    || !value
                        .bytes()
                        .all(|b| b.is_ascii_alphanumeric() || b == b'-' || b == b'_')
                {
                    return Err(AppError::new(400, "执行记录编号格式无效"));
                }
            }
            if let Some(before) = query["before"].as_str() {
                if before.len() > 256
                    || !before
                        .bytes()
                        .all(|b| b.is_ascii_alphanumeric() || b == b'-' || b == b'_')
                {
                    return Err(AppError::new(400, "执行记录锚点格式无效"));
                }
            }
            return Ok(json_response(
                state
                    .bridge
                    .item_detail(&id, segments[4], segments[6], query["before"].as_str())
                    .await?,
            ));
        }
        if method == "GET"
            && segments.len() == 6
            && segments[3] == "turns"
            && segments[5] == "items"
        {
            let turn = segments[4];
            if turn.is_empty()
                || turn.len() > 128
                || !turn
                    .bytes()
                    .all(|b| b.is_ascii_alphanumeric() || b == b'-' || b == b'_')
            {
                return Err(AppError::new(400, "轮次编号格式无效"));
            }
            return Ok(json_response(
                state
                    .bridge
                    .turn_items(&id, turn, query["cursor"].as_str())
                    .await?,
            ));
        }
        if method == "POST" && segments.len() == 4 && ["send", "interrupt"].contains(&segments[3]) {
            let value = body(request).await?;
            let operation = field(&value, "operationId")?;
            let bridge = state.bridge.clone();
            if segments[3] == "send" {
                let text = field(&value, "text")?;
                let expected_turn = value["expectedTurnId"].as_str().map(str::to_owned);
                if !value["expectedTurnId"].is_null() && expected_turn.is_none() {
                    return Err(AppError::new(400, "目标轮次格式无效"));
                }
                let target = match value.get("expectedControlTarget") {
                    None | Some(Value::Null) => "shared".to_string(),
                    Some(Value::String(target)) => target.clone(),
                    _ => return Err(AppError::new(400, "会话控制目标格式无效")),
                };
                let attachment_ids: Vec<String> = match value.get("attachments") {
                    None => Vec::new(),
                    Some(Value::Array(ids)) => ids
                        .iter()
                        .map(|id| {
                            id.as_str()
                                .map(str::to_owned)
                                .ok_or_else(|| AppError::new(400, "附件编号格式无效"))
                        })
                        .collect::<Result<_>>()?,
                    _ => return Err(AppError::new(400, "附件列表格式无效")),
                };
                let uploads = state.uploads.clone();
                // 空附件保持旧台账指纹，旧网页重试已有操作仍能命中原结果。
                let mut payload = json!({"action":"send","id":id,"text":text,"expectedTurnId":expected_turn,"expectedControlTarget":target});
                if !attachment_ids.is_empty() {
                    payload["attachments"] = json!(attachment_ids);
                }
                return Ok(json_response(
                    state
                        .operations
                        .execute(&operation, payload, async move {
                            let attachments = uploads.resolve(&id, &attachment_ids).await?;
                            bridge
                                .send_with_attachments(
                                    &id,
                                    &text,
                                    expected_turn.as_deref(),
                                    &target,
                                    &attachments,
                                )
                                .await
                        })
                        .await?,
                ));
            }
            let turn = field(&value, "turnId")?;
            let payload = json!({"action":"interrupt","id":id,"turnId":turn});
            return Ok(json_response(
                state
                    .operations
                    .execute(&operation, payload, async move {
                        bridge.interrupt(&id, &turn).await
                    })
                    .await?,
            ));
        }
    }
    if segments.len() == 4
        && segments[0] == "api"
        && segments[1] == "requests"
        && segments[3] == "respond"
        && method == "POST"
    {
        // 审批 ID 由当前 RPC epoch 生成；百分号解码后只作为业务标识，不参与路径访问。
        let id = percent_decode(segments[2])?;
        let value = body(request).await?;
        let operation = field(&value, "operationId")?;
        let answer = value
            .get("response")
            .cloned()
            .ok_or_else(|| AppError::new(400, "缺少审批响应"))?;
        let payload = json!({"action":"respond","id":id,"response":answer});
        let bridge = state.bridge.clone();
        return Ok(json_response(
            state
                .operations
                .execute(&operation, payload, async move {
                    bridge.respond(&id, answer).await
                })
                .await?,
        ));
    }
    if segments.len() == 3 && segments[0] == "api" && segments[1] == "operations" && method == "GET"
    {
        let mut value = state
            .operations
            .get(segments[2])
            .await
            .ok_or_else(|| AppError::new(404, "操作记录不存在，请核对会话后决定是否重试"))?;
        if let Some(object) = value.as_object_mut() {
            object.remove("fingerprint");
        }
        return Ok(json_response(value));
    }
    Err(AppError::new(404, "接口不存在"))
}

fn percent_decode(value: &str) -> Result<String> {
    let bytes = value.as_bytes();
    let mut result = Vec::new();
    let mut index = 0;
    while index < bytes.len() {
        if bytes[index] == b'%' {
            let hex = bytes
                .get(index + 1..index + 3)
                .and_then(|value| std::str::from_utf8(value).ok())
                .and_then(|value| u8::from_str_radix(value, 16).ok())
                .ok_or_else(|| AppError::new(400, "请求编号格式无效"))?;
            result.push(hex);
            index += 3;
        } else {
            result.push(bytes[index]);
            index += 1;
        }
    }
    String::from_utf8(result).map_err(|_| AppError::new(400, "请求编号格式无效"))
}

async fn handle(
    State(state): State<WebState>,
    ConnectInfo(peer): ConnectInfo<SocketAddr>,
    request: Request,
) -> Response {
    let mut response = match dispatch(state, peer, request).await {
        Ok(value) => value,
        Err(error) => error.into_response(),
    };
    let headers = response.headers_mut();
    headers.insert(
        "x-content-type-options",
        HeaderValue::from_static("nosniff"),
    );
    headers.insert("referrer-policy", HeaderValue::from_static("no-referrer"));
    // Radix 浮层定位、滚动锁定和 ScrollArea 会写入动态样式，自托管字体内嵌为 data URI。
    // 仅允许内联样式；脚本与接口继续限于本机来源，Markdown 不接收原始 HTML。
    headers.insert("content-security-policy", HeaderValue::from_static("default-src 'self'; script-src 'self'; style-src 'self' 'unsafe-inline'; font-src 'self' data:; connect-src 'self'; img-src 'self' data: blob: http: https:; frame-ancestors 'none'; base-uri 'none'; form-action 'self'"));
    if !headers.contains_key("cache-control") {
        headers.insert("cache-control", HeaderValue::from_static("no-store"));
    }
    response
}

/// 启动附加网关。停止信号只断开本客户端，绝不结束桌面及其后端。
pub async fn run(
    config: Config,
    attached: AttachedConnection,
    listener: TcpListener,
    shutdown: impl Future<Output = ()> + Send + 'static,
) -> Result<()> {
    run_with_ready(config, attached, listener, shutdown, |_| {}).await
}

/// 窗口直接接收已完成鉴权初始化的连接链接，不读取日志或重复生成口令。
/// 回调只在桌面连接成功且即将监听时执行一次；原命令行和测试入口继续使用 run。
pub async fn run_with_ready(
    config: Config,
    attached: AttachedConnection,
    listener: TcpListener,
    shutdown: impl Future<Output = ()> + Send + 'static,
    ready: impl FnOnce(Vec<String>) + Send,
) -> Result<()> {
    let _ = rustls::crypto::ring::default_provider().install_default();
    let tls = if let Some((certificate, key)) = &config.tls {
        Some(
            axum_server::tls_rustls::RustlsConfig::from_pem_file(certificate, key)
                .await
                .map_err(|_| AppError::internal("无法读取 HTTPS 证书或私钥，请检查 PEM 文件。"))?,
        )
    } else {
        None
    };
    let (auth, password) = Auth::open_with_password(&config.runtime, config.password).await?;
    // 地址也在创建连接和后台任务前检查，配置错误不会留下轮询或关闭等待任务。
    let address = login_address(&config.host, config.port, tls.is_some(), &password)?;
    // 使用已绑定的地址族筛选网卡，避免将 IPv6 地址打印给只监听 IPv4 的服务。
    // 枚举失败不影响服务启动，至少仍显示可以在本机打开的登录链接。
    let bound = listener.local_addr()?;
    let interfaces = match if_addrs::get_if_addrs() {
        Ok(interfaces) => interfaces
            .into_iter()
            // 已断开或停用的网卡不具有当前可用的访问链路，不展示其残留地址。
            .filter(|interface| interface.is_oper_up())
            .map(|interface| interface.ip())
            .collect(),
        Err(_) => {
            eprintln!("无法枚举本机网卡，请使用主机实际 IP 和监听端口访问。");
            Vec::new()
        }
    };
    let addresses = access_hosts(bound.ip(), interfaces)
        .iter()
        .map(|host| login_address(&host.to_string(), bound.port(), tls.is_some(), &password))
        .collect::<Result<Vec<_>>>()?;
    drop(password);
    let operations = OperationStore::open(config.runtime.join("operations.json")).await?;
    let uploads = crate::uploads::UploadStore::open(config.runtime.clone()).await?;
    let rpc = Rpc::new(attached.url.clone(), attached.token.clone());
    let bridge = Bridge::new(rpc.clone());
    if let Err(error) = rpc.connect().await {
        rpc.close();
        return Err(error);
    }
    let (stopping_tx, stopping_rx) = watch::channel(false);
    let state = WebState {
        auth,
        bridge: bridge.clone(),
        operations,
        uploads,
        download_streams: Arc::new(tokio::sync::Semaphore::new(2)),
        secure: tls.is_some(),
        web_enabled: config.web_enabled,
        host_name: hostname::get()
            .unwrap_or_default()
            .to_string_lossy()
            .into_owned(),
        session_changed: Arc::new(Notify::new()),
        stopping: stopping_rx.clone(),
    };
    let app = Router::new().fallback(any(handle)).with_state(state);
    let handle = axum_server::Handle::new();
    let shutdown_handle = handle.clone();
    let shutdown_rpc = rpc.clone();
    let shutdown_task = tokio::spawn(async move {
        shutdown.await;
        let _ = stopping_tx.send(true);
        shutdown_rpc.close();
        shutdown_handle.graceful_shutdown(Some(Duration::from_secs(3)));
    });
    let polling = tokio::spawn(async move {
        let mut stopping = stopping_rx;
        let mut interval = tokio::time::interval(Duration::from_secs(10));
        loop {
            tokio::select! {
                _ = stopping.changed() => break,
                _ = interval.tick() => { let _ = bridge.sync_loaded().await; }
            }
        }
    });
    println!("\n  ✨ Codex Remote · 已就绪，开工吧！\n");
    if config.web_enabled {
        println!("  🌐 网页访问已开启，本机链接：\n     {address}\n");
    } else {
        println!("  📱 APP 连接已就绪，将下方链接粘贴到 APP 的主机地址即可。\n");
    }
    println!("  📱 当前监听网卡的访问链接（可直接粘贴到 APP）：");
    for address in &addresses {
        println!("     {address}");
    }
    println!("     其他设备请选择可互通的局域网或 VPN 地址；连接仍受网络与防火墙影响。\n");
    println!("  💡 保持这个窗口开启，就能随时远程操作。");
    println!("     按 Ctrl+C 停止连接服务，桌面任务会继续运行。\n");
    if config.web_enabled && config.open_browser {
        open_browser(&address);
    }
    ready(addresses.clone());
    // 启动链接只用于终端与打开浏览器，长期运行的鉴权状态不持有该明文链接。
    drop(address);
    drop(addresses);
    let service = app.into_make_service_with_connect_info::<SocketAddr>();
    let result = if let Some(tls) = tls {
        axum_server::from_tcp_rustls(listener, tls)
            .handle(handle)
            .serve(service)
            .await
    } else {
        axum_server::from_tcp(listener)
            .handle(handle)
            .serve(service)
            .await
    };
    rpc.close();
    polling.abort();
    shutdown_task.abort();
    result.map_err(|_| AppError::internal("主机服务已停止：监听或连接处理失败。"))
}

/// 通配监听时列出同地址族的全部本机单播 IP，包含局域网、VPN 和虚拟网卡。
/// 指定网卡时只列出真正绑定的地址，不宣称其他网卡也能接收连接；排序去重保证输出稳定。
/// IPv6 链路本地地址需要作用域编号，普通浏览器链接无法通用表达，因此不生成误导链接。
fn access_hosts(bound: IpAddr, interfaces: Vec<IpAddr>) -> Vec<IpAddr> {
    if !bound.is_unspecified() {
        return vec![bound];
    }
    let loopback = if bound.is_ipv4() {
        IpAddr::V4(Ipv4Addr::LOCALHOST)
    } else {
        IpAddr::V6(Ipv6Addr::LOCALHOST)
    };
    let mut hosts = vec![loopback];
    hosts.extend(interfaces.into_iter().filter(|ip| {
        ip.is_ipv4() == bound.is_ipv4()
            && !ip.is_unspecified()
            && !ip.is_multicast()
            && !matches!(ip, IpAddr::V4(ip) if *ip == Ipv4Addr::BROADCAST)
            && !matches!(ip, IpAddr::V6(ip) if ip.is_unicast_link_local())
    }));
    hosts.sort_unstable();
    hosts.dedup();
    hosts
}

/// 自动登录口令放入 URL 片段，浏览器不会把它随静态页面请求发送给服务器。
/// 表单编码必须与浏览器 URLSearchParams 对称，保证中文、空格和 & + # 等字符不被改写。
fn login_address(host: &str, port: u16, secure: bool, password: &str) -> Result<String> {
    let host = match host {
        "0.0.0.0" => "127.0.0.1",
        "::" => "::1",
        other => other,
    };
    let host = if host.contains(':') && !host.starts_with('[') {
        format!("[{host}]")
    } else {
        host.to_string()
    };
    let address = format!(
        "{}://{}:{}",
        if secure { "https" } else { "http" },
        host,
        port
    );
    let mut address = url::Url::parse(&address)
        .map_err(|_| AppError::new(400, "网页地址格式不正确，请检查 --host 和 --port。"))?;
    let fragment = url::form_urlencoded::Serializer::new(String::new())
        .append_pair("token", password)
        .finish();
    address.set_fragment(Some(&fragment));
    Ok(address.into())
}

fn open_browser(address: &str) {
    #[cfg(windows)]
    {
        use windows_sys::Win32::UI::{Shell::ShellExecuteW, WindowsAndMessaging::SW_SHOWNORMAL};
        // 通过系统 URL 关联打开默认浏览器，目标始终是上方生成的 HTTP(S) 链接。
        // 不启动 explorer.exe，也不传目录或 shell 命令，避免资源管理器解释失败后弹出文件夹。
        let verb: Vec<u16> = "open\0".encode_utf16().collect();
        let target: Vec<u16> = address.encode_utf16().chain(Some(0)).collect();
        let result = unsafe {
            ShellExecuteW(
                std::ptr::null_mut(),
                verb.as_ptr(),
                target.as_ptr(),
                std::ptr::null(),
                std::ptr::null(),
                SW_SHOWNORMAL,
            )
        };
        if result as isize <= 32 {
            eprintln!("请手动打开网页：{address}");
        }
    }
    #[cfg(target_os = "macos")]
    {
        extern "C" {
            fn cr_open_browser(address: *const std::ffi::c_char) -> std::ffi::c_int;
        }
        // 系统直接接收 URL，带口令的片段不会出现在其他进程的命令行里。
        if !std::ffi::CString::new(address)
            .is_ok_and(|url| unsafe { cr_open_browser(url.as_ptr()) != 0 })
        {
            eprintln!("无法打开默认浏览器，请使用本机连接链接。");
        }
    }
    #[cfg(not(any(windows, target_os = "macos")))]
    eprintln!("请手动打开网页：{address}");
}

#[cfg(test)]
mod tests {
    use super::*;
    #[test]
    fn access_links_include_all_bound_interfaces_without_duplicates() {
        // 使用多网卡、VPN 和无效地址夹具，验证不会遗漏可用 IPv4，也不会打印未监听的 IPv6。
        let interfaces = [
            "192.168.1.10",
            "10.8.0.2",
            "192.168.1.10",
            "127.0.0.1",
            "0.0.0.0",
            "224.0.0.1",
            "255.255.255.255",
            "2001:db8::1",
        ]
        .map(|ip| ip.parse().unwrap())
        .to_vec();
        let hosts = access_hosts("0.0.0.0".parse().unwrap(), interfaces.clone());
        assert_eq!(
            hosts,
            ["10.8.0.2", "127.0.0.1", "192.168.1.10"].map(|ip| ip.parse::<IpAddr>().unwrap())
        );
        assert_eq!(
            access_hosts("192.168.1.10".parse().unwrap(), interfaces),
            vec!["192.168.1.10".parse::<IpAddr>().unwrap()]
        );
        assert_eq!(
            access_hosts("0.0.0.0".parse().unwrap(), Vec::new()),
            vec![IpAddr::V4(Ipv4Addr::LOCALHOST)]
        );
        let ipv6 = ["::", "::1", "fe80::1", "2001:db8::1", "192.168.1.10"]
            .map(|ip| ip.parse().unwrap())
            .to_vec();
        assert_eq!(
            access_hosts("::".parse().unwrap(), ipv6),
            ["::1", "2001:db8::1"].map(|ip| ip.parse::<IpAddr>().unwrap())
        );
    }

    #[test]
    fn login_link_round_trips_special_passwords_without_query_secrets() {
        let password = "青春出发 密码&+?#%= /2026";
        for (host, secure, expected_host) in [
            ("0.0.0.0", false, "127.0.0.1"),
            ("::", true, "[::1]"),
            ("192.168.1.10", false, "192.168.1.10"),
        ] {
            let address = login_address(host, 3210, secure, password).unwrap();
            let parsed = url::Url::parse(&address).unwrap();
            assert_eq!(parsed.host_str(), Some(expected_host));
            assert_eq!(parsed.scheme(), if secure { "https" } else { "http" });
            assert_eq!(parsed.port(), Some(3210));
            assert!(parsed.query().is_none());
            let pairs: Vec<_> =
                url::form_urlencoded::parse(parsed.fragment().unwrap().as_bytes()).collect();
            assert_eq!(pairs, vec![("token".into(), password.into())]);
        }
    }

    #[test]
    fn origin_requires_matching_scheme_and_host() {
        let mut headers = HeaderMap::new();
        headers.insert("host", "127.0.0.1:3210".parse().unwrap());
        headers.insert("origin", "http://127.0.0.1:3210".parse().unwrap());
        assert!(verify_origin(&headers, false).is_ok());
        assert_eq!(verify_origin(&headers, true).unwrap_err().status, 403);
        headers.insert("sec-fetch-site", "cross-site".parse().unwrap());
        assert_eq!(verify_origin(&headers, false).unwrap_err().status, 403);
        // 同源校验不限制客户端 IP，浏览器通过局域网地址访问时也应通过。
        headers.remove("sec-fetch-site");
        headers.insert("host", "192.168.1.10:3210".parse().unwrap());
        headers.insert("origin", "http://192.168.1.10:3210".parse().unwrap());
        assert!(verify_origin(&headers, false).is_ok());
    }
    #[test]
    fn approval_identifier_decoding_is_literal_and_checked() {
        assert_eq!(percent_decode("3%3Arequest-1").unwrap(), "3:request-1");
        assert_eq!(percent_decode("a+b").unwrap(), "a+b");
        assert!(percent_decode("%FF").is_err());
        assert!(percent_decode("%1").is_err());
    }
}
