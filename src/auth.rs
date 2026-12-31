use crate::{
    error::{AppError, Result},
    storage::now_ms,
};
use base64::{engine::general_purpose::URL_SAFE_NO_PAD, Engine};
use rand::{rngs::OsRng, RngCore};
use scrypt::{scrypt, Params};
use serde_json::Value;
use sha2::{Digest, Sha256};
use std::{collections::HashMap, path::Path, sync::Arc};
use subtle::ConstantTimeEq;
use tokio::{
    fs,
    io::AsyncWriteExt,
    sync::Mutex,
    time::{Duration, Instant},
};

const EXPIRES_MS: u64 = 12 * 60 * 60 * 1000;
// 初次打开和网页正文票据均为 10 分钟。已打开标签页可在半小时内凭独立的续期凭据换新。
const PREVIEW_TTL: Duration = Duration::from_secs(10 * 60);
const REFRESH_TTL: Duration = Duration::from_secs(30 * 60);
const COOKIE: &str = "codex_remote_session";
struct Failure {
    count: usize,
    until: u64,
}
#[derive(Default)]
struct State {
    sessions: HashMap<String, u64>,
    failures: HashMap<String, Failure>,
    // 浏览器只拿到一次性票据，不会得到 App 的会话令牌。两类令牌独立索引，
    // 注销和兑现共用同一把锁，避免注销后仍能用尚未打开的链接读取文件。
    previews: HashMap<String, Preview>,
}

struct Preview {
    owner: String,
    expires: Instant,
    // 正文票据和续期凭据分开，只允许当前这一张正文票据使用一次。
    access: Option<(String, Instant)>,
    bytes: axum::body::Bytes,
}

/// 服务只保留口令的 scrypt 派生值。Cookie 使用独立随机令牌，并仅在内存中保存其哈希；
/// 每次未配置口令的启动都会生成新值，固定配置则按原文使用，Cookie 始终不跨进程复用。
pub struct Auth {
    salt: [u8; 16],
    expected: [u8; 32],
    state: Mutex<State>,
}

fn random_token(bytes: usize) -> String {
    let mut buffer = vec![0u8; bytes];
    OsRng.fill_bytes(&mut buffer);
    URL_SAFE_NO_PAD.encode(buffer)
}
fn token_hash(token: &str) -> String {
    format!("{:x}", Sha256::digest(token.as_bytes()))
}
fn read_token(cookie: &str) -> Option<&str> {
    cookie
        .split(';')
        .find_map(|part| part.trim().strip_prefix("codex_remote_session="))
        .filter(|value| {
            value.len() == 43
                && value
                    .bytes()
                    .all(|byte| byte.is_ascii_alphanumeric() || byte == b'_' || byte == b'-')
        })
}
fn derive(password: &str, salt: &[u8; 16]) -> Result<[u8; 32]> {
    let mut output = [0; 32];
    let params =
        Params::new(14, 8, 1, output.len()).map_err(|_| AppError::internal("口令校验参数无效"))?;
    scrypt(password.as_bytes(), salt, &params, &mut output)
        .map_err(|_| AppError::internal("无法校验访问口令"))?;
    Ok(output)
}

/// 启动入口可在打开桌面前先校验配置。长度按 UTF-16 计算，与手机 App 及登录上限一致；
/// 空格属于口令原文，不能 trim 后悄悄改变用户指定的认证信息。
pub fn validate_password(password: &str) -> Result<()> {
    if !(12..=512).contains(&password.encode_utf16().count()) {
        return Err(AppError::new(
            400,
            "访问口令必须为 12 至 512 个字符，请检查固定口令配置。",
        ));
    }
    Ok(())
}

/// 当前口令始终写入 access.txt，包括固定配置。先写同目录的唯一临时文件并同步，
/// 再原子替换目标，读者只会看到完整旧值或完整新值；旧文件内容从不作为认证输入。
async fn save_password(runtime: &Path, password: &str) -> Result<()> {
    fs::create_dir_all(runtime).await?;
    let temporary = runtime.join(format!(".access-{}.tmp", uuid::Uuid::new_v4()));
    let result: Result<()> = async {
        let mut options = fs::OpenOptions::new();
        options.write(true).create_new(true);
        #[cfg(unix)]
        options.mode(0o600);
        let mut file = options.open(&temporary).await?;
        #[cfg(windows)]
        {
            // 此平台方法底层使用 SetFileSecurityW，也适用于文件。仅为本次新建的空
            // 文件设置当前用户和 SYSTEM 权限，确认成功之后才写口令，不改变运行目录 ACL。
            crate::platform::private_directory(&temporary)?;
        }
        file.write_all(format!("{password}\n").as_bytes()).await?;
        file.sync_all().await?;
        drop(file);
        fs::rename(&temporary, runtime.join("access.txt")).await?;
        Ok(())
    }
    .await;
    if result.is_err() {
        let _ = fs::remove_file(&temporary).await;
        return Err(AppError::internal(
            "无法保存当前访问口令，请检查运行目录权限",
        ));
    }
    Ok(())
}

impl Auth {
    pub async fn open(runtime: &Path, configured: Option<String>) -> Result<Arc<Self>> {
        // 保持不需要明文的调用方接口；临时返回的口令立即丢弃，Auth 内部只存派生值。
        Ok(Self::open_with_password(runtime, configured).await?.0)
    }

    /// 明文只返回给本次启动流程构造手机连接链接，不放入 Auth 或登录会话状态。
    /// configured 的 Some(空字符串) 也是明确配置错误，不能被解释成随机口令模式。
    pub async fn open_with_password(
        runtime: &Path,
        configured: Option<String>,
    ) -> Result<(Arc<Self>, String)> {
        let password = configured.unwrap_or_else(|| random_token(18));
        // 必须在任何落盘之前校验，保证无效固定配置不会覆盖上一份可找回的口令文件。
        validate_password(&password)?;
        let mut salt = [0; 16];
        OsRng.fill_bytes(&mut salt);
        let (expected, password) = tokio::task::spawn_blocking(move || -> Result<_> {
            let expected = derive(&password, &salt)?;
            Ok((expected, password))
        })
        .await
        .map_err(|_| AppError::internal("无法初始化口令校验"))??;
        save_password(runtime, &password).await?;
        Ok((
            Arc::new(Self {
                salt,
                expected,
                state: Mutex::new(State::default()),
            }),
            password,
        ))
    }

    pub async fn authenticated(&self, cookie: &str) -> bool {
        let Some(token) = read_token(cookie) else {
            return false;
        };
        let hash = token_hash(token);
        let now = now_ms();
        let mut state = self.state.lock().await;
        if state
            .sessions
            .get(&hash)
            .is_some_and(|expiry| *expiry >= now)
        {
            return true;
        }
        state.sessions.remove(&hash);
        false
    }

    pub async fn login(&self, ip: &str, password: Value, secure: bool) -> Result<String> {
        // 同一校验锁保护检查与失败计数，避免大量并发请求同时越过十次限制。
        // scrypt 放到阻塞任务池，等待期间不阻塞 Tokio 的事件线程。
        let mut state = self.state.lock().await;
        let now = now_ms();
        state.failures.retain(|_, failure| failure.until > now);
        if state
            .failures
            .get(ip)
            .is_some_and(|failure| failure.count >= 10)
        {
            return Err(AppError::new(429, "尝试次数过多，请十分钟后再试"));
        }
        let valid = if let Some(password) = password
            .as_str()
            .filter(|value| value.encode_utf16().count() <= 512)
        {
            let password = password.to_owned();
            let salt = self.salt;
            let actual = tokio::task::spawn_blocking(move || derive(&password, &salt))
                .await
                .map_err(|_| AppError::internal("无法校验访问口令"))??;
            bool::from(self.expected.ct_eq(&actual))
        } else {
            false
        };
        if !valid {
            let count = state
                .failures
                .get(ip)
                .map_or(1, |failure| failure.count + 1);
            state.failures.insert(
                ip.to_owned(),
                Failure {
                    count,
                    until: now + 600_000,
                },
            );
            return Err(AppError::new(401, "访问口令不正确"));
        }
        state.failures.remove(ip);
        state.sessions.retain(|_, expiry| *expiry >= now);
        let token = random_token(32);
        state
            .sessions
            .insert(token_hash(&token), now_ms() + EXPIRES_MS);
        Ok(format!(
            "{COOKIE}={token}; HttpOnly; SameSite=Strict; Path=/; Max-Age=43200{}",
            if secure { "; Secure" } else { "" }
        ))
    }

    /// 只缓存点击时读取的快照，浏览器不能改传路径，也不会读到后来替换的文件。
    pub(crate) async fn issue_preview(&self, cookie: &str, bytes: Vec<u8>) -> Result<String> {
        let mut state = self.state.lock().await;
        let owner = read_token(cookie)
            .map(token_hash)
            .filter(|id| {
                state
                    .sessions
                    .get(id)
                    .is_some_and(|expiry| *expiry >= now_ms())
            })
            .ok_or_else(|| AppError::new(401, "登录已失效，请重新登录。"))?;
        let now = Instant::now();
        state.previews.retain(|_, item| item.expires > now);
        // 即使反复点开大文件也不无限保留快照。优先淘汰最早到期的预览。
        while state.previews.len() >= 32
            || state
                .previews
                .values()
                .map(|item| item.bytes.len())
                .sum::<usize>()
                + bytes.len()
                > 64 * 1024 * 1024
        {
            let Some(oldest) = state
                .previews
                .iter()
                .min_by_key(|(_, item)| item.expires)
                .map(|(key, _)| key.clone())
            else {
                return Err(AppError::new(413, "网页过大。"));
            };
            state.previews.remove(&oldest);
        }
        let token = random_token(32);
        state.previews.insert(
            token_hash(&token),
            Preview {
                owner,
                expires: now + PREVIEW_TTL,
                access: None,
                bytes: bytes.into(),
            },
        );
        Ok(token)
    }

    /// 初次打开和浏览器刷新共用原子轮换。旧链接、旧续期凭据和未用的旧正文票据同时失效。
    /// 整个过程只移动快照的引用，不保存登录 Cookie，也不根据浏览器参数重新读磁盘。
    pub(crate) async fn refresh_preview(&self, token: &str) -> Option<(String, String)> {
        let mut state = self.state.lock().await;
        let mut item = state.previews.remove(&token_hash(token))?;
        let now = Instant::now();
        if item.expires <= now || *state.sessions.get(&item.owner)? < now_ms() {
            return None;
        }
        let access = random_token(32);
        let refresh = random_token(32);
        item.access = Some((token_hash(&access), now + PREVIEW_TTL));
        item.expires = now + REFRESH_TTL;
        state.previews.insert(token_hash(&refresh), item);
        Some((access, refresh))
    }

    pub(crate) async fn take_preview(&self, token: &str) -> Option<axum::body::Bytes> {
        let mut state = self.state.lock().await;
        let State {
            sessions, previews, ..
        } = &mut *state;
        let key = token_hash(token);
        let item = previews
            .values_mut()
            .find(|item| item.access.as_ref().is_some_and(|(k, _)| k == &key))?;
        let (_, expires) = item.access.take()?;
        let now = Instant::now();
        (expires > now && item.expires > now && *sessions.get(&item.owner)? >= now_ms())
            .then(|| item.bytes.clone())
    }

    pub(crate) async fn expire_previews(&self) {
        let mut state = self.state.lock().await;
        let State {
            sessions, previews, ..
        } = &mut *state;
        let now = Instant::now();
        previews.retain(|_, item| {
            item.expires > now
                && sessions
                    .get(&item.owner)
                    .is_some_and(|expiry| *expiry >= now_ms())
        });
    }

    pub async fn logout(&self, cookie: &str) -> String {
        if let Some(token) = read_token(cookie) {
            let owner = token_hash(token);
            let mut state = self.state.lock().await;
            state.sessions.remove(&owner);
            state.previews.retain(|_, preview| preview.owner != owner);
        }
        format!("{COOKIE}=; HttpOnly; SameSite=Strict; Path=/; Max-Age=0")
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use serde_json::json;
    const PASSWORD: &str = "only-for-local-unit-tests-2026";

    #[tokio::test]
    async fn preview_expiry_and_refresh_are_independent() {
        let directory = tempfile::tempdir().unwrap();
        let auth = Auth::open(directory.path(), Some(PASSWORD.into()))
            .await
            .unwrap();
        let cookie = auth.login("local", json!(PASSWORD), false).await.unwrap();
        let initial = auth.issue_preview(&cookie, b"html".to_vec()).await.unwrap();
        assert_eq!(PREVIEW_TTL.as_secs(), 600);
        let (access, refresh) = auth.refresh_preview(&initial).await.unwrap();
        // 直接移动到期点，无需让测试真实等待十分钟。
        auth.state
            .lock()
            .await
            .previews
            .get_mut(&token_hash(&refresh))
            .unwrap()
            .access
            .as_mut()
            .unwrap()
            .1 = Instant::now();
        assert!(auth.take_preview(&access).await.is_none());
        let (access, next) = auth.refresh_preview(&refresh).await.unwrap();
        assert_eq!(&auth.take_preview(&access).await.unwrap()[..], b"html");
        auth.state
            .lock()
            .await
            .previews
            .get_mut(&token_hash(&next))
            .unwrap()
            .expires = Instant::now();
        assert!(auth.refresh_preview(&next).await.is_none());
    }

    #[cfg(windows)]
    #[tokio::test]
    async fn long_windows_runtime_keeps_password_file_private() {
        use std::os::windows::ffi::OsStrExt;
        use std::ptr::null_mut;
        use windows_sys::Win32::Foundation::{LocalFree, ERROR_SUCCESS, MAX_PATH};
        use windows_sys::Win32::Security::Authorization::{GetNamedSecurityInfoW, SE_FILE_OBJECT};
        use windows_sys::Win32::Security::{
            GetSecurityDescriptorControl, DACL_SECURITY_INFORMATION, SE_DACL_PROTECTED,
        };

        // 普通临时目录下，将含中文和空格的目录补到恰好 MAX_PATH 个 UTF-16 单元；
        // 若临时根本身已很长，仍创建独立子目录。口令临时文件会进一步超过这一边界。
        let root = tempfile::tempdir().unwrap();
        let base = root.path().join("测试用户 甲");
        let base_len = base.as_os_str().encode_wide().count() + 1; // 包含下一层的分隔符。
        let runtime = base.join("文".repeat((MAX_PATH as usize).saturating_sub(base_len).max(1)));
        fs::create_dir_all(&runtime).await.unwrap();
        crate::platform::private_directory(&runtime).unwrap();
        save_password(&runtime, PASSWORD).await.unwrap();
        let file = runtime.join("access.txt");
        assert_eq!(fs::read_to_string(&file).await.unwrap().trim(), PASSWORD);

        // 通过独立的扩展路径读取最终 DACL。即使跳过设置权限也能写入文件，故需同时
        // 断言目录和原子替换后的文件均关闭权限继承，并且只含两条显式授权。
        for path in [runtime, file] {
            let path = crate::platform::wide(std::fs::canonicalize(path).unwrap());
            let (mut acl, mut descriptor) = (null_mut(), null_mut());
            let (mut control, mut revision) = (0, 0);
            unsafe {
                let status = GetNamedSecurityInfoW(
                    path.as_ptr(),
                    SE_FILE_OBJECT,
                    DACL_SECURITY_INFORMATION,
                    null_mut(),
                    null_mut(),
                    &mut acl,
                    null_mut(),
                    &mut descriptor,
                );
                assert_eq!(status, ERROR_SUCCESS);
                // acl 指向系统分配的 descriptor 内部，读取后只释放描述符本身。
                let count = acl.as_ref().map(|list| list.AceCount);
                let ok = GetSecurityDescriptorControl(descriptor, &mut control, &mut revision);
                LocalFree(descriptor);
                assert_ne!(ok, 0);
                assert_ne!(control & SE_DACL_PROTECTED, 0);
                assert_eq!(count, Some(2));
            }
        }
    }

    #[tokio::test]
    async fn login_cookie_flags_and_logout_are_enforced() {
        let directory = tempfile::tempdir().unwrap();
        let auth = Auth::open(directory.path(), Some(PASSWORD.into()))
            .await
            .unwrap();
        assert!(!auth.authenticated("").await);
        assert!(!auth.authenticated("codex_remote_session=forged").await);
        assert_eq!(
            auth.login("127.0.0.1", json!("wrong-password"), false)
                .await
                .unwrap_err()
                .status,
            401
        );
        let cookie = auth
            .login("127.0.0.1", json!(PASSWORD), true)
            .await
            .unwrap();
        for flag in [
            "HttpOnly",
            "SameSite=Strict",
            "Path=/",
            "Max-Age=43200",
            "; Secure",
        ] {
            assert!(cookie.contains(flag));
        }
        assert!(!cookie.contains(PASSWORD));
        assert!(auth.authenticated(&cookie).await);
        assert!(auth.logout(&cookie).await.contains("Max-Age=0"));
        assert!(!auth.authenticated(&cookie).await);
    }

    #[tokio::test]
    async fn invalid_configured_password_never_overwrites_previous_file() {
        let directory = tempfile::tempdir().unwrap();
        let path = directory.path().join("access.txt");
        let previous = "previous-password-must-remain\n";
        fs::write(&path, previous).await.unwrap();
        for value in [
            String::new(),
            "short".into(),
            "a".repeat(513),
            "😀".repeat(257),
        ] {
            let error = Auth::open(directory.path(), Some(value))
                .await
                .err()
                .unwrap();
            assert_eq!(error.status, 400);
            assert_eq!(fs::read_to_string(&path).await.unwrap(), previous);
        }
        assert_eq!(std::fs::read_dir(directory.path()).unwrap().count(), 1);
    }

    #[tokio::test]
    async fn random_password_changes_on_every_start_and_old_password_is_rejected() {
        let directory = tempfile::tempdir().unwrap();
        let (first, password) = Auth::open_with_password(directory.path(), None)
            .await
            .unwrap();
        let path = directory.path().join("access.txt");
        assert_eq!(
            fs::read_to_string(&path).await.unwrap(),
            format!("{password}\n")
        );
        let cookie = first
            .login("127.0.0.1", json!(password), false)
            .await
            .unwrap();
        assert!(!cookie.contains("; Secure"));
        let (second, changed) = Auth::open_with_password(directory.path(), None)
            .await
            .unwrap();
        assert_ne!(password, changed);
        assert_eq!(
            fs::read_to_string(&path).await.unwrap(),
            format!("{changed}\n")
        );
        assert!(!second.authenticated(&cookie).await);
        assert_eq!(
            second
                .login("127.0.0.1", json!(password), false)
                .await
                .unwrap_err()
                .status,
            401
        );
        assert!(second
            .login("127.0.0.1", json!(changed), false)
            .await
            .is_ok());
        assert_eq!(std::fs::read_dir(directory.path()).unwrap().count(), 1);
    }

    #[tokio::test]
    async fn fixed_password_is_saved_verbatim_and_stays_stable_while_cookie_expires() {
        let directory = tempfile::tempdir().unwrap();
        let fixed = "  fixed-password-with-spaces  ";
        let (first, returned) = Auth::open_with_password(directory.path(), Some(fixed.into()))
            .await
            .unwrap();
        assert_eq!(returned, fixed);
        let cookie = first.login("127.0.0.1", json!(fixed), false).await.unwrap();
        let (second, returned) = Auth::open_with_password(directory.path(), Some(fixed.into()))
            .await
            .unwrap();
        assert_eq!(returned, fixed);
        assert_eq!(
            fs::read_to_string(directory.path().join("access.txt"))
                .await
                .unwrap(),
            format!("{fixed}\n")
        );
        assert!(!second.authenticated(&cookie).await);
        assert!(second.login("127.0.0.1", json!(fixed), false).await.is_ok());
        assert_eq!(
            second
                .login("127.0.0.1", json!(fixed.trim()), false)
                .await
                .unwrap_err()
                .status,
            401
        );
    }

    #[tokio::test]
    async fn invalid_old_file_is_replaced_without_reading_or_reusing_it() {
        let directory = tempfile::tempdir().unwrap();
        let path = directory.path().join("access.txt");
        fs::write(&path, [0xff, 0xfe, 0x00, 0x80]).await.unwrap();
        let (auth, password) = Auth::open_with_password(directory.path(), None)
            .await
            .unwrap();
        validate_password(&password).unwrap();
        assert_eq!(
            fs::read_to_string(&path).await.unwrap(),
            format!("{password}\n")
        );
        assert!(auth
            .login("127.0.0.1", json!(password), false)
            .await
            .is_ok());
    }

    #[test]
    fn password_length_uses_utf16_and_accepts_exact_boundaries() {
        assert!(validate_password(&"a".repeat(12)).is_ok());
        assert!(validate_password(&"a".repeat(512)).is_ok());
        assert!(validate_password(&"😀".repeat(256)).is_ok());
        assert!(validate_password(&"😀".repeat(257)).is_err());
    }

    #[tokio::test]
    async fn invalid_attempts_are_rate_limited_per_ip_and_expired_sessions_are_rejected() {
        let directory = tempfile::tempdir().unwrap();
        let auth = Auth::open(directory.path(), Some(PASSWORD.into()))
            .await
            .unwrap();
        // 非字符串同样属于无效口令，能够快速验证限流边界而无需重复执行耗时哈希。
        for _ in 0..10 {
            assert_eq!(
                auth.login("bad-ip", Value::Null, false)
                    .await
                    .unwrap_err()
                    .status,
                401
            );
        }
        assert_eq!(
            auth.login("bad-ip", json!(PASSWORD), false)
                .await
                .unwrap_err()
                .status,
            429
        );
        let cookie = auth
            .login("other-ip", json!(PASSWORD), false)
            .await
            .unwrap();
        let hash = token_hash(read_token(&cookie).unwrap());
        auth.state.lock().await.sessions.insert(hash, 0);
        assert!(!auth.authenticated(&cookie).await);
    }
}
