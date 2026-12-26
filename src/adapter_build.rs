//! 仅由 build.rs 与单元测试使用，避免把完整源码嵌入发布版 EXE。
//! 明确列出桥接执行、桌面启动和共享基础模块；新增相关模块时应同步维护此列表。

use sha2::{Digest, Sha256};
use std::io;

pub(crate) const SOURCE_FILES: &[&str] = &[
    "src/adapter.rs",
    "src/adapter_prediction.rs",
    "src/prediction.rs",
    "src/adapter_snapshot.rs",
    "src/desktop.rs",
    "src/desktop/windows.rs",
    "src/desktop/windows_network.rs",
    "src/desktop/macos.rs",
    "src/desktop_macos.m",
    "src/platform.rs",
    "src/error.rs",
    "src/storage.rs",
];

/// 长度分隔每项输入，避免不同文件边界产生相同拼接内容；结果只依赖桥接相关输入。
/// 依赖或共享基础模块变化时保守提示，单独改主机界面、HTTP 接口或应用版本号不触发。
pub(crate) fn fingerprint(
    mut read: impl FnMut(&str) -> io::Result<Vec<u8>>,
    target: &str,
) -> io::Result<String> {
    fn add(hash: &mut Sha256, label: &str, contents: &[u8]) {
        hash.update((label.len() as u64).to_le_bytes());
        hash.update(label.as_bytes());
        hash.update((contents.len() as u64).to_le_bytes());
        hash.update(contents);
    }
    let mut hash = Sha256::new();
    add(&mut hash, "target", target.as_bytes());
    for path in SOURCE_FILES {
        // 仅本机启动机制参与对应平台的指纹。账号提示是主机端只读检查，
        // 改动提示文案不应触发桌面桥接升级。
        if path.starts_with("src/desktop/windows") && !target.contains("-windows-") {
            continue;
        }
        if matches!(*path, "src/desktop_macos.m" | "src/desktop/macos.rs")
            && !target.ends_with("-apple-darwin")
        {
            continue;
        }
        add(&mut hash, path, &read(path)?);
    }
    // 包名称、版本号及说明不改变桥接实现；其他依赖、特性和编译配置仍参与校验。
    let manifest =
        String::from_utf8(read("Cargo.toml")?).map_err(|_| io::ErrorKind::InvalidData)?;
    let mut package = false;
    for line in manifest.lines() {
        let trimmed = line.trim();
        if trimmed.starts_with('[') {
            package = trimmed == "[package]";
        }
        if !package {
            add(&mut hash, "manifest", line.as_bytes());
        }
    }
    let lock = String::from_utf8(read("Cargo.lock")?).map_err(|_| io::ErrorKind::InvalidData)?;
    for block in lock.split("[[package]]").skip(1) {
        if !block
            .lines()
            .any(|line| line.trim() == "name = \"codex-remote\"")
        {
            add(&mut hash, "dependency", block.as_bytes());
        }
    }
    Ok(format!("{:x}", hash.finalize()))
}

#[cfg(test)]
mod tests {
    use super::*;
    use std::collections::HashMap;

    fn files() -> HashMap<String, Vec<u8>> {
        let mut files: HashMap<_, _> = SOURCE_FILES
            .iter()
            .map(|path| (path.to_string(), path.as_bytes().to_vec()))
            .collect();
        files.insert("Cargo.toml".into(), b"[package]\nname = \"codex-remote\"\nversion = \"1.0.0\"\n[dependencies]\ntokio = \"1\"\n".to_vec());
        files.insert("Cargo.lock".into(), b"version = 4\n[[package]]\nname = \"codex-remote\"\nversion = \"1.0.0\"\n[[package]]\nname = \"tokio\"\nversion = \"1.0.0\"\n".to_vec());
        files
    }
    fn calculate(files: &HashMap<String, Vec<u8>>) -> String {
        fingerprint(|path| Ok(files[path].clone()), "x86_64-pc-windows-msvc").unwrap()
    }

    #[test]
    fn host_ui_and_release_version_do_not_change_bridge_fingerprint() {
        let mut files = files();
        let original = calculate(&files);
        for path in [
            "src/server.rs",
            "src/bridge.rs",
            "src/main.rs",
            "src/host_window.rs",
            "src/host_macos.m",
        ] {
            files.insert(path.into(), b"updated host or UI".to_vec());
        }
        for path in ["Cargo.toml", "Cargo.lock"] {
            files.insert(
                path.into(),
                String::from_utf8(files[path].clone())
                    .unwrap()
                    .replacen("1.0.0", "2.0.0", 1)
                    .into_bytes(),
            );
        }
        assert_eq!(calculate(&files), original);
    }

    #[test]
    fn adapter_startup_and_dependency_changes_require_bridge_refresh() {
        let original = calculate(&files());
        for path in [
            "src/adapter.rs",
            "src/adapter_prediction.rs",
            "src/prediction.rs",
            "src/desktop.rs",
            "src/desktop/windows.rs",
            "src/desktop/windows_network.rs",
            "src/platform.rs",
            "Cargo.lock",
        ] {
            let mut changed = files();
            changed
                .get_mut(path)
                .unwrap()
                .extend_from_slice(b"changed bridge implementation or dependencies");
            assert_ne!(
                calculate(&changed),
                original,
                "桥接输入变化应被识别：{path}"
            );
        }
    }
}
