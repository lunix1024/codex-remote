//! Codex 账户额度的只读投影：只公开界面需要的字段，不转发账户标识或认证信息。
//! 周额度按窗口长度识别，保持旧版单额度桶和新版多额度桶的兼容。
use crate::error::{AppError, Result};
use serde_json::{json, Value};
use std::time::{SystemTime, UNIX_EPOCH};

fn text(value: &Value) -> Value {
    value.as_str().map_or(Value::Null, |s| json!(s))
}

fn positive(value: &Value) -> Value {
    value
        .as_i64()
        .filter(|n| *n > 0)
        .map_or(Value::Null, |n| json!(n))
}

/// 将上游的已用比例转换为剩余比例；时间戳明确保持 Unix 秒，交给手机转换时区。
fn window(bucket: &Value, value: &Value, id: &str) -> Option<Value> {
    let used = value["usedPercent"].as_i64()?;
    Some(json!({
        "limitId": bucket["limitId"].as_str().unwrap_or(id),
        "limitName": text(&bucket["limitName"]),
        "remainingPercent": 100_i64.saturating_sub(used).clamp(0, 100),
        "windowDurationMins": positive(&value["windowDurationMins"]),
        "resetsAt": positive(&value["resetsAt"])
    }))
}

pub fn project(raw: &Value) -> Result<Value> {
    let buckets = raw["rateLimitsByLimitId"].as_object();
    let main = buckets
        .and_then(|b| b.get("codex"))
        .filter(|b| b.is_object())
        .or_else(|| raw.get("rateLimits").filter(|b| b.is_object()))
        .ok_or_else(|| AppError::new(502, "Codex 额度响应格式无法识别"))?;
    let weekly = ["primary", "secondary"]
        .iter()
        .filter_map(|key| window(main, &main[key], "codex"))
        .find(|w| w["windowDurationMins"] == 10080);
    let mut windows = Vec::new();
    // 多桶视图存在但缺少 codex 时，仍保留兼容单桶，防止丢掉默认周额度。
    if buckets.is_none_or(|b| !b.get("codex").is_some_and(Value::is_object)) {
        windows.extend(
            ["primary", "secondary"]
                .iter()
                .filter_map(|key| window(main, &main[key], "codex")),
        );
    }
    if let Some(buckets) = buckets {
        for (id, bucket) in buckets {
            windows.extend(
                ["primary", "secondary"]
                    .iter()
                    .filter_map(|key| window(bucket, &bucket[key], id)),
            );
        }
    }
    let reset = &raw["rateLimitResetCredits"];
    let reset_credits = reset["availableCount"]
        .as_i64()
        .filter(|n| *n >= 0)
        .map(|count| {
            // null 表示上游只提供数量；空数组才表示已提供明细且没有可用卡。
            let details = reset["credits"].as_array().map(|rows| {
                rows.iter().filter(|row| row.is_object()).map(|row| json!({
            "title": text(&row["title"]), "description": text(&row["description"]),
            "status": text(&row["status"]), "grantedAt": positive(&row["grantedAt"]),
            "expiresAt": positive(&row["expiresAt"])
        })).collect::<Vec<_>>()
            });
            json!({"availableCount":count,"credits":details})
        });
    let credits = main["credits"].as_object().map(|_| {
        json!({
            "balance":text(&main["credits"]["balance"]),
            "hasCredits":main["credits"]["hasCredits"].as_bool(),
            "unlimited":main["credits"]["unlimited"].as_bool()
        })
    });
    Ok(
        json!({"planType":text(&main["planType"]),"weekly":weekly,"windows":windows,
        "resetCredits":reset_credits,"credits":credits,
        "updatedAt":SystemTime::now().duration_since(UNIX_EPOCH).unwrap_or_default().as_secs()}),
    )
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn selects_week_by_duration_and_whitelists_private_fields() {
        let raw = json!({"accountId":"private","secret":"token",
            "rateLimits":{"secondary":{"usedPercent":99,"windowDurationMins":10080}},
            "rateLimitsByLimitId":{"codex":{"planType":"plus","primary":{"usedPercent":22,"windowDurationMins":10080,"resetsAt":1900000000},"secondary":{"usedPercent":4,"windowDurationMins":300}},
                "special":{"limitName":"独立额度","primary":{"usedPercent":55,"windowDurationMins":60}}},
            "rateLimitResetCredits":{"availableCount":2,"credits":[{"id":"private-card","title":"重置卡","status":"available","expiresAt":1900000000,"secret":"token"}]}});
        let result = project(&raw).unwrap();
        assert_eq!(result["weekly"]["remainingPercent"], 78);
        assert_eq!(result["windows"].as_array().unwrap().len(), 3);
        assert_eq!(result["resetCredits"]["availableCount"], 2);
        assert!(!result.to_string().contains("private"));
        assert!(!result.to_string().contains("token"));
    }

    #[test]
    fn missing_zero_and_clamped_values_stay_distinct() {
        let missing = project(
            &json!({"rateLimits":{"primary":{"usedPercent":120,"windowDurationMins":10080}}}),
        )
        .unwrap();
        assert_eq!(missing["weekly"]["remainingPercent"], 0);
        assert!(missing["weekly"]["resetsAt"].is_null());
        assert!(missing["resetCredits"].is_null());
        let zero = project(&json!({"rateLimits":{"secondary":{"usedPercent":-8,"windowDurationMins":300}},"rateLimitResetCredits":{"availableCount":0,"credits":[]}})).unwrap();
        assert!(zero["weekly"].is_null());
        assert_eq!(zero["windows"][0]["remainingPercent"], 100);
        assert_eq!(zero["resetCredits"]["availableCount"], 0);
        assert_eq!(zero["resetCredits"]["credits"], json!([]));
        let count_only =
            project(&json!({"rateLimits":{},"rateLimitResetCredits":{"availableCount":3}}))
                .unwrap();
        assert!(count_only["resetCredits"]["credits"].is_null());
        assert!(project(&json!({})).is_err());
    }
}
