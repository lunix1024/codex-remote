//! macOS 正式启动走 Launch Services，桌面由系统按应用包打开。

use super::{AppError, DesktopInstallation, Result};
use std::ffi::{c_char, c_int, CString};
use std::os::unix::ffi::OsStrExt;
use std::time::Duration;
use tokio::process::Command;

extern "C" {
    fn codex_desktop_service_reachable() -> c_int;
    fn codex_desktop_launch(executable: *const c_char, environment: *const c_char) -> c_int;
}

/// 只取四个桥接变量的值，不能把主机的全部环境序列化后传给桌面。
fn workspace_environment(
    command: &Command,
    inherited: impl Fn(&std::ffi::OsStr) -> bool,
) -> Result<CString> {
    let mut environment = serde_json::Map::new();
    for key in [
        "CODEX_CLI_PATH",
        "CODEX_REMOTE_INTERNAL_MODE",
        "CODEX_REMOTE_DESKTOP_BINARY",
        "CODEX_REMOTE_DESKTOP_RUNTIME",
    ] {
        let value = command
            .as_std()
            .get_envs()
            .find(|(name, _)| *name == key)
            .and_then(|(_, value)| value?.to_str())
            .filter(|value| !value.is_empty() && !value.contains('\0'))
            .ok_or_else(|| AppError::internal("桌面桥接参数缺失或路径编码无效，未启动桌面。"))?;
        environment.insert(key.into(), value.into());
    }
    // 实测 Launch Services 可能继承调用者的部分环境。配置字典没提供删除键的接口，
    // 对原命令要求移除、并且当前确实存在的键显式覆盖为空，避免带入旧路由或主机口令。
    // 未设置的变量保持缺省，不能无条件创建 ELECTRON_RUN_AS_NODE 等开关。
    for (name, value) in command.as_std().get_envs() {
        if value.is_none() && inherited(name) {
            let name = name
                .to_str()
                .ok_or_else(|| AppError::internal("桌面环境变量名无效。"))?;
            environment.insert(name.into(), "".into());
        }
    }
    CString::new(serde_json::to_vec(&environment)?)
        .map_err(|_| AppError::internal("无法准备桌面启动环境。"))
}

/// 登录自启动时 Wi-Fi 或代理可能比菜单栏晚就绪。首次不通才短暂等待并复查，
/// 两次均失败也允许用户使用本地功能。网站可达与否不能替代实际的账号检查。
async fn wait_for_service<F: std::future::Future<Output = bool>>(
    mut probe: impl FnMut() -> F,
    backoff: Duration,
) {
    for delay in [backoff, backoff * 2] {
        if probe().await {
            return;
        }
        tokio::time::sleep(delay).await;
    }
}

fn launch_result(status: c_int) -> Result<u32> {
    match status {
        2.. => Ok(status as u32),
        // 超时后系统可能仍在完成启动，不能改用 spawn 补开或对未确认的进程发退出请求。
        -2 => Err(AppError::internal(
            "macOS 尚未确认桌面启动。请检查 ChatGPT 窗口状态后重试连接。",
        )),
        -3 => Err(AppError::internal(
            "桌面应用标识或路径与已选安装不一致，请检查安装位置。",
        )),
        _ => Err(AppError::internal(
            "macOS 无法打开 Codex App，请检查安装及访问权限。",
        )),
    }
}

pub(super) async fn launch(installation: &DesktopInstallation, command: &Command) -> Result<u32> {
    let executable = CString::new(installation.executable.as_os_str().as_bytes())
        .map_err(|_| AppError::internal("桌面路径无效。"))?;
    let environment = workspace_environment(command, |name| std::env::var_os(name).is_some())?;
    wait_for_service(
        || async {
            // NSURLSession 由系统处理代理和证书校验；每轮匿名 HEAD 最多等待 2.5 秒。
            tokio::task::spawn_blocking(|| unsafe { codex_desktop_service_reachable() == 1 })
                .await
                .unwrap_or(false)
        },
        Duration::from_millis(800),
    )
    .await;

    // 等待网络期间用户也可能手动打开桌面，已有实例不会接收启动环境，必须重新确认。
    super::assert_desktop_stopped(installation)?;
    let status = tokio::task::spawn_blocking(move || {
        // 两个 CString 在同步 FFI 返回前均有效。异步回调只持有 AppKit 对象。
        unsafe { codex_desktop_launch(executable.as_ptr(), environment.as_ptr()) }
    })
    .await
    .map_err(|_| AppError::internal("无法完成 macOS 桌面启动请求。"))?;
    launch_result(status)
}

/// 共享握手仅说明本地后端可用。给桌面自己的初始化留出时间，再通过已有的
/// 主机连接读取一次账号状态。不另开后端，不刷新凭据，不读取或保存用户会话。
pub async fn account_notice(rpc: &crate::rpc::Rpc) -> Option<&'static str> {
    tokio::time::sleep(Duration::from_secs(2)).await;
    read_login_state(rpc, Duration::from_secs(15)).await
}

async fn read_login_state(rpc: &crate::rpc::Rpc, timeout: Duration) -> Option<&'static str> {
    let result = rpc
        .call_timeout(
            "account/read",
            serde_json::json!({"refreshToken": false}),
            timeout,
        )
        .await;
    match result {
        Ok(value) if value["requiresOpenaiAuth"] == true &&
            value.get("account").is_some_and(serde_json::Value::is_null) =>
            Some("检查时桌面尚未登录。请在 ChatGPT 中完成登录。如仍缺少功能，请在「文件」菜单中新建窗口。"),
        Err(error) if error.status == 504 || error.message.to_ascii_lowercase().contains("workspace routing") =>
            Some("启动时账号检查超时或工作区路由不可用，部分功能可能暂时缺失。请检查网络，在 ChatGPT 的「文件」菜单中新建窗口。如需重启，请等任务结束，停止服务，按 ⌘Q 退出 ChatGPT，再启动服务。"),
        // 账号数据及上游错误原文都不能进入 UI。旧版后端不支持此方法也不能误报登出。
        _ => None,
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::desktop::tests::{fixture_installation, native_fixture};

    #[tokio::test]
    async fn workspace_receives_bridge_values_and_masks_inherited_routes() {
        let temp = tempfile::tempdir().unwrap();
        let installation = fixture_installation(temp.path());
        let exe = temp.path().join("Codex Remote 测试");
        native_fixture(&exe).await;
        let session = temp.path().join("有空格的会话");
        let mut command = crate::desktop::desktop_command(&installation, &exe, &session)
            .await
            .unwrap();
        // 模拟将来某次改动给子进程添加其他变量。系统启动不应将其带入桌面。
        command.env("CODEX_HOME", "/test-only");
        let raw = workspace_environment(&command, |_| false).unwrap();
        let env: serde_json::Value = serde_json::from_slice(raw.as_bytes()).unwrap();
        assert_eq!(env.as_object().unwrap().len(), 4);
        assert_eq!(
            env["CODEX_REMOTE_DESKTOP_RUNTIME"],
            session.to_str().unwrap()
        );
        assert_eq!(
            env["CODEX_REMOTE_DESKTOP_BINARY"],
            installation.binary.to_str().unwrap()
        );
        assert_eq!(env["CODEX_REMOTE_INTERNAL_MODE"], "adapter");
        let path = std::path::Path::new(env["CODEX_CLI_PATH"].as_str().unwrap());
        assert!(crate::adapter_snapshot::is_snapshot(path));
        assert!(path.is_file());
        // 用替身模拟主机带有旧变量，不修改并行测试共用的进程环境。
        let raw = workspace_environment(&command, |name| {
            name == "CODEX_REMOTE_PASSWORD" || name == "CODEX_APP_SERVER_FORCE_CLI"
        })
        .unwrap();
        let masked: serde_json::Value = serde_json::from_slice(raw.as_bytes()).unwrap();
        assert_eq!(masked.as_object().unwrap().len(), 6);
        assert_eq!(masked["CODEX_REMOTE_PASSWORD"], "");
        assert_eq!(masked["CODEX_APP_SERVER_FORCE_CLI"], "");
        assert!(masked.get("ELECTRON_RUN_AS_NODE").is_none());
        assert_eq!(masked["CODEX_CLI_PATH"], env["CODEX_CLI_PATH"]);
        command.env_remove("CODEX_CLI_PATH");
        assert!(workspace_environment(&command, |_| false).is_err());
    }

    #[tokio::test]
    async fn preflight_retries_only_unreachable_services_and_finishes_offline() {
        for (results, count) in [([true, false], 1), ([false, true], 2), ([false, false], 2)] {
            let mut attempts = 0;
            wait_for_service(
                || {
                    let result = results[attempts];
                    attempts += 1;
                    std::future::ready(result)
                },
                Duration::ZERO,
            )
            .await;
            assert_eq!(attempts, count);
        }
    }

    #[test]
    fn workspace_never_retries_an_ambiguous_launch() {
        for result in [-1, -2, -3, 0, 1] {
            let error = launch_result(result).unwrap_err();
            assert_ne!(error.code, super::super::DESKTOP_RESTART_REQUIRED);
        }
        assert_eq!(launch_result(123).unwrap(), 123);
    }

    #[tokio::test]
    async fn login_check_is_read_only_and_timeout_does_not_drop_connection() {
        use serde_json::json;
        for (reply, expected) in [
            (
                json!({"result":{"account":{"type":"chatgpt","email":"private-test"}}}),
                None,
            ),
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
                json!({"error":{"code":-32603,"message":"workspace routing discovery timed out private-test"}}),
                Some("工作区路由"),
            ),
            // 模拟本次故障中后端长时间没有响应的情况。
            (serde_json::Value::Null, Some("超时")),
        ] {
            let (rpc, _events, calls, task) =
                crate::rpc::test_support::mock(move |_, _| reply.clone()).await;
            let message = read_login_state(&rpc, Duration::from_millis(500)).await;
            assert_eq!(message.is_some(), expected.is_some());
            if let Some(text) = expected {
                let actual = message.unwrap();
                assert!(actual.contains(text) && !actual.contains("private-test"));
            }
            assert!(rpc.connected());
            let calls = calls.lock().unwrap();
            let business: Vec<_> = calls
                .iter()
                .filter(|m| m["method"] != "initialize" && m["method"] != "initialized")
                .collect();
            assert_eq!(business.len(), 1);
            assert_eq!(business[0]["method"], "account/read");
            assert_eq!(business[0]["params"], json!({"refreshToken":false}));
            rpc.close();
            task.abort();
        }
    }
}
