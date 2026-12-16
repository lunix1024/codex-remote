//! Windows 冷启动前只检查匿名 HTTPS 可达性，不读取账号或修改系统网络配置。

use std::ffi::c_void;
use std::ptr::{null, null_mut};
use std::time::Duration;
use tokio::sync::{oneshot, Semaphore};
use windows_sys::{w, Win32::Networking::WinHttp::*};

const LIMIT: Duration = Duration::from_millis(2500);
const BACKOFF: Duration = Duration::from_millis(800);

/// Windows 登录后系统代理可能尚未就绪。仅首次失败时退避，两次都失败也继续
/// 打开桌面。匿名网站能响应不代表工作区路由或登录成功，由启动后的检查单独判断。
pub(super) async fn wait_for_service() {
    retry(probe, LIMIT, BACKOFF).await;
}

async fn retry<F: std::future::Future<Output = bool>>(
    mut attempt: impl FnMut() -> F,
    limit: Duration,
    backoff: Duration,
) -> bool {
    for round in 0..2 {
        if round == 1 {
            tokio::time::sleep(backoff).await;
        }
        if tokio::time::timeout(limit, attempt())
            .await
            .unwrap_or(false)
        {
            return true;
        }
    }
    false
}

async fn probe() -> bool {
    // WinHTTP 的分阶段超时无法覆盖整个自动代理发现和 DNS 流程。使用独立短线程，
    // 避免卡住 Tokio 工作线程或让运行时在关闭时等待阻塞任务。名额由线程持有，
    // 即使网络组件挂起、用户反复启动服务，整个进程也最多同时留下两次探测。
    static SLOTS: Semaphore = Semaphore::const_new(2);
    let Ok(slot) = SLOTS.try_acquire() else {
        return false;
    };
    let (tx, rx) = oneshot::channel();
    let worker = std::thread::Builder::new().spawn(move || {
        let _slot = slot;
        // 外层超时或被取消会丢弃接收端。同步 WinHTTP 句柄不能由其他线程抢关，
        // 因此进行中的调用按系统超时收尾，阶段之间先检查是否还需要继续。
        let result = head_status(|| tx.is_closed()).is_some_and(reachable);
        let _ = tx.send(result);
    });
    worker.is_ok() && rx.await.unwrap_or(false)
}

fn reachable(status: u32) -> bool {
    // 401、403 和 405 也是目标站对匿名 HEAD 的有效响应。代理认证、超时、
    // 限流及服务端错误允许再试一次，不跟随跳转，也不尝试替用户认证。
    (200..500).contains(&status) && !matches!(status, 407 | 408 | 429)
}

/// 三层句柄只在同一个同步线程内使用。任一步骤失败都按请求、连接、会话逆序关闭。
struct Handle(*mut c_void);

impl Handle {
    fn new(raw: *mut c_void) -> Option<Self> {
        if raw.is_null() {
            return None;
        }
        Some(Self(raw))
    }
}

impl Drop for Handle {
    fn drop(&mut self) {
        // 唯一所有者，且此处没有进行中的同步调用。
        unsafe { WinHttpCloseHandle(self.0) };
    }
}

fn head_status(cancelled: impl Fn() -> bool) -> Option<u32> {
    if cancelled() {
        return None;
    }
    // 所有宽字符串都是以 NUL 结尾的常量。使用系统自动代理和默认的 TLS 证书校验，
    // 不拼接代理地址、不读取浏览器登录态。所有栈上缓冲区均存活到对应同步调用结束。
    unsafe {
        let session = Handle::new(WinHttpOpen(
            w!("Codex-Remote"),
            WINHTTP_ACCESS_TYPE_AUTOMATIC_PROXY,
            null(),
            null(),
            0,
        ))?;
        if WinHttpSetTimeouts(session.0, 1500, 1500, 1500, 1500) == 0 {
            return None;
        }
        let connection = Handle::new(WinHttpConnect(
            session.0,
            w!("chatgpt.com"),
            INTERNET_DEFAULT_HTTPS_PORT,
            0,
        ))?;
        let request = Handle::new(WinHttpOpenRequest(
            connection.0,
            w!("HEAD"),
            w!("/"),
            null(),
            null(),
            null(),
            WINHTTP_FLAG_SECURE,
        ))?;

        // 选项若设置失败，直接放弃该轮探测，不能降级为可能携带凭据的普通请求。
        for (option, value) in [
            (
                WINHTTP_OPTION_DISABLE_FEATURE,
                WINHTTP_DISABLE_AUTHENTICATION
                    | WINHTTP_DISABLE_COOKIES
                    | WINHTTP_DISABLE_REDIRECTS,
            ),
            (
                WINHTTP_OPTION_AUTOLOGON_POLICY,
                WINHTTP_AUTOLOGON_SECURITY_LEVEL_HIGH,
            ),
        ] {
            if WinHttpSetOption(
                request.0,
                option,
                (&raw const value).cast(),
                size_of::<u32>() as u32,
            ) == 0
            {
                return None;
            }
        }
        if cancelled()
            || WinHttpSendRequest(request.0, null(), 0, null(), 0, 0, 0) == 0
            || cancelled()
            || WinHttpReceiveResponse(request.0, null_mut()) == 0
        {
            return None;
        }
        // 只取 DWORD 状态码，不读取、返回或记录任何响应正文及原始头部。
        let mut status = 0u32;
        let mut len = size_of::<u32>() as u32;
        let ok = WinHttpQueryHeaders(
            request.0,
            WINHTTP_QUERY_STATUS_CODE | WINHTTP_QUERY_FLAG_NUMBER,
            null(),
            (&raw mut status).cast(),
            &mut len,
            null_mut(),
        );
        (ok != 0).then_some(status)
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn anonymous_head_can_be_rejected_even_on_a_working_connection() {
        for status in [200, 204, 301, 401, 403, 405] {
            assert!(reachable(status));
        }
        // 代理要求认证时还没有打通到目标站的连接，不能据此判断网络已就绪。
        for status in [0, 100, 407, 408, 429, 500, 503] {
            assert!(!reachable(status));
        }
    }

    #[tokio::test]
    async fn cold_start_retries_only_after_failure_and_returns_even_offline() {
        for (answers, count) in [([true, false], 1), ([false, true], 2), ([false, false], 2)] {
            let mut attempts = 0;
            let result = retry(
                || {
                    let answer = answers[attempts];
                    attempts += 1;
                    std::future::ready(answer)
                },
                LIMIT,
                Duration::ZERO,
            )
            .await;
            assert_eq!(result, answers.contains(&true));
            assert_eq!(attempts, count);
        }
    }

    #[tokio::test]
    async fn both_stuck_attempts_are_cancelled_within_the_startup_budget() {
        // 模拟代理自动发现一直没有返回。外层保险超时防止将来误删单轮截止后挂死测试。
        let mut attempts = 0;
        let result = tokio::time::timeout(
            Duration::from_secs(1),
            retry(
                || {
                    attempts += 1;
                    std::future::pending()
                },
                Duration::from_millis(10),
                Duration::ZERO,
            ),
        )
        .await;
        assert_eq!(result, Ok(false));
        assert_eq!(attempts, 2);
    }

    #[tokio::test]
    #[ignore = "需要实际通过 Windows 系统代理匿名访问 https://chatgpt.com/"]
    async fn winhttp_anonymous_head_reaches_chatgpt() {
        assert!(retry(probe, LIMIT, BACKOFF).await);
    }
}
