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
        return "PowerShell".into();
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
            Some(result)
        }
        _ => {
            let mut result = json!({"id":item["id"],"type":kind,"title":tool_title(item),"detailsDeferred":true});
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
                "PowerShell",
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
