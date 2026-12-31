//! 浏览器入口与文件内容分开。入口没有文件访问权，只有 App 登录后签发的单次票据
//! 才能换取一份已校验的快照。浏览器无需登录，也没有任何根据目录或文件名读取资源的路由。
use super::*;

fn page(status: StatusCode, bytes: impl Into<Body>, policy: &'static str) -> Response {
    let mut response = Response::new(bytes.into());
    *response.status_mut() = status;
    let headers = response.headers_mut();
    headers.insert(
        "content-type",
        HeaderValue::from_static("text/html; charset=utf-8"),
    );
    headers.insert("content-security-policy", HeaderValue::from_static(policy));
    headers.insert(
        "cross-origin-opener-policy",
        HeaderValue::from_static("same-origin"),
    );
    headers.insert(
        "permissions-policy",
        HeaderValue::from_static("camera=(), microphone=(), geolocation=()"),
    );
    response
}

pub(super) fn viewer() -> Response {
    // 只有固定的入口页面可以提交表单。票据在 URL 片段中，初次 GET 和访问日志均不含票据。
    page(StatusCode::OK, include_str!("viewer.html"),
        "default-src 'none'; style-src 'unsafe-inline'; script-src 'unsafe-inline'; connect-src 'self'; frame-src 'self'; frame-ancestors 'none'; base-uri 'none'; form-action 'self'")
}

pub(super) async fn redeem(auth: &Auth, request: Request, refresh: bool) -> Result<Response> {
    // 这个端点不接受登录 Cookie、路径或文件 ID 作为授权。只读浏览器提交的固定长度表单。
    // TLS 可能终止在反向代理上，检查浏览器的同源标记，不依赖主机看到的内部协议。
    if request
        .headers()
        .get("sec-fetch-site")
        .is_some_and(|site| site != "same-origin")
    {
        return Err(AppError::new(403, "请从客户端打开预览。"));
    }
    let bytes = to_bytes(request.into_body(), 128).await.unwrap_or_default();
    let token = std::str::from_utf8(&bytes)
        .ok()
        .and_then(|form| form.strip_prefix("ticket="))
        .filter(|token| {
            token.len() == 43
                && token
                    .bytes()
                    .all(|b| b.is_ascii_alphanumeric() || b == b'_' || b == b'-')
        });
    if refresh {
        if let Some(token) = token {
            if let Some((access, refresh)) = auth.refresh_preview(token).await {
                return Ok(json_response(json!({"access":access, "refresh":refresh})));
            }
        }
        return Err(AppError::new(410, "预览已过期，请从客户端重新打开。"));
    }
    // 两层沙箱均不授予同源权限。允许内嵌脚本、样式和数据图片，但不允许加载主机接口、
    // 外部脚本、嵌套页面或表单提交。即使直接请求正文，HTTP 响应上的 sandbox 仍然生效。
    const POLICY: &str = "sandbox allow-scripts; default-src 'none'; script-src 'unsafe-inline'; style-src 'unsafe-inline'; img-src data: blob:; font-src data:; media-src data: blob:; base-uri 'none'; form-action 'none'; frame-ancestors 'self'";
    if let Some(token) = token {
        if let Some(content) = auth.take_preview(token).await {
            return Ok(page(StatusCode::OK, content, POLICY));
        }
    }
    Ok(page(
        StatusCode::GONE,
        r#"<!doctype html><meta name="viewport" content="width=device-width,initial-scale=1"><body style="font:16px system-ui;text-align:center;margin:35vh 24px 0;color:#48465b">预览链接已失效，请回到客户端重新打开。</body>"#,
        POLICY,
    ))
}
