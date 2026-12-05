//! 编译时生成桥接兼容指纹；网页资源和主机界面变化不会单独要求重启 Codex。

#[path = "src/adapter_build.rs"]
mod adapter_build;

fn main() -> Result<(), Box<dyn std::error::Error>> {
    for path in adapter_build::SOURCE_FILES.iter().copied().chain([
        "Cargo.toml",
        "Cargo.lock",
        "src/adapter_build.rs",
    ]) {
        println!("cargo:rerun-if-changed={path}");
    }
    let fingerprint =
        adapter_build::fingerprint(|path| std::fs::read(path), &std::env::var("TARGET")?)?;
    println!("cargo:rustc-env=CODEX_REMOTE_ADAPTER_FINGERPRINT={fingerprint}");
    Ok(())
}
