//! Windows 共享后端的启动检查。只把固定的操作提示传给主机窗口。

use crate::rpc::Rpc;
use std::time::Duration;

/// 共享连接握手成功不代表桌面已经取得工作区路由。先让桌面自己的初始化请求
/// 进入队列，再在主机已有的连接上只读检查一次，不轮询、不刷新登录凭据。
pub async fn account_notice(rpc: &Rpc) -> Option<&'static str> {
    let epoch = rpc.epoch();
    tokio::time::sleep(Duration::from_secs(2)).await;
    check_account(rpc, epoch, Duration::from_secs(15)).await
}

async fn check_account(rpc: &Rpc, epoch: u64, timeout: Duration) -> Option<&'static str> {
    const ROUTING_NOTICE: &str =
        "启动时工作区路由不可用。\n请检查网络和代理，在 ChatGPT 新建窗口。";
    // 初始化期间如果共享连接已经更换，旧检查结果不再代表当前桌面。
    let current = || rpc.connected() && rpc.epoch() == epoch;
    if !current() {
        return None;
    }
    let result = rpc
        .call_timeout(
            "account/read",
            serde_json::json!({"refreshToken":false}),
            timeout,
        )
        .await;
    if !current() {
        return None;
    }

    // account/read 只反映本地后端的账号检查。不能据此推断云端 durable 状态、
    // Statsig 的开关值或具体功能是否可用。只识别明确的异常，绝不转发上游原文。
    match result {
        Ok(value)
            if value["requiresOpenaiAuth"] == true
                && value.get("account").is_some_and(serde_json::Value::is_null) =>
        {
            Some("检查时桌面尚未登录。\n请在 ChatGPT 登录后新建窗口。")
        }
        // Windows 桌面在 RPC 成功后才解析顶层路由。只有 ChatGPT 登录明确返回
        // null 才能据此判定异常。旧版缺字段时还可能使用兼容路由，不能按空值处理。
        Ok(value)
            if value["account"]["type"] == "chatgpt"
                && value
                    .get("workspaceRouting")
                    .is_some_and(serde_json::Value::is_null) =>
        {
            Some(ROUTING_NOTICE)
        }
        Err(error) if error.status == 504 => {
            Some("启动时账号检查超时。\n请检查网络和代理，在 ChatGPT 新建窗口。")
        }
        Err(error)
            if error
                .message
                .to_ascii_lowercase()
                .contains("workspace routing") =>
        {
            Some(ROUTING_NOTICE)
        }
        // 不支持该方法、缺失字段或无需登录的后端均不视为账号异常。
        _ => None,
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::rpc::test_support::mock;
    use serde_json::json;

    #[tokio::test]
    async fn account_probe_limits_requests_and_redacts_replies() {
        // 复现 Windows 启动日志中的长时间无响应和工作区路由错误。使用回环替身，
        // 既可检查请求内容，也能验证超时后同一条连接仍然能继续处理其他请求。
        for (reply, expected) in [
            (json!({"result":{"account":{"email":"private-test"}}}), None),
            // Electron 在账号 RPC 成功后还会检查顶层 workspaceRouting。显式为空时，
            // 客户端才会报告路由不可用；旧协议缺少该字段时则可能沿用旧路由。
            (
                json!({"result":{"account":{"type":"chatgpt"},"workspaceRouting":null}}),
                Some("工作区路由"),
            ),
            (
                json!({"result":{"account":{"type":"chatgpt"},"workspaceRouting":{"backendOrigin":"private-test"}}}),
                None,
            ),
            (json!({"result":{"account":{"type":"chatgpt"}}}), None),
            (
                json!({"result":{"account":{"type":"apiKey"},"workspaceRouting":null}}),
                None,
            ),
            (json!({"result":{"requiresOpenaiAuth":true}}), None),
            (
                json!({"result":{"account":null,"requiresOpenaiAuth":false}}),
                None,
            ),
            (
                json!({"result":{"account":null,"requiresOpenaiAuth":true}}),
                Some("尚未登录"),
            ),
            (
                json!({"error":{"code":-32601,"message":"unsupported"}}),
                None,
            ),
            (
                json!({"error":{"code":-32603,"message":"Workspace routing is unavailable private-test"}}),
                Some("工作区路由"),
            ),
            (
                json!({"error":{"code":-32603,"message":"workspace routing discovery timed out private-test"}}),
                Some("工作区路由"),
            ),
            (serde_json::Value::Null, Some("超时")),
        ] {
            let (rpc, _events, calls, task) = mock(move |method, _| match method {
                "account/read" => reply.clone(),
                _ => json!({"result":{"ok":true}}),
            })
            .await;
            let epoch = rpc.epoch();
            let notice = check_account(&rpc, epoch, Duration::from_millis(500)).await;
            assert_eq!(notice.is_some(), expected.is_some());
            if let Some(expected) = expected {
                let actual = notice.unwrap();
                assert!(actual.contains(expected) && actual.contains("ChatGPT"));
                assert!(!actual.contains("private-test"));
            }
            assert_eq!(rpc.call("echo", json!({})).await.unwrap()["ok"], true);
            assert_eq!(rpc.epoch(), epoch);
            let calls = calls.lock().unwrap();
            let requests: Vec<_> = calls
                .iter()
                .filter(|m| {
                    !matches!(
                        m["method"].as_str(),
                        Some("initialize" | "initialized" | "echo")
                    )
                })
                .collect();
            assert_eq!(requests.len(), 1);
            assert_eq!(requests[0]["method"], "account/read");
            assert_eq!(requests[0]["params"], json!({"refreshToken":false}));
            rpc.close();
            task.abort();
        }
    }

    #[tokio::test]
    async fn account_probe_skips_closed_or_replaced_connection() {
        let (rpc, _events, calls, task) =
            mock(|_, _| json!({"result":{"account":null,"requiresOpenaiAuth":true}})).await;
        let epoch = rpc.epoch();
        assert!(check_account(&rpc, epoch + 1, Duration::from_millis(500))
            .await
            .is_none());
        rpc.close();
        assert!(check_account(&rpc, epoch, Duration::from_millis(500))
            .await
            .is_none());
        assert!(!calls
            .lock()
            .unwrap()
            .iter()
            .any(|c| c["method"] == "account/read"));
        task.abort();
    }
}
