use serde_json::{json, Value};

/// 对外错误只包含业务说明，凭据和上游连接文件正文不进入 HTTP 响应。
/// uncertain 表示请求可能已被接受，操作台账必须保存为未知结果而不能自动重放。
#[derive(Debug, Clone)]
pub struct AppError {
    pub status: u16,
    pub message: String,
    pub code: String,
    pub uncertain: bool,
}

pub type Result<T> = std::result::Result<T, AppError>;

impl AppError {
    pub fn new(status: u16, message: impl Into<String>) -> Self {
        Self {
            status,
            message: message.into(),
            code: "REQUEST_FAILED".into(),
            uncertain: false,
        }
    }
    pub fn internal(message: impl Into<String>) -> Self {
        Self::new(500, message)
    }
    pub fn unknown(status: u16, message: impl Into<String>) -> Self {
        Self {
            status,
            message: message.into(),
            code: "RESULT_UNKNOWN".into(),
            uncertain: true,
        }
    }
    pub fn with_code(mut self, code: impl Into<String>) -> Self {
        self.code = code.into();
        self
    }
    pub fn json(&self) -> Value {
        json!({"error":self.message,"code":if self.uncertain {"RESULT_UNKNOWN"} else {&self.code}})
    }
}
impl std::fmt::Display for AppError {
    fn fmt(&self, f: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
        write!(f, "{}", self.message)
    }
}
impl std::error::Error for AppError {}
impl From<std::io::Error> for AppError {
    fn from(_: std::io::Error) -> Self {
        Self::internal("本机文件或进程操作失败，请检查访问权限。")
    }
}
impl From<serde_json::Error> for AppError {
    fn from(_: serde_json::Error) -> Self {
        Self::new(400, "JSON 数据格式无效。")
    }
}
