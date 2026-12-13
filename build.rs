//! 编译时生成桥接兼容指纹；网页资源和主机界面变化不会单独要求重启 Codex。

#[path = "src/adapter_build.rs"]
mod adapter_build;

fn main() -> Result<(), Box<dyn std::error::Error>> {
    #[cfg(target_os = "macos")]
    if std::env::var("CARGO_CFG_TARGET_OS").as_deref() == Ok("macos") {
        println!("cargo:rerun-if-changed=src/host_macos.m");
        cc::Build::new()
            .files(["src/desktop_macos.m", "src/host_macos.m"])
            .flag("-fobjc-arc")
            .compile("codex_remote_macos");
        println!("cargo:rustc-link-lib=framework=AppKit");
        println!("cargo:rustc-link-lib=framework=ServiceManagement");
    }
    // 嵌入系统控件主题和 DPI 声明，发布的单文件 EXE 不依赖旁置 manifest。
    println!("cargo:rerun-if-changed=assets/host.manifest");
    println!("cargo:rerun-if-changed=assets/brand/windows.ico");
    println!("cargo:rerun-if-changed=assets/host-icons.LICENSE.txt");
    if std::env::var("CARGO_CFG_TARGET_OS").as_deref() == Ok("windows")
        && std::env::var("CARGO_CFG_TARGET_ENV").as_deref() == Ok("msvc")
    {
        compile_windows_icon()?;
        let manifest = std::path::Path::new(&std::env::var("CARGO_MANIFEST_DIR")?)
            .join("assets/host.manifest");
        println!("cargo:rustc-link-arg-bin=codex-remote=/MANIFEST:EMBED");
        println!(
            "cargo:rustc-link-arg-bin=codex-remote=/MANIFESTINPUT:{}",
            manifest.display()
        );
    }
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

/// 将品牌 ICO 编译进 EXE 的 RT_GROUP_ICON / RT_ICON 资源。
/// 运行时设置窗口图标无法替代此资源：任务栏、资源管理器与快捷方式会直接提取 EXE。
fn compile_windows_icon() -> Result<(), Box<dyn std::error::Error>> {
    use std::{path::PathBuf, process::Command};
    for variable in [
        "RC",
        "WindowsSdkDir",
        "WindowsSdkVerBinPath",
        "ProgramFiles(x86)",
    ] {
        println!("cargo:rerun-if-env-changed={variable}");
    }
    let root = PathBuf::from(std::env::var_os("CARGO_MANIFEST_DIR").ok_or("缺少项目目录")?);
    let out = PathBuf::from(std::env::var_os("OUT_DIR").ok_or("缺少构建输出目录")?);
    let icon = root.join("assets/brand/windows.ico");
    let source = out.join("host-icon.rc");
    let resource = out.join("host-icon.res");
    // rc 文件使用绝对路径和 UTF-8 声明，兼容工作目录变化、路径空格与中文目录。
    let icon_path = icon
        .to_string_lossy()
        .replace('\\', "\\\\")
        .replace('"', "\\\"");
    // 将原始 Lucide / Feather 授权一并嵌入 EXE，单独分发可执行文件时也保留完整声明。
    let notice_path = root
        .join("assets/host-icons.LICENSE.txt")
        .to_string_lossy()
        .replace('\\', "\\\\")
        .replace('"', "\\\"");
    std::fs::write(
        &source,
        format!("#pragma code_page(65001)\nLANGUAGE 0, 0\n1 ICON \"{icon_path}\"\n2 RCDATA \"{notice_path}\"\n"),
    )?;
    let compiler = windows_resource_compiler();
    let status = Command::new(&compiler)
        .arg("/nologo")
        .arg("/fo")
        .arg(&resource)
        .arg(&source)
        .current_dir(&root)
        .status()
        .map_err(|error| {
            format!(
                "无法执行 Windows 资源编译器 {}：{error}",
                compiler.display()
            )
        })?;
    if !status.success() {
        return Err("Windows 品牌图标资源编译失败".into());
    }
    println!(
        "cargo:rustc-link-arg-bin=codex-remote={}",
        resource.display()
    );
    Ok(())
}

/// Cargo 不保证 Windows SDK 的 rc.exe 已加入 PATH；同时支持显式 RC 和常规 SDK 安装。
/// 资源文件与目标 CPU 无关，优先使用宿主可执行的 SDK 工具，无需引入额外构建依赖。
fn windows_resource_compiler() -> std::path::PathBuf {
    use std::path::PathBuf;
    if let Some(compiler) = std::env::var_os("RC") {
        return PathBuf::from(compiler);
    }
    if let Some(bin) = std::env::var_os("WindowsSdkVerBinPath") {
        for suffix in ["x64/rc.exe", "rc.exe", "x86/rc.exe"] {
            let candidate = PathBuf::from(&bin).join(suffix);
            if candidate.is_file() {
                return candidate;
            }
        }
    }
    let mut roots = Vec::new();
    if let Some(sdk) = std::env::var_os("WindowsSdkDir") {
        roots.push(PathBuf::from(sdk).join("bin"));
    }
    if let Some(program_files) = std::env::var_os("ProgramFiles(x86)") {
        roots.push(PathBuf::from(program_files).join("Windows Kits/10/bin"));
    }
    for root in roots {
        let Ok(entries) = std::fs::read_dir(root) else {
            continue;
        };
        let mut versions: Vec<_> = entries.flatten().map(|entry| entry.path()).collect();
        versions.sort_by_key(|path| {
            path.file_name()
                .unwrap_or_default()
                .to_string_lossy()
                .split('.')
                .map(|part| part.parse::<u32>().unwrap_or(0))
                .collect::<Vec<_>>()
        });
        for directory in versions.into_iter().rev() {
            for suffix in ["x64/rc.exe", "x86/rc.exe", "arm64/rc.exe"] {
                let candidate = directory.join(suffix);
                if candidate.is_file() {
                    return candidate;
                }
            }
        }
    }
    PathBuf::from("rc.exe")
}
