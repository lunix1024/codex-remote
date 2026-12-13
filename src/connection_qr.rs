//! 手机连接二维码的本地编码。二维码只携带既有登录链接，不增加远程配对接口。
//! 编码结果不保存明文链接；错误提示不回显其中的访问口令。

use qrcodegen::{QrCode, QrCodeEcc};

pub struct ConnectionQr(QrCode);

/// 将用户填写的对外地址规范化为服务根地址，明确保留其协议和对外端口。
/// 粘贴旧连接链接时移除查询与片段，避免把过期口令写入地址偏好或继续用于扫码。
pub fn normalize_access_address(input: &str) -> Result<String, &'static str> {
    let input = input.trim();
    let invalid = "请输入完整的 HTTP 或 HTTPS 地址，可包含对外端口。";
    let (scheme, _) = input.split_once("://").ok_or(invalid)?;
    if !matches!(scheme.to_ascii_lowercase().as_str(), "http" | "https")
        || input.chars().any(char::is_whitespace)
        || input.chars().any(char::is_control)
    {
        return Err(invalid);
    }
    let mut url = url::Url::parse(input).map_err(|_| invalid)?;
    if !url.has_host()
        || !url.username().is_empty()
        || url.password().is_some()
        || url.port() == Some(0)
    {
        return Err(invalid);
    }
    // App 以根地址访问 /api/。允许粘贴旧版 /index.html 链接，但只保留其来源，
    // 不把旧路径、查询参数或片段写进偏好，也不接受反向代理的任意路径前缀。
    if !matches!(url.path(), "" | "/" | "/index.html") {
        return Err("请使用域名根地址，并让反向代理把 / 转发到本机服务。");
    }
    url.set_path("/");
    url.set_query(None);
    url.set_fragment(None);
    Ok(url.into())
}

/// 自定义地址只替换访问入口，鉴权口令始终取自本轮服务实际生成的连接链接。
/// 使用表单编码保留中文、空格、加号等字符，口令继续位于片段中，不进入普通请求 URL。
pub fn custom_connection_link(input: &str, current_link: &str) -> Result<String, &'static str> {
    let base = normalize_access_address(input)?;
    let current =
        url::Url::parse(current_link).map_err(|_| "当前连接链接无效，请重新启动服务。")?;
    let token = connection_token(&current)?;
    let fragment = url::form_urlencoded::Serializer::new(String::new())
        .append_pair("token", &token)
        .finish();
    Ok(format!("{base}#{fragment}"))
}

/// 二维码与自定义入口共用严格的单口令规则，不静默挑选重复或空口令。
fn connection_token(url: &url::Url) -> Result<String, &'static str> {
    let tokens: Vec<_> = url
        .query_pairs()
        .chain(url::form_urlencoded::parse(
            url.fragment().unwrap_or("").as_bytes(),
        ))
        .filter(|(key, _)| key == "token")
        .collect();
    if tokens.len() != 1 || tokens[0].1.is_empty() {
        return Err("连接链接缺少有效口令，请重新启动服务。");
    }
    Ok(tokens[0].1.to_string())
}

impl ConnectionQr {
    /// 按选中的连接链接生成二维码，不推断回环地址、网卡或网络的可达性。
    /// 协议、路径和 Token 仍遵循现有连接格式，错误提示不回显口令。
    pub fn new(link: &str) -> Result<Self, &'static str> {
        let url = url::Url::parse(link).map_err(|_| "连接地址无效，请重新选择地址。")?;
        if !matches!(url.scheme(), "http" | "https")
            || !url.username().is_empty()
            || url.password().is_some()
            || !matches!(url.path(), "" | "/" | "/index.html")
        {
            return Err("连接地址无效，请重新选择地址。");
        }
        connection_token(&url)?;
        QrCode::encode_text(link, QrCodeEcc::Medium)
            .map(Self)
            .map_err(|_| "连接链接过长，无法生成二维码，请复制链接进行手动连接。")
    }

    pub fn size(&self) -> i32 {
        self.0.size()
    }

    pub fn module(&self, x: i32, y: i32) -> bool {
        self.0.get_module(x, y)
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn custom_addresses_preserve_external_protocol_host_and_port() {
        for (input, expected) in [
            (
                " https://remote.example.com ",
                "https://remote.example.com/",
            ),
            ("http://203.0.113.8:18080", "http://203.0.113.8:18080/"),
            (
                "https://remote.example.com:8443/index.html?token=old#token=older",
                "https://remote.example.com:8443/",
            ),
            ("http://[2001:db8::8]:18080/", "http://[2001:db8::8]:18080/"),
        ] {
            assert_eq!(normalize_access_address(input).unwrap(), expected);
            let link =
                custom_connection_link(input, "http://127.0.0.1:3210/#token=current").unwrap();
            assert_eq!(link, format!("{expected}#token=current"));
            assert!(ConnectionQr::new(&link).is_ok());
        }
    }

    #[test]
    fn custom_link_uses_new_service_token_and_encodes_it_once() {
        let token = "中文 +&#% password";
        let encoded = url::form_urlencoded::Serializer::new(String::new())
            .append_pair("token", token)
            .finish();
        let current = format!("http://127.0.0.1:3210/?{encoded}");
        let input = "https://remote.example.com/#token=stale";
        let link = custom_connection_link(input, &current).unwrap();
        let url = url::Url::parse(&link).unwrap();
        assert!(url.query().is_none());
        assert_eq!(connection_token(&url).unwrap(), token);
        assert!(!link.contains("stale"));
        let restarted =
            custom_connection_link(input, "http://127.0.0.1:4321/#token=restarted").unwrap();
        assert_eq!(restarted, "https://remote.example.com/#token=restarted");
    }

    #[test]
    fn invalid_custom_addresses_and_ambiguous_tokens_do_not_echo_secrets() {
        for input in [
            "remote.example.com",
            "https:remote.example.com",
            "ftp://remote.example.com",
            "http://user:secret@remote.example.com",
            "http://remote.example.com:0",
            "http://remote.example.com:65536",
            "http://remote.example.com/prefix?token=secret",
            "https://remote.\nexample.com",
            "https://remote.example.com/a b",
        ] {
            let error = normalize_access_address(input).unwrap_err();
            assert!(!error.contains("secret"));
        }
        for link in [
            "invalid",
            "http://localhost/",
            "http://localhost/#token=",
            "http://localhost/?token=one#token=secret",
        ] {
            assert!(custom_connection_link("https://remote.example.com", link).is_err());
        }
    }

    #[test]
    fn qr_accepts_existing_links_and_changes_with_address_or_token() {
        let links = [
            "http://127.0.0.1:3210/#token=secret-local",
            "http://[::1]:3210/#token=secret-ipv6",
            "http://0.0.0.0:3210/#token=secret-bind",
            "http://localhost:3210/#token=secret-localhost",
            "http://192.168.1.5:3210/#token=secret-a",
            "http://10.0.0.2:3210/#token=secret-a",
            "https://remote.example/#token=%E4%B8%AD%E6%96%87%26%2B%23%25",
            "https://[2001:db8::1]:3210/?token=secret-b",
        ];
        let fingerprints: Vec<Vec<bool>> = links
            .iter()
            .map(|link| {
                let qr = ConnectionQr::new(link).unwrap();
                (0..qr.size())
                    .flat_map(|y| (0..qr.size()).map(move |x| (x, y)))
                    .map(|(x, y)| qr.module(x, y))
                    .collect()
            })
            .collect();
        for pair in fingerprints.windows(2) {
            assert_ne!(pair[0], pair[1]);
        }
    }

    #[test]
    fn unusable_or_oversized_links_fail_without_echoing_secrets() {
        for link in [
            "ftp://192.168.1.1/#token=secret",
            "http://192.168.1.1/path#token=secret",
            "http://192.168.1.1/#token=",
            "http://192.168.1.1/?token=one#token=secret",
        ] {
            let error = ConnectionQr::new(link).err().unwrap();
            assert!(!error.contains("secret"));
        }
        let oversized = format!("http://192.168.1.1/#token={}", "a".repeat(5000));
        assert!(ConnectionQr::new(&oversized).is_err());
    }
}
