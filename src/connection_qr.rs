//! 手机连接二维码的本地编码。二维码只携带既有登录链接，不增加远程配对接口。
//! 编码结果不保存明文链接；错误提示不回显其中的访问口令。

use qrcodegen::{QrCode, QrCodeEcc};

pub struct ConnectionQr(QrCode);

impl ConnectionQr {
    /// 回环和通配地址无法代表手机可访问的电脑，不能生成误导性的手机二维码。
    /// 同时限制协议、路径和 Token，保证生成的是现有 APP 能解析的服务根链接。
    pub fn new(link: &str) -> Result<Self, &'static str> {
        let url = url::Url::parse(link).map_err(|_| "连接地址无效，请重新选择地址。")?;
        if !matches!(url.scheme(), "http" | "https")
            || !url.username().is_empty()
            || url.password().is_some()
            || !matches!(url.path(), "" | "/" | "/index.html")
        {
            return Err("连接地址无效，请重新选择地址。");
        }
        let host = url.host().ok_or("连接地址缺少主机。")?;
        let local_only = match host {
            url::Host::Ipv4(ip) => ip.is_loopback() || ip.is_unspecified(),
            url::Host::Ipv6(ip) => ip.is_loopback() || ip.is_unspecified(),
            url::Host::Domain(name) => name.eq_ignore_ascii_case("localhost"),
        };
        if local_only {
            return Err(
                "当前地址仅供本机使用，请选择局域网或 VPN 地址。仅监听本机时需先修改连接配置。",
            );
        }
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
    fn qr_accepts_existing_links_and_changes_with_address_or_token() {
        let links = [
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
            "http://127.0.0.1:3210/#token=secret",
            "http://[::1]:3210/#token=secret",
            "http://0.0.0.0:3210/#token=secret",
            "http://localhost:3210/#token=secret",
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
