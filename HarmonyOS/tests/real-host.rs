// 由 run-real-host.sh 追加到 http_contract.rs 的临时副本。适配器的预测提取与发布
// 都是私有模块，直接编译仓库里的原实现，既不增加生产接口，也不在测试里重写协议。
// HTTP 服务仍从正式库加载，接收端和发送端只通过回环连接交换数据。
#[path = "../src/adapter_prediction.rs"]
mod adapter_prediction;
#[allow(dead_code)] // 这里仅使用适配器一端，接收端由 codex_remote 库中的 RPC 运行。
#[path = "../src/prediction.rs"]
mod prediction;

// 仅运行这个被忽略的入口。Node 只从父进程管道收到本次测试生成的链接和临时文件。
#[tokio::test(flavor = "multi_thread", worker_threads = 2)]
#[ignore]
async fn harmony_real_host() {
    use tokio::io::AsyncWriteExt;

    let publisher = prediction::Publisher::start()
        .await
        .expect("预测通道未就绪");
    // 通过桌面记录使用的 JSON 格式传递端口和凭据，不把临时握手信息暴露给手机端。
    let endpoint = serde_json::from_value(json!(publisher.endpoint())).unwrap();
    let mut app = Harness::start_with_desktop(None, Some(endpoint)).await;
    let ready = app._directory.path().join("client/prediction-ready");
    let data = "仅供联调的中文文件🙂".as_bytes();
    let path = app.attachment_fixture("含 空格+中文.txt", data, data);
    // 模拟桌面按文件名提供上传后的图片。手机侧必须通过消息中的主机路径读取预览，
    // 不能继续依赖发送成功后已经清理的草稿副本。
    let photo = include_bytes!("../assets/brand/host-night.png");
    app.attachment_fixture("夜景 + 1.png", photo, photo);
    let fixture = json!({
        "link": app.ready_links.first().unwrap(),
        "file": path,
        "cacheDir": app._directory.path().join("client"),
    });
    let mut client = tokio::process::Command::new("node")
        .arg(std::env::var_os("HARMONY_TEST_CLIENT").unwrap())
        .stdin(std::process::Stdio::piped())
        .kill_on_drop(true)
        .spawn()
        .expect("无法启动 Node 测试客户端");
    client
        .stdin
        .take()
        .unwrap()
        .write_all(fixture.to_string().as_bytes())
        .await
        .unwrap();

    let status = timeout(Duration::from_secs(60), async {
        // 客户端若在登录或发送阶段报错，立即返回，避免等待永远不会出现的就绪标记或追加指令。
        tokio::select! {
            status = client.wait() => status,
            () = async {
                harmony_prediction(&publisher, &ready).await;
                harmony_desktop(&app.backend).await;
            } => client.wait().await,
        }
    })
    .await
    .expect("鸿蒙联调超过时限")
    .unwrap();
    app.shutdown().await;
    assert!(status.success(), "鸿蒙客户端断言失败");

    // 从最终的模拟桌面再反向查证，避免只凭客户端状态误判查账、重连或双击是否重发。
    for method in ["thread/start", "turn/start", "turn/steer", "turn/interrupt"] {
        assert_eq!(app.backend.count(method), 1, "{method} 必须且只能执行一次");
    }
    for method in ["thread/sample", "thread/prediction/request", "thread/fork"] {
        assert_eq!(app.backend.count(method), 0, "手机不应触发 {method}");
    }
    let state = app.backend.state.lock().unwrap();
    let steer = state
        .calls
        .iter()
        .find(|row| row["method"] == "turn/steer")
        .unwrap();
    assert_eq!(steer["params"]["expectedTurnId"], "turn-1");
    assert_eq!(steer["params"]["input"][0]["text"], "追加说明");
    let answers: Vec<_> = state.calls.iter().filter(|row| row["id"] == 701).collect();
    assert_eq!(answers.len(), 1);
    assert_eq!(answers[0]["result"]["decision"], "cancel");
}

// 等待鸿蒙工作台确认历史已就绪，再投递这唯一一条预测。临时文件没有正文，且仅本次
// 测试可见。桌面协议请求与回包只在内存中交给适配器匹配，不发给任何模型或桌面实例。
async fn harmony_prediction(publisher: &prediction::Publisher, ready: &std::path::Path) {
    while !ready.try_exists().unwrap() {
        tokio::time::sleep(Duration::from_millis(10)).await;
    }
    let tracker = adapter_prediction::PredictionTracker::default();
    tracker.outgoing(&json!({
        "method": "thread/sample", "id": 901,
        "params": {
            "threadSource": "composer_predictions", "threadId": "history-01",
            "expectedTurnId": "historic-turn", "prompt": "仅供测试的内部提示"
        }
    }));
    let result = tracker.incoming(&json!({
        "id": 901, "result": {
            "sourceTurnId": "historic-turn",
            "text": json!({"suggestion": "  请补充测试🙂\n再检查第二行。  ", "internal": "非展示字段"}).to_string()
        }
    }));
    publisher.publish(result.expect("未能提取桌面建议"));
}

// 真实 Bridge 必须已接收到追加指令，才让模拟桌面发事件。增量不写进详情快照，
// 只有客户端真正解码并应用 SSE 才能显示。审批不调用命令，收到取消回包才通知解决。
async fn harmony_desktop(backend: &Backend) {
    while backend.count("turn/steer") == 0 {
        tokio::time::sleep(Duration::from_millis(10)).await;
    }
    for delta in ["进度", "🙂"] {
        let frame = json!({
            "method": "item/agentMessage/delta",
            "params": { "threadId": "created-1", "turnId": "turn-1", "itemId": "reply", "delta": delta }
        });
        backend.events.send(frame).unwrap();
    }
    let approval = json!({
        "id": 701, "method": "item/commandExecution/requestApproval",
        "params": {
            "threadId": "created-1", "turnId": "turn-1",
            "command": ["fixture"], "availableDecisions": ["accept", "cancel"]
        }
    });
    backend.events.send(approval).unwrap();
    backend.wait_for_response(701).await;
    let resolved = json!({
        "method": "serverRequest/resolved",
        "params": { "threadId": "created-1", "requestId": 701 }
    });
    backend.events.send(resolved).unwrap();
}
