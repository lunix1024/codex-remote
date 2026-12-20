//! 手机会话时间线的轻量投影。公开过程说明保留全文，工具仅暴露稳定标识、标题和状态。
//! 使用白名单重新构造对象，防止上游增加字段后把命令、参数、输出或差异混入首屏。
use serde_json::{json, Value};

/// thread/items/list 返回带时间戳的 entry；兼容早期直接返回 item 的后端和客户端夹具。
pub fn stored_item(entry: &Value) -> &Value {
    entry
        .get("item")
        .filter(|item| item.is_object())
        .unwrap_or(entry)
}

/// 标题是有界的活动元数据：优先复用上游标题和结构化命令动作，不下发整段命令或输出。
/// 多文件/多动作最多显示三项，避免大量文件名本身再次撑大首屏响应。
fn tool_title(item: &Value) -> String {
    for title in [&item["title"], &item["arguments"]["title"]] {
        if let Some(title) = title.as_str().filter(|value| !value.trim().is_empty()) {
            return short_title(title);
        }
    }
    let title = match item["type"].as_str().unwrap_or("") {
        "commandExecution" => item["commandActions"]
            .as_array()
            .map(|rows| {
                rows.iter()
                    .take(3)
                    .filter_map(command_action_title)
                    .collect::<Vec<_>>()
                    .join("；")
            })
            .filter(|title| !title.is_empty())
            .unwrap_or_else(|| command_name(item["command"].as_str().unwrap_or(""))),
        "fileChange" => item["changes"]
            .as_array()
            .filter(|rows| !rows.is_empty())
            .map(|rows| {
                let names = rows
                    .iter()
                    .take(3)
                    .filter_map(|row| row["path"].as_str())
                    .map(file_name)
                    .collect::<Vec<_>>()
                    .join("、");
                format!(
                    "修改 {names}{}",
                    if rows.len() > 3 { " 等文件" } else { "" }
                )
            })
            .unwrap_or_else(|| "修改文件".into()),
        "webSearch" => "检索网页".into(),
        "imageView" => "查看图片".into(),
        "imageGeneration" => "生成图片".into(),
        "autoApprovalReview" => "自动审核".into(),
        "collabAgentToolCall" => "协作任务".into(),
        "mcpToolCall" | "dynamicToolCall" => item["tool"]
            .as_str()
            .or_else(|| item["name"].as_str())
            .unwrap_or("工具活动")
            .into(),
        _ => "工具活动".into(),
    };
    short_title(&title)
}

/// Windows 与 Unix 路径使用同一规则，名称不包含父目录，也不附带文件差异。
fn file_name(path: &str) -> &str {
    path.trim_end_matches(['/', '\\'])
        .rsplit(['/', '\\'])
        .next()
        .unwrap_or(path)
}

fn short_title(value: &str) -> String {
    let mut chars = value
        .chars()
        .take(121)
        .map(|c| if c.is_control() { ' ' } else { c });
    let mut result: String = chars.by_ref().take(120).collect();
    if chars.next().is_some() {
        result.push('…');
    }
    result.trim().to_string()
}

/// 仅使用协议已解析出的动作字段，绝不把 action.command 或工具输出当作标题。
fn command_action_title(action: &Value) -> Option<String> {
    let path = action["name"]
        .as_str()
        .or_else(|| action["path"].as_str())
        .map(file_name);
    match action["type"].as_str()? {
        "read" => Some(
            path.map(|name| format!("读取 {name}"))
                .unwrap_or_else(|| "读取文件".into()),
        ),
        "listFiles" => Some(
            path.filter(|name| !name.is_empty())
                .map(|name| format!("列出 {name}"))
                .unwrap_or_else(|| "列出文件".into()),
        ),
        "search" => Some(
            action["query"]
                .as_str()
                .map(|query| format!("搜索 {}", short_title(query)))
                .unwrap_or_else(|| "搜索代码".into()),
        ),
        // unknown 仍附带未经过显示层引号转义的原始脚本，优先用它识别实际活动。
        "unknown" => action["command"].as_str().and_then(script_activity),
        _ => None,
    }
}

/// 未知命令没有语义动作时，只展示程序名和已知子命令，不截取参数、脚本或环境变量。
fn command_name(command: &str) -> String {
    let source = command.trim().trim_start_matches('&').trim();
    // 带空格的 Windows 可执行文件路径必须整体读取，不能把 C:\Program 当作程序名。
    let (program, rest) = if source.starts_with(['\"', '\'']) {
        let quote = source.chars().next().unwrap();
        let Some(end) = source[1..].find(quote).map(|index| index + 1) else {
            return "命令执行".into();
        };
        (&source[1..end], &source[end + 1..])
    } else {
        let end = source.find(char::is_whitespace).unwrap_or(source.len());
        (&source[..end], &source[end..])
    };
    if program.is_empty() || program.contains(['=', '$', '[', ']', ';', '|', '`']) {
        return "命令执行".into();
    }
    let name = file_name(program).trim_end_matches(".exe");
    let lower = name.to_ascii_lowercase();
    if ["powershell", "pwsh"].contains(&lower.as_str()) {
        return powershell_activity(rest);
    }
    let sub = rest.split_whitespace().next().unwrap_or("");
    let allowed = match lower.as_str() {
        "git" => [
            "status", "diff", "add", "commit", "log", "show", "push", "fetch", "branch",
        ]
        .contains(&sub),
        "cargo" | "flutter" | "dart" => {
            ["test", "build", "check", "analyze", "fmt", "format", "run"].contains(&sub)
        }
        "npm" | "pnpm" | "yarn" => ["test", "run", "build", "install"].contains(&sub),
        _ => false,
    };
    if allowed {
        format!("{name} {sub}")
    } else {
        short_title(name)
    }
}

/// Windows 上游通常只标记 unknown，外层解释器名称不代表活动。
/// 这里只做词法摘要，不运行脚本；引号内的内容不作为新命令，输出、凭据和完整参数不进入标题。
fn powershell_activity(arguments: &str) -> String {
    let lower = arguments.to_ascii_lowercase();
    let Some(start) = lower.find("-command") else {
        return "执行脚本".into();
    };
    let script = arguments[start + 8..].trim().trim_matches(['\"', '\'']);
    script_activity(script).unwrap_or_else(|| "执行脚本".into())
}

fn script_activity(script: &str) -> Option<String> {
    let mut tokens = Vec::<String>::new();
    let mut word = String::new();
    let mut quote = None;
    let mut escaped = false;
    for ch in script.chars().take(16384) {
        if escaped {
            word.push(ch);
            escaped = false;
            continue;
        }
        if ch == '`' {
            escaped = true;
            continue;
        }
        if let Some(active) = quote {
            if ch == active {
                quote = None;
            } else {
                word.push(ch);
            }
        } else if ch == '\'' || ch == '\"' {
            quote = Some(ch);
        } else if ch.is_whitespace() || [';', '|', '&'].contains(&ch) {
            if !word.is_empty() {
                tokens.push(std::mem::take(&mut word));
            }
            if [';', '|', '&', '\n', '\r'].contains(&ch) {
                tokens.push(";".into());
            }
        } else {
            word.push(ch);
        }
    }
    if !word.is_empty() {
        tokens.push(word);
    }
    for statement in tokens.split(|token| token == ";") {
        let Some(program) = statement.first() else {
            continue;
        };
        let name = file_name(program)
            .trim_end_matches(".exe")
            .to_ascii_lowercase();
        let title = match name.as_str() {
            "get-content" | "cat" | "gc" => {
                let path = statement.iter().skip(1).find(|token| {
                    !token.starts_with('-')
                        && (token.contains('/') || token.contains('\\') || token.contains('.'))
                        && token.len() <= 240
                        && !token.contains(['|', ';', '{', '}', '$', '\n', '\r', '\"', '\''])
                });
                path.map(|path| format!("读取 {}", file_name(path)))
                    .unwrap_or_else(|| "读取文件".into())
            }
            "rg" | "select-string" | "findstr" => "搜索代码".into(),
            "get-childitem" | "ls" | "dir" => "查找文件".into(),
            "get-nettcpconnection" | "test-netconnection" => "检查网络连接".into(),
            "get-process" | "get-ciminstance" => "检查运行环境".into(),
            "git" => match statement.get(1).map(String::as_str) {
                Some("diff") => "查看代码差异",
                Some("status") => "检查代码改动",
                _ => "执行 Git 操作",
            }
            .into(),
            "cargo" => match statement.get(1).map(String::as_str) {
                Some("test") => "运行 Rust 测试",
                Some("build") => "构建主机程序",
                _ => "检查 Rust 项目",
            }
            .into(),
            "npm" | "pnpm" | "yarn" => "检查网页项目".into(),
            "python" | "python3" | "py" => "运行 Python 脚本".into(),
            "copy-item" | "move-item" | "set-content" | "add-content" => "更新文件".into(),
            _ => continue,
        };
        return Some(short_title(&title));
    }
    None
}

/// 仅统计服务器已收到的差异文本，不读取磁盘，也不向时间线添加路径或正文。
/// 上游更新文件时通常返回统一补丁，新增和删除时也可能直接给出整份文件。
/// 统计口径与手机展开明细时一致；遇到空内容或不可识别的结果，保留「未知」。
fn patch_counts(change: &Value) -> Option<(usize, usize)> {
    let diff = change["diff"].as_str().filter(|text| !text.is_empty())?;
    let kind = change["kind"]["type"]
        .as_str()
        .or_else(|| change["kind"].as_str());
    let mut lines = diff.lines().peekable();
    let mut header = None;
    let mut hunk = false;
    // 不为大补丁分配逐行字符串。优先定位第一个 @@；没有块头的简短片段跳过成对的路径头。
    while let Some(line) = lines.next() {
        if line.starts_with("@@") {
            hunk = true;
            break;
        }
        if header.is_none()
            && line.starts_with("--- ")
            && lines.peek().is_some_and(|s| s.starts_with("+++ "))
        {
            lines.next();
            header = Some(lines.clone());
        }
    }
    if !hunk {
        if let Some(after_header) = header {
            lines = after_header;
        } else {
            match kind {
                Some("add") => return Some((diff.lines().count(), 0)),
                Some("delete") => return Some((0, diff.lines().count())),
                _ => lines = diff.lines().peekable(),
            }
        }
    }
    let mut added = 0;
    let mut removed = 0;
    for line in lines {
        match line.as_bytes().first() {
            Some(b'+') => added += 1,
            Some(b'-') => removed += 1,
            _ => {}
        }
    }
    (added + removed > 0).then_some((added, removed))
}

/// 同样是异步投递，普通通知没有 questions。题干不完整时保留原消息，
/// 不把部分题目的回答当成整个表单的回复，也不从文字中的问号推断交互。
pub(crate) fn async_questions(item: &Value) -> Option<&[Value]> {
    if item["type"] != "agentMessage" || item["delivery"] != "async" {
        return None;
    }
    let questions = item["questions"].as_array()?;
    (!questions.is_empty()
        && questions.iter().all(|q| {
            q["title"]
                .as_str()
                .is_some_and(|title| !title.trim().is_empty())
        }))
    .then_some(questions)
}

/// 文字消息与结构化计划属于用户可见内容；推理和上下文压缩不进入公开过程。
pub fn item(item: &Value) -> Option<Value> {
    let kind = item["type"].as_str()?;
    match kind {
        "reasoning" | "contextCompaction" => None,
        "userMessage" => Some(item.clone()),
        "agentMessage" | "plan" => {
            let mut result = json!({"id":item["id"],"type":kind});
            for key in ["text", "phase", "status", "startedAtMs", "completedAtMs"] {
                if let Some(value) = item.get(key) {
                    result[key] = value.clone();
                }
            }
            if kind == "agentMessage" && item["delivery"] == "async" {
                result["delivery"] = json!("async");
                if let Some(questions) = async_questions(item) {
                    // 题目只需要标题和字符串选项。无选项为自由输入，不转发上游扩展字段。
                    result["questions"] = questions
                        .iter()
                        .map(|q| {
                            let options = q["options"].as_array().map(|rows| {
                                rows.iter()
                                    .filter_map(Value::as_str)
                                    .filter(|s| !s.trim().is_empty())
                                    .collect::<Vec<_>>()
                            });
                            json!({"title":q["title"],"options":options})
                        })
                        .collect();
                }
            }
            Some(result)
        }
        _ => {
            let mut result = json!({"id":item["id"],"type":kind,"title":tool_title(item),"detailsDeferred":true});
            if kind == "fileChange" {
                if let Some(changes) = item["changes"].as_array().filter(|rows| !rows.is_empty()) {
                    result["fileCount"] = json!(changes.len());
                    // 只返回整次工具操作的完整统计。部分文件没有文本差异时，不能只报可见部分。
                    let totals = changes.iter().try_fold((0, 0), |(added, removed), change| {
                        patch_counts(change).map(|(a, r)| (added + a, removed + r))
                    });
                    if let Some((added, removed)) = totals {
                        result["added"] = json!(added);
                        result["removed"] = json!(removed);
                    }
                }
            }
            for key in [
                "status",
                "exitCode",
                "durationMs",
                "startedAtMs",
                "completedAtMs",
            ] {
                if let Some(value) = item.get(key) {
                    result[key] = value.clone();
                }
            }
            Some(result)
        }
    }
}

/// 保留轮次时长与完整公开文字。旧协议没有 phase 时，仅将已结束轮次的末条助手消息当作结果。
pub fn turn(turn: &Value) -> Value {
    let mut result = json!({"itemsView":"timeline"});
    for key in [
        "id",
        "status",
        "error",
        "startedAt",
        "completedAt",
        "durationMs",
        "startedAtMs",
        "completedAtMs",
    ] {
        if let Some(value) = turn.get(key) {
            result[key] = value.clone();
        }
    }
    let rows = turn["items"].as_array().cloned().unwrap_or_default();
    let last_agent = rows.iter().rposition(|row| row["type"] == "agentMessage");
    let items = rows
        .iter()
        .enumerate()
        .filter_map(|(index, row)| {
            let mut projected = item(row)?;
            // 保存排他锚点的标识即可，点击时直接取目标一条，避免为了定位而读取相邻工具正文。
            if projected["detailsDeferred"] == true {
                projected["detailBeforeId"] = index
                    .checked_sub(1)
                    .map(|before| rows[before]["id"].clone())
                    .unwrap_or(Value::Null);
            }
            if projected["type"] == "agentMessage" && projected["phase"].is_null() {
                projected["phase"] = json!(if turn["status"] != "inProgress"
                    && last_agent == Some(index)
                {
                    "final_answer"
                } else {
                    "commentary"
                });
            }
            Some(projected)
        })
        .collect::<Vec<_>>();
    result["items"] = json!(items);
    result
}

/// 新客户端的实时流同样只传公开文字和工具状态；旧客户端仍可使用原始事件格式。
pub fn event(mut event: Value) -> Option<Value> {
    if event["kind"] != "protocol" {
        return Some(event);
    }
    match event["method"].as_str().unwrap_or("") {
        "item/commandExecution/outputDelta"
        | "item/fileChange/outputDelta"
        | "item/reasoning/summaryTextDelta" => None,
        "item/started" | "item/completed" => {
            event["params"]["item"] = item(&event["params"]["item"])?;
            Some(event)
        }
        "turn/started" | "turn/completed" => {
            event["params"]["turn"] = turn(&event["params"]["turn"]);
            Some(event)
        }
        "thread/started" => {
            // 恢复历史时的会话启动通知也可能包含轮次，不能绕过轻量投影带回工具正文。
            if let Some(turns) = event["params"]["thread"]["turns"].as_array() {
                let projected = turns.iter().map(turn).collect::<Vec<_>>();
                event["params"]["thread"]["turns"] = json!(projected);
            }
            Some(event)
        }
        _ => Some(event),
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn async_questions_survive_live_and_history_projection() {
        // 异步提问与普通助手文字共用 agentMessage。只透传公开题目，不能把原始元数据一并带到手机。
        let raw = json!({"type":"agentMessage","id":"q","text":"当时输入的是哪段文字？",
            "phase":"final_answer","delivery":"async","questions":[
                {"title":"当时输入的是哪段文字？","options":null,"private":"extra"},
                {"title":"选一个","options":["甲","乙"]}
            ],"memoryCitation":"extra"});
        let live =
            event(json!({"kind":"protocol","method":"item/completed","params":{"item":raw}}))
                .unwrap();
        let history = turn(&json!({"id":"t","status":"inProgress","items":[raw]}));
        let projected = &live["params"]["item"];
        assert_eq!(projected, &history["items"][0]);
        assert_eq!(projected["delivery"], "async");
        assert_eq!(
            projected["questions"],
            json!([
                {"title":"当时输入的是哪段文字？","options":null},
                {"title":"选一个","options":["甲","乙"]}
            ])
        );
        assert!(!projected.to_string().contains("extra"));
    }

    #[test]
    fn file_summary_counts_lines_without_exposing_patches() {
        let raw = json!({"type":"fileChange","changes":[
            {"kind":{"type":"update"},"path":"a","diff":"--- a\n+++ b\n@@ -2,1 +2,2 @@\n-old\n+new\n+++ code\n@@ -9 +10 @@\n--- text\n"},
            {"kind":{"type":"add"},"path":"b","diff":"first\r\nsecond\r\n"},
            {"kind":"delete","path":"c","diff":"secret"},
            {"kind":"update","path":"d","diff":"-before\n+after"}
        ]});
        let result = item(&raw).unwrap();
        assert_eq!(result["fileCount"], 4);
        assert_eq!(result["added"], 5);
        assert_eq!(result["removed"], 4);
        assert!(result.get("changes").is_none());
        assert!(!result.to_string().contains("secret"));
        let message =
            event(json!({"kind":"protocol","method":"item/completed","params":{"item":raw}}))
                .unwrap();
        assert_eq!(message["params"]["item"], result);
    }

    #[test]
    fn missing_or_non_text_changes_never_look_like_zero_edits() {
        for diff in [Value::Null, json!(""), json!("Binary files differ")] {
            let result = item(&json!({"type":"fileChange","changes":[
                {"path":"a","diff":"--- path\n+++ path\n+new"},
                {"path":"b","diff":diff}
            ]}))
            .unwrap();
            assert_eq!(result["fileCount"], 2);
            assert!(result.get("added").is_none() && result.get("removed").is_none());
        }
        assert_eq!(
            patch_counts(&json!({"diff":"--- path\n+++ path\n+new"})),
            Some((1, 0))
        );
    }

    #[test]
    fn windows_shell_wrapper_displays_the_activity_instead_of_interpreter_name() {
        let raw = json!({"type":"commandExecution", "command":"\"C:\\Program Files\\PowerShell\\pwsh.exe\" -Command \"[Console]::OutputEncoding = [System.Text.UTF8Encoding]::new($false); Get-Content -Encoding UTF8 'APP/lib/api.dart'\""});
        assert_eq!(item(&raw).unwrap()["title"], "读取 api.dart");
    }

    #[test]
    fn unknown_action_uses_the_original_multiline_script_without_wrapper_escaping() {
        let raw = json!({"type":"commandExecution", "command":"pwsh.exe -Command '显示层转义包装'", "commandActions":[{"type":"unknown","command":"[Console]::OutputEncoding = [System.Text.UTF8Encoding]::new($false); $OutputEncoding = [Console]::OutputEncoding\nrg --files -g '*.rs'\nGet-Content -LiteralPath 'src/server.rs' -Encoding UTF8 | ForEach-Object { $_ }"}]});
        assert_eq!(item(&raw).unwrap()["title"], "搜索代码");
        let raw = json!({"type":"commandExecution", "command":"pwsh.exe -Command '显示层转义包装'", "commandActions":[{"type":"unknown","command":"$i=1\nGet-Content -LiteralPath 'src/server.rs' -Encoding UTF8 | ForEach-Object { $_ }"}]});
        assert_eq!(item(&raw).unwrap()["title"], "读取 server.rs");
    }

    #[test]
    fn tool_names_describe_the_activity_without_sending_bodies() {
        for (raw, title) in [
            (
                json!({"type":"commandExecution","commandActions":[{"type":"read","name":"conversation.dart","path":"APP/lib/conversation.dart","command":"完整命令"}]}),
                "读取 conversation.dart",
            ),
            (
                json!({"type":"commandExecution","command":"cargo test --lib"}),
                "cargo test",
            ),
            (
                json!({"type":"commandExecution","command":"\"C:\\Program Files\\PowerShell\\pwsh.exe\" -Command '私有脚本'"}),
                "执行脚本",
            ),
            (
                json!({"type":"mcpToolCall","tool":"exec_command","arguments":{"title":"验证 Android 构建","cmd":"完整命令"}}),
                "验证 Android 构建",
            ),
            (
                json!({"type":"mcpToolCall","tool":"functions.exec"}),
                "functions.exec",
            ),
            (
                json!({"type":"fileChange","changes":[{"path":"D:\\work\\APP\\lib\\conversation.dart","diff":"完整差异"}]}),
                "修改 conversation.dart",
            ),
        ] {
            let result = item(&raw).unwrap();
            assert_eq!(result["title"], title);
            for field in ["command", "commandActions", "arguments", "changes"] {
                assert!(result.get(field).is_none(), "首屏不包含正文字段 {field}");
            }
        }
    }

    #[test]
    fn first_page_keeps_progress_but_never_contains_tool_bodies() {
        let input = json!({"id":"turn","status":"completed","durationMs":67000,"items":[
            {"id":"progress","type":"agentMessage","phase":"commentary","text":"解释当前进展"},
            {"id":"tool","type":"commandExecution","command":"敏感命令","aggregatedOutput":"x".repeat(1024*1024),"newOutputField":"不能泄漏"},
            {"id":"final","type":"agentMessage","phase":"final_answer","text":"最终结果"}
        ]});
        let result = turn(&input);
        assert_eq!(result["items"][0]["text"], "解释当前进展");
        assert_eq!(result["durationMs"], 67000);
        assert_eq!(result["items"][1]["detailsDeferred"], true);
        assert!(serde_json::to_vec(&result).unwrap().len() < 2048);
        assert!(result["items"][1].get("command").is_none());
        assert!(result["items"][1].get("newOutputField").is_none());
        assert!(event(json!({"kind":"protocol","method":"item/commandExecution/outputDelta","params":{"delta":"日志"}})).is_none());
    }

    #[test]
    fn realtime_events_keep_progress_but_defer_tool_bodies() {
        let message = json!({"kind":"protocol","method":"item/agentMessage/delta","params":{"threadId":"thread","delta":"公开进展"}});
        assert_eq!(event(message.clone()), Some(message));
        let tool=event(json!({"kind":"protocol","method":"item/completed","params":{"threadId":"thread","turnId":"turn","item":{
            "id":"tool","type":"mcpToolCall","status":"completed","arguments":{"token":"不得下发"},"result":"x".repeat(1024*1024)
        }}})).unwrap();
        assert_eq!(tool["params"]["item"]["detailsDeferred"], true);
        assert!(tool["params"]["item"].get("arguments").is_none());
        assert!(serde_json::to_vec(&tool).unwrap().len() < 1024);
        let completed=event(json!({"kind":"protocol","method":"turn/completed","params":{"threadId":"thread","turn":{"id":"turn","status":"completed","items":[
            {"id":"tool","type":"commandExecution","command":"不得下发","aggregatedOutput":"x".repeat(1024*1024)}
        ]}}})).unwrap();
        assert!(serde_json::to_vec(&completed).unwrap().len() < 1024);
    }
}
