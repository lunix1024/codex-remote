//! Dot 与普通代码线程共享远程登录，彼此不共享消息、终端和事件总线。
//! 开关只能由本机偏好设置改变。其他平台保留关闭状态，旧客户端忽略新增能力。
use std::sync::LazyLock;
use tokio::sync::watch;

/// 查看、发送属于同一份权限快照。任何变更都作废原连接，防止旧页面悄悄升级为可写。
#[derive(Default, Clone, Copy, PartialEq)]
pub(crate) struct Access {
    pub(crate) enabled: bool,
    pub(crate) send: bool,
}

static ACCESS: LazyLock<watch::Sender<Access>> =
    LazyLock::new(|| watch::channel(Access::default()).0);

#[cfg(any(windows, target_os = "macos"))]
pub fn set_enabled(enabled: bool) {
    ACCESS.send_if_modified(|value| {
        let before = *value;
        value.enabled = enabled;
        value.send &= enabled;
        *value != before
    });
}

#[cfg(any(windows, target_os = "macos"))]
pub fn set_send_enabled(enabled: bool) {
    ACCESS.send_if_modified(|value| {
        let before = value.send;
        value.send = enabled && value.enabled;
        value.send != before
    });
}

pub(crate) fn preference() -> watch::Receiver<Access> {
    ACCESS.subscribe()
}

#[cfg(any(windows, target_os = "macos"))]
mod host;
#[cfg(any(windows, target_os = "macos"))]
mod outbound;
#[cfg(any(windows, target_os = "macos"))]
mod reflow;
#[cfg(any(windows, target_os = "macos"))]
mod screen;
#[cfg(any(windows, target_os = "macos"))]
mod terminal;
#[cfg(any(windows, target_os = "macos"))]
pub(crate) use host::Host;
