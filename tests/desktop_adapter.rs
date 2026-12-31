//! 使用桌面内置后端和空 CODEX_HOME 验证修复后的本地共享启动流程。
//! 只使用测试生成的数据，不读取个人账号和会话，也不发送模型请求或关闭现有桌面。

use codex_remote::{bridge::Bridge, desktop, rpc::Rpc, storage};
use serde_json::{json, Value};
use std::{
    path::{Path, PathBuf},
    process::Stdio,
    time::Duration,
};
use tokio::io::{AsyncBufReadExt, AsyncReadExt, AsyncWriteExt, BufReader};
use tokio::process::{Child, Command};

/// 每个适配器保留独立标准输入；测试结束时先关闭输入，再回收自己创建的进程。
async fn start_adapter(
    installation: &desktop::DesktopInstallation,
    runtime: &Path,
    home: &Path,
    args: &[&str],
) -> Child {
    let exe = Path::new(env!("CARGO_BIN_EXE_codex-remote"));
    let desktop_command = desktop::desktop_command(installation, exe, runtime)
        .await
        .unwrap();
    let adapter = desktop_command
        .as_std()
        .get_envs()
        .find_map(|(key, value)| (key == "CODEX_CLI_PATH").then_some(value).flatten())
        .unwrap();
    let mut command = Command::new(adapter);
    // 使用正式桌面启动器生成的路由环境，避免测试自行复制环境变量而掩盖调用端回归。
    for (key, value) in desktop_command.as_std().get_envs() {
        match value {
            Some(value) => {
                command.env(key, value);
            }
            None => {
                command.env_remove(key);
            }
        }
    }
    command
        .args(args)
        .env("CODEX_HOME", home)
        // 调用者可能在桌面会话内运行测试，不能让独立后端复用个人 SQLite 目录或会话标识。
        .env_remove("CODEX_SQLITE_HOME")
        .env_remove("CODEX_SESSION_ID")
        .env_remove("CODEX_APP_TOOLS_PIPE_PATH")
        .env_remove("CODEX_THREAD_ID")
        .stdin(Stdio::piped())
        .stdout(Stdio::piped())
        .stderr(Stdio::piped())
        .kill_on_drop(true);
    #[cfg(windows)]
    command.creation_flags(windows_sys::Win32::System::Threading::CREATE_NO_WINDOW);
    command.spawn().unwrap()
}

/// 初始化请求经过真正的适配器、WebSocket 和桌面后端，不使用模拟的成功结果。
async fn initialize(child: &mut Child, name: &str) -> std::result::Result<(), String> {
    let request = json!({"id":1,"method":"initialize","params":{"clientInfo":{"name":name,"version":"0.0.0"}}});
    child
        .stdin
        .as_mut()
        .unwrap()
        .write_all(format!("{request}\n").as_bytes())
        .await
        .map_err(|error| error.to_string())?;
    let mut output = BufReader::new(child.stdout.as_mut().unwrap());
    let mut line = String::new();
    let length = tokio::time::timeout(Duration::from_secs(15), output.read_line(&mut line))
        .await
        .map_err(|_| "等待桌面后端初始化超时".to_owned())?
        .map_err(|error| error.to_string())?;
    if length == 0 {
        let mut error = String::new();
        let _ = tokio::time::timeout(
            Duration::from_secs(3),
            child.stderr.as_mut().unwrap().read_to_string(&mut error),
        )
        .await;
        return Err(error);
    }
    let response: Value = serde_json::from_str(&line).map_err(|error| error.to_string())?;
    if response["id"] != 1 || response.get("result").is_none() {
        return Err("桌面后端没有完成初始化".to_owned());
    }
    child
        .stdin
        .as_mut()
        .unwrap()
        .write_all(b"{\"method\":\"initialized\"}\n")
        .await
        .map_err(|error| error.to_string())?;
    Ok(())
}

async fn stop_adapter(child: &mut Child) {
    drop(child.stdin.take());
    if tokio::time::timeout(Duration::from_secs(5), child.wait())
        .await
        .is_err()
    {
        let _ = child.kill().await;
    }
}

/// 使用真实内置后端验证 Fast 和新增思考强度的协议兼容性。只在临时用户目录
/// 创建空白会话，不发起 turn/start，不依赖登录账号，也不把模型目录写到磁盘。
#[tokio::test]
#[ignore = "需要支持 Fast 的 Codex App；仅新建并修改隔离空会话"]
async fn desktop_preserves_fast_and_effort_before_first_turn() {
    let installation = desktop::check().await.unwrap();
    let root = tempfile::tempdir().unwrap();
    let home = root.path().join(".codex");
    let runtime = root.path().join("runtime");
    tokio::fs::create_dir(&home).await.unwrap();
    tokio::fs::create_dir(&runtime).await.unwrap();
    let mut local = start_adapter(&installation, &runtime, &home, &["app-server"]).await;
    initialize(&mut local, "adapter_session_settings_regression")
        .await
        .unwrap();
    let record = desktop::load_attached(&runtime.join("connection.json"))
        .await
        .unwrap();
    let rpc = Rpc::new(record.url, record.token);
    rpc.connect().await.unwrap();
    let bridge = Bridge::new(rpc.clone());
    let options = bridge.session_options().await.unwrap();
    let models = options["models"].as_array().unwrap();
    let model = models
        .iter()
        .filter(|model| model["supportsFast"] == true)
        .max_by_key(|model| model["efforts"].as_array().map_or(0, Vec::len))
        .expect("当前桌面离线模型目录没有支持 Fast 的模型");
    let efforts: Vec<_> = model["efforts"]
        .as_array()
        .unwrap()
        .iter()
        .filter_map(|item| item["reasoningEffort"].as_str())
        .collect();
    eprintln!(
        "可用模型数={}，测试模型支持的档位={efforts:?}",
        models.len()
    );
    let initial = efforts.first().unwrap();
    let created = bridge
        .create_with_settings(
            None,
            json!({"model":model["id"],"fastMode":true,"effort":initial}),
        )
        .await
        .unwrap();
    let thread = &created["thread"];
    let id = thread["id"].as_str().unwrap();
    assert_eq!(thread["settings"]["fastMode"], true);
    assert_eq!(thread["settings"]["effort"], *initial);
    // 目录因版本和模型而异。逐档提交实测支持的值，并验证更换强度不重置速度。
    for level in efforts.iter().skip(1) {
        let result = bridge
            .update_settings(id, json!({"effort":level}))
            .await
            .unwrap();
        assert_eq!(result["settings"]["effort"], *level);
        assert_eq!(result["settings"]["fastMode"], true);
    }
    for enabled in [false, true] {
        let result = bridge
            .update_settings(id, json!({"fastMode":enabled}))
            .await
            .unwrap();
        assert_eq!(result["settings"]["fastMode"], enabled);
        assert_eq!(result["settings"]["effort"], *efforts.last().unwrap());
    }
    rpc.close();
    stop_adapter(&mut local).await;
}

/// 手机侧新建空会话后，从第二条连接模拟桌面读取。两端只共用隔离的后端，
/// 不带登录态，也不调用 turn/start。若回退到进程目录，桌面将无法识别无项目会话。
#[tokio::test]
#[ignore = "需要已安装的 Codex App；仅在临时目录创建空白会话"]
async fn desktop_reads_mobile_projectless_workspace() {
    let root = tempfile::tempdir().unwrap();
    check_projectless_workspace(root.path(), root.path()).await;
}

/// 只拉长模拟用户目录，桥接、监听锁和令牌留在短路径下。这样能单独验证真实
/// app-server 是否接受长 cwd，避免将主机启动失败误判成会话目录不兼容。
#[cfg(windows)]
#[tokio::test]
#[ignore = "需要已安装的 Codex App；使用独立临时用户目录，不发送消息"]
async fn desktop_reads_mobile_projectless_workspace_windows_long_path() {
    use std::os::windows::ffi::OsStrExt;

    let root = tempfile::tempdir().unwrap();
    let mut profile = root.path().join("测试用户 甲").join("OneDrive - 示例组织");
    // 日期和随机短名合计再增加 47 个字符；每一段都必须短于单个目录名限制。
    while profile.as_os_str().encode_wide().count() < 218 {
        profile.push("工作目录");
    }
    let cwd = check_projectless_workspace(root.path(), &profile).await;
    assert!(cwd.as_os_str().encode_wide().count() > 260);
}

async fn check_projectless_workspace(root: &Path, profile: &Path) -> PathBuf {
    let installation = desktop::check().await.unwrap();
    let home = profile.join(".codex");
    let runtime = root.join("runtime");
    tokio::fs::create_dir_all(&home).await.unwrap();
    tokio::fs::create_dir(&runtime).await.unwrap();
    let mut local = start_adapter(&installation, &runtime, &home, &["app-server"]).await;
    initialize(&mut local, "adapter_projectless_regression")
        .await
        .unwrap();
    let record = desktop::load_attached(&runtime.join("connection.json"))
        .await
        .unwrap();
    let mobile = Rpc::new(record.url.clone(), record.token.clone());
    let desktop = Rpc::new(record.url, record.token);
    mobile.connect().await.unwrap();
    desktop.connect().await.unwrap();
    let bridge = Bridge::new(mobile.clone());
    let created = bridge.create(None).await.unwrap();
    let thread = &created["thread"];
    let detail = desktop
        .call(
            "thread/read",
            json!({"threadId":thread["id"],"includeTurns":false}),
        )
        .await;
    desktop.close();
    mobile.close();
    stop_adapter(&mut local).await;
    let detail = detail.unwrap();
    assert!(detail["thread"]["projectId"].is_null());
    assert_eq!(detail["thread"]["cwd"], thread["cwd"]);
    let cwd = Path::new(thread["cwd"].as_str().unwrap());
    assert!(cwd.is_dir());
    let workspace_root = cwd.ancestors().nth(2).unwrap();
    assert_eq!(
        workspace_root.canonicalize().unwrap(),
        profile.join("Documents/Codex").canonicalize().unwrap()
    );
    // 桌面靠大小写敏感的路径规则识别未写入私有标记的会话，Windows 路径相等并不足够。
    assert!(workspace_root.ends_with("Documents/Codex"));
    let slug = cwd.file_name().unwrap().to_str().unwrap();
    let suffix = slug.strip_prefix("remote-").unwrap();
    assert_eq!(suffix.len(), 12);
    assert!(suffix
        .bytes()
        .all(|b| b.is_ascii_hexdigit() && !b.is_ascii_uppercase()));
    cwd.to_owned()
}

/// 在隔离目录预置一段已结束的本地历史，模拟桌面重启后首次从手机打开。
/// 测试只读取详情、核对订阅和加载快照，不调用 turn/start，也不复制登录态。
#[tokio::test]
#[ignore = "需要已安装的 Codex App；仅恢复测试生成的历史"]
async fn mobile_resumes_isolated_desktop_history() {
    let installation = desktop::check().await.unwrap();
    let root = tempfile::tempdir().unwrap();
    let home = root.path().join("home");
    let runtime = root.path().join("runtime");
    let sessions = home.join("sessions/2026/01/01");
    tokio::fs::create_dir_all(&sessions).await.unwrap();
    tokio::fs::create_dir(&runtime).await.unwrap();
    let id = uuid::Uuid::new_v4().to_string();
    let timestamp = "2026-01-01T00:00:00.000Z";
    let meta = json!({"timestamp":timestamp,"type":"session_meta","payload":{
        "id":id,"timestamp":timestamp,"cwd":root.path(),"originator":"codex_cli_rs",
        "cli_version":"0.100.0","source":"cli","model_provider":"openai"
    }});
    let user = json!({"timestamp":timestamp,"type":"event_msg","payload":{
        "type":"user_message","message":"隔离历史验证","images":[],"local_images":[],"text_elements":[]
    }});
    let path = sessions.join(format!("rollout-2026-01-01T00-00-00-{id}.jsonl"));
    tokio::fs::write(path, format!("{meta}\n{user}\n"))
        .await
        .unwrap();
    let mut local = start_adapter(&installation, &runtime, &home, &["app-server"]).await;
    initialize(&mut local, "adapter_resume_regression")
        .await
        .unwrap();
    let record = desktop::load_attached(&runtime.join("connection.json"))
        .await
        .unwrap();
    let rpc = Rpc::new(record.url, record.token);
    rpc.connect().await.unwrap();
    let bridge = Bridge::new(rpc.clone());
    let before = rpc.call("thread/loaded/list", json!({})).await.unwrap();
    let detail = bridge.timeline_detail(&id).await;
    let after = rpc.call("thread/loaded/list", json!({})).await.unwrap();
    rpc.close();
    stop_adapter(&mut local).await;
    assert_eq!(before["data"], json!([]));
    let detail = detail.unwrap();
    assert_eq!(detail["thread"]["id"], id);
    assert_eq!(
        detail["thread"]["capabilities"]["send"], true,
        "{:?}",
        detail["thread"]["controlReason"]
    );
    assert_eq!(after["data"], json!([id]));
}

#[tokio::test]
#[ignore = "需要已安装的 Codex App；使用隔离目录，不访问个人数据"]
async fn shared_local_backend_survives_support_probes_and_restarts() {
    let installation = desktop::check().await.unwrap();
    let root = tempfile::tempdir().unwrap();
    let home = root.path().join("home");
    let runtime = root.path().join("runtime");
    tokio::fs::create_dir(&home).await.unwrap();
    tokio::fs::create_dir(&runtime).await.unwrap();
    // durable 保留原生云端路由后，仅 local 创建共享锁；版本与帮助探测仍需透明转发，
    // 不能因 local 已经持锁而把桌面辅助调用也拒绝。全程使用空目录和只读初始化。
    let args = ["app-server", "--analytics-default-enabled"];
    let mut local = start_adapter(&installation, &runtime, &home, &args).await;
    let first = initialize(&mut local, "adapter_local_regression").await;
    let before = tokio::fs::read(runtime.join("connection.json")).await;
    let mut probes = Vec::new();
    for args in [&["--version"][..], &["app-server", "--help"][..]] {
        let child = start_adapter(&installation, &runtime, &home, args).await;
        probes.push(tokio::time::timeout(Duration::from_secs(10), child.wait_with_output()).await);
    }
    let after = tokio::fs::read(runtime.join("connection.json")).await;
    stop_adapter(&mut local).await;
    let cleaned =
        !runtime.join("adapter.lock").exists() && !runtime.join("connection.json").exists();
    let mut restarted = start_adapter(&installation, &runtime, &home, &args).await;
    let second = initialize(&mut restarted, "adapter_local_restart_regression").await;
    stop_adapter(&mut restarted).await;
    assert!(first.is_ok(), "本地桌面后端启动失败：{first:?}");
    assert!(
        before.is_ok() && before.unwrap() == after.unwrap(),
        "辅助探测不能覆盖共享连接"
    );
    for probe in probes {
        let output = probe.expect("辅助调用超时").expect("无法读取辅助调用结果");
        assert!(output.status.success(), "辅助调用未正常完成");
        assert!(!output.stdout.is_empty());
    }
    assert!(cleaned, "退出时应释放自己的连接记录与锁");
    assert!(second.is_ok(), "桌面后端重启失败：{second:?}");
}

#[tokio::test]
#[ignore = "需要已安装的 Codex App；只替换测试创建的 EXE，不访问个人数据"]
async fn replacing_host_executable_keeps_shared_backend_alive() {
    let installation = desktop::check().await.unwrap();
    let root = tempfile::tempdir().unwrap();
    let host_exe = root
        .path()
        .join(format!("codex-remote{}", std::env::consts::EXE_SUFFIX));
    tokio::fs::copy(env!("CARGO_BIN_EXE_codex-remote"), &host_exe)
        .await
        .unwrap();
    let runtime = root.path().canonicalize().unwrap().join(".runtime");
    let session = runtime.join("desktop-session-0123456789abcdefabcd");
    let home = root.path().join("home");
    tokio::fs::create_dir_all(&session).await.unwrap();
    tokio::fs::create_dir(&home).await.unwrap();
    let desktop_command = desktop::desktop_command(&installation, &host_exe, &session)
        .await
        .unwrap();
    // 从正式命令中取得 Codex 实际使用的入口，避免测试自己复制 EXE 而绕过启动器。
    let adapter = desktop_command
        .as_std()
        .get_envs()
        .find_map(|(key, value)| (key == "CODEX_CLI_PATH").then_some(value).flatten())
        .unwrap();
    let mut command = Command::new(adapter);
    for (key, value) in desktop_command.as_std().get_envs() {
        if let Some(value) = value {
            command.env(key, value);
        } else {
            command.env_remove(key);
        }
    }
    command
        .args(["app-server"])
        .env("CODEX_HOME", &home)
        // 更换临时主机的验收也要隔离调用者的数据库和会话，避免读取个人状态。
        .env_remove("CODEX_SQLITE_HOME")
        .env_remove("CODEX_SESSION_ID")
        .env_remove("CODEX_APP_TOOLS_PIPE_PATH")
        .env_remove("CODEX_THREAD_ID")
        .stdin(Stdio::piped())
        .stdout(Stdio::piped())
        .stderr(Stdio::piped())
        .kill_on_drop(true);
    #[cfg(windows)]
    command.creation_flags(windows_sys::Win32::System::Threading::CREATE_NO_WINDOW);
    let mut child = command.spawn().unwrap();
    let initialized = initialize(&mut child, "adapter_replace_host_regression").await;
    if let Err(message) = initialized {
        stop_adapter(&mut child).await;
        panic!("隔离后端启动失败：{message}");
    }
    // 写入真实连接指针，再从正常 prepare 入口模拟主机服务更新后的重新连接。
    // 更新只针对本次临时创建的 EXE；现有 Codex 与实际安装目录中的文件完全不参与。
    let record_path = session.join("connection.json");
    storage::write_json(
        &runtime.join("desktop-current.json"),
        &json!({
            "connectionFile": record_path, "desktopExe": installation.executable,
        }),
    )
    .await
    .unwrap();
    let before = desktop::load_attached(&record_path).await;
    let current = desktop::prepare_with_confirmation(&runtime, &host_exe, |_| {
        panic!("相同构建的桥接不应重复询问更新")
    })
    .await;
    let mut replacement = tokio::fs::read(env!("CARGO_BIN_EXE_codex-remote"))
        .await
        .unwrap();
    replacement.extend_from_slice(b"replacement-regression-overlay");
    let replaced = tokio::fs::write(&host_exe, &replacement).await;
    let compatible = desktop::prepare_with_confirmation(&runtime, &host_exe, |_| {
        panic!("主 EXE 内容变化而桥接兼容指纹未变时，不应要求重启")
    })
    .await;
    // 用旧构建报告的指纹模拟确实需要更新的桥接；真实后端与鉴权连接继续保持。
    let mut outdated: Value =
        serde_json::from_slice(&tokio::fs::read(&record_path).await.unwrap()).unwrap();
    outdated["adapterFingerprint"] = json!("0".repeat(64));
    storage::write_json(&record_path, &outdated).await.unwrap();
    let prompts = std::cell::Cell::new(0);
    let record_before_prompt = tokio::fs::read(&record_path).await.unwrap();
    let reattached = desktop::prepare_with_confirmation(&runtime, &host_exe, |prompt| {
        assert!(matches!(prompt, desktop::RestartPrompt::AdapterUpdate(_)));
        prompts.set(prompts.get() + 1);
        false
    })
    .await;
    let record_after_prompt = tokio::fs::read(&record_path).await.unwrap();
    // 兼容早期没有指纹的记录：同样允许暂不更新，并继续复用仍健康的执行后端。
    let mut legacy: Value = serde_json::from_slice(&record_after_prompt).unwrap();
    legacy.as_object_mut().unwrap().remove("adapterFingerprint");
    legacy.as_object_mut().unwrap().remove("predictions");
    storage::write_json(&record_path, &legacy).await.unwrap();
    let legacy_prompts = std::cell::Cell::new(0);
    let legacy_attached = desktop::prepare_with_confirmation(&runtime, &host_exe, |prompt| {
        assert!(matches!(prompt, desktop::RestartPrompt::AdapterUpdate(_)));
        legacy_prompts.set(legacy_prompts.get() + 1);
        false
    })
    .await;
    stop_adapter(&mut child).await;
    assert!(
        replaced.is_ok(),
        "Codex 桥接仍占用主 EXE，无法直接替换：{replaced:?}"
    );
    let before = before.unwrap();
    assert!(before.predictions.is_some(), "新版桥接应发布本机预测通道");
    assert!(legacy_attached.as_ref().unwrap().predictions.is_none());
    assert_eq!(current.unwrap().owner_pid, before.owner_pid);
    assert_eq!(compatible.unwrap().engine_pid, before.engine_pid);
    assert_eq!(prompts.get(), 1, "更新主 EXE 后应提示旧桥接仍在运行");
    assert_eq!(
        record_before_prompt, record_after_prompt,
        "拒绝更新不能改写连接记录"
    );
    assert_eq!(
        legacy_prompts.get(),
        1,
        "旧记录缺少指纹时应给出可选更新提示"
    );
    assert_eq!(legacy_attached.unwrap().engine_pid, before.engine_pid);
    let after = reattached.unwrap();
    assert_eq!(before.owner_pid, after.owner_pid, "更新不能重启桥接进程");
    assert_eq!(
        before.engine_pid, after.engine_pid,
        "更新不能重启 Codex 后端"
    );
    assert_eq!(before.url, after.url);
    assert_eq!(tokio::fs::read(&host_exe).await.unwrap(), replacement);
}
