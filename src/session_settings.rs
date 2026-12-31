//! 对话设置的边界校验与公开字段投影。只允许模型、思考强度、Fast、审核人与规划模式，
//! 不接受任意 config、指令或沙箱覆盖，避免设置接口变成任意 RPC 的入口。
use crate::error::{AppError, Result};
use serde_json::{json, Value};

pub fn validate(value: &Value, creating: bool) -> Result<Value> {
    let mut result = json!({});
    if !value.is_null() && !value.is_object() {
        return Err(AppError::new(400, "会话设置必须为对象"));
    }
    if let Some(fields) = value.as_object() {
        for (key, value) in fields {
            // 未提交时保留桌面选择。显式关闭必须发送 JSON null，否则主机默认
            // 开启 Fast 时会再次继承 priority。只允许布尔开关，不开放任意服务层级。
            if key == "fastMode" {
                let fast = value
                    .as_bool()
                    .ok_or_else(|| AppError::new(400, "Fast 模式必须为布尔值"))?;
                result["serviceTier"] = if fast { json!("priority") } else { Value::Null };
                continue;
            }
            let text = value
                .as_str()
                .ok_or_else(|| AppError::new(400, "会话设置必须为非空字符串"))?;
            let valid = match key.as_str() {
                "model" => {
                    !text.trim().is_empty()
                        && text.len() <= 200
                        && !text.chars().any(char::is_control)
                }
                // max、ultra 和 persistent 是三个独立的协议值。新建与修改共用
                // 此白名单，避免手机能选到目录中的持续档，提交时却被主机拦截。
                "effort" => [
                    "none",
                    "minimal",
                    "low",
                    "medium",
                    "high",
                    "xhigh",
                    "max",
                    "ultra",
                    "persistent",
                ]
                .contains(&text),
                "approvalsReviewer" => ["user", "auto_review"].contains(&text),
                // Plan 只在当前会话显式选择，不进入新建偏好或全局默认。
                "mode" => !creating && ["plan", "default"].contains(&text),
                _ => false,
            };
            if !valid {
                return Err(AppError::new(400, format!("不支持的会话设置：{key}")));
            }
            result[key] = value.clone();
        }
    }
    // 移动端新建时明确采用自动审核；不会依赖桌面输入框的本地选择。
    // 老版客户端未传设置时也修复默认值，显式选择人工审批则原样保留。
    if creating && result.get("approvalsReviewer").is_none() {
        result["approvalsReviewer"] = json!("auto_review");
    }
    if result.get("approvalsReviewer").is_some() {
        result["approvalPolicy"] = json!("on-request");
    }
    Ok(result)
}

/// 新目录用服务层级 ID，旧目录只提供速度名称。新目录显式为空时不能靠旧字段补造能力。
pub fn supports_fast(model: &Value) -> bool {
    if let Some(tiers) = model["serviceTiers"].as_array() {
        return tiers.iter().any(|tier| tier["id"] == "priority");
    }
    model["additionalSpeedTiers"]
        .as_array()
        .is_some_and(|tiers| tiers.iter().any(|tier| tier == "fast"))
}

/// 兼容旧版桌面回传的 fast 名称，写入时统一使用当前协议的 priority。
pub fn is_fast(tier: &Value) -> bool {
    matches!(tier.as_str(), Some("priority" | "fast"))
}

/// start/resume 与 settings/updated 对思考强度使用不同字段名；统一公开结构。
/// 缺失字段保留缺失，不用用户提交的意图冒充后端实际生效的设置。
pub fn effective(value: &Value) -> Value {
    let mut settings = json!({});
    for key in ["model", "approvalsReviewer", "approvalPolicy"] {
        if let Some(value) = value.get(key) {
            settings[key] = value.clone();
        }
    }
    if let Some(effort) = value.get("effort").or_else(|| value.get("reasoningEffort")) {
        settings["effort"] = effort.clone();
    }
    if let Some(tier) = value.get("serviceTier") {
        settings["fastMode"] = json!(is_fast(tier));
    }
    if settings["approvalsReviewer"] == "guardian_subagent" {
        settings["approvalsReviewer"] = json!("auto_review");
    }
    if let Some(mode) = value["collaborationMode"]["mode"].as_str() {
        if ["plan", "default"].contains(&mode) {
            settings["mode"] = json!(mode);
        }
    }
    settings
}

/// 上游模式对象同时携带模型与强度，切换时沿用实际设置，且使用内置模式指令。
/// 客户端只传 mode 枚举，不能借此注入任意 developer_instructions。
pub fn collaboration(mode: &str, settings: &Value) -> Result<Value> {
    let model = settings["model"]
        .as_str()
        .filter(|model| !model.is_empty())
        .ok_or_else(|| AppError::new(409, "尚未取得实际模型，请刷新会话后重试"))?;
    Ok(json!({"mode":mode,"settings":{"model":model,
        "reasoning_effort":settings["effort"],"developer_instructions":null}}))
}
