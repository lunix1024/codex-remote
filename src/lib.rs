pub mod adapter;
#[cfg(test)]
mod adapter_build;
mod adapter_snapshot;
pub mod attachments;
pub mod auth;
pub mod bridge;
pub mod catalog;
pub mod codex_info;
pub mod connection_qr;
pub mod desktop;
mod desktop_process;
mod dot;
#[cfg(any(windows, target_os = "macos"))]
pub use dot::{set_enabled as set_dot_enabled, set_send_enabled as set_dot_send_enabled};
pub mod error;
pub mod image_preview;
pub mod platform;
mod project_directories;
mod project_roots;
mod recovery;
pub mod rpc;
pub use recovery::{enabled as recovery_enabled, set_enabled as set_recovery_enabled};
pub mod server;
pub mod session_settings;
pub mod storage;
pub mod timeline;
pub mod uploads;
