//! 桌面采样的回包只发给原连接。适配器和 HTTP 网关是两个独立进程，因此单独在
//! 回环地址上转交最小化的建议，既不往 app-server 注入消息，也不把正文写进运行目录。
//! 连接的生命周期跟随桌面适配器和当前 RPC 会话，任何故障都只会丢失可选建议。

use rand::{distributions::Alphanumeric, Rng};
use serde::{Deserialize, Serialize};
use std::{io, net::Ipv4Addr, time::Duration};
use subtle::ConstantTimeEq;
use tokio::{
    io::{AsyncReadExt, AsyncWriteExt},
    net::{TcpListener, TcpStream},
    sync::broadcast,
    task::{JoinHandle, JoinSet},
    time::{sleep, timeout},
};

const TIMEOUT: Duration = Duration::from_secs(3);
// 包含两个编号和 JSON 转义的余量。读取长度后先校验，再为正文分配内存。
const FRAME_LIMIT: usize = 24 * 1024;

#[derive(Clone, Debug, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase", deny_unknown_fields)]
pub struct Prediction {
    pub thread_id: String,
    pub source_turn_id: String,
    pub text: String,
}

impl Prediction {
    pub(crate) fn valid(&self) -> bool {
        [&self.thread_id, &self.source_turn_id].iter().all(|id| {
            !id.is_empty()
                && id.len() <= 256
                && !id.chars().any(|c| c.is_control() || c.is_whitespace())
        }) && self.text.len() <= 8192
            && !self.text.trim().is_empty()
            && !self
                .text
                .chars()
                .any(|c| c.is_control() && !matches!(c, '\n' | '\r' | '\t'))
    }
}

/// 地址固定为 IPv4 回环，记录中不允许指定任意远程主机。两端分别验证独立的随机
/// 凭据，误连旧端口的服务即使收到网关发出的前半段，也不能向手机伪造建议。
#[derive(Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct Endpoint {
    port: u16,
    token: String,
}

async fn verify(socket: &mut TcpStream, expected: &[u8]) -> io::Result<()> {
    let mut supplied = [0; 32];
    socket.read_exact(&mut supplied).await?;
    if !bool::from(expected.ct_eq(&supplied)) {
        return Err(io::ErrorKind::PermissionDenied.into());
    }
    Ok(())
}

impl Endpoint {
    pub(crate) fn valid(&self) -> bool {
        self.port != 0
            && self.token.len() == 64
            && self.token.bytes().all(|b| b.is_ascii_alphanumeric())
    }

    async fn connect(&self) -> io::Result<TcpStream> {
        let mut socket = TcpStream::connect((Ipv4Addr::LOCALHOST, self.port)).await?;
        let (client, server) = self.token.as_bytes().split_at(32);
        socket.write_all(client).await?;
        verify(&mut socket, server).await?;
        Ok(socket)
    }

    /// 只接收本次连接的新结果。连接断开后不回放，不发起采样或补取聊天记录。
    /// 由 RPC 会话持有这个 future，换代或停止时直接取消，不留下独立重连任务。
    pub(crate) async fn listen(
        endpoint: Option<Self>,
        publish: impl Fn(Prediction),
    ) -> std::convert::Infallible {
        let endpoint = match endpoint.filter(Self::valid) {
            Some(endpoint) => endpoint,
            // 兼容旧适配器。这个分支不发起连接，也不会使主循环空转。
            None => std::future::pending().await,
        };
        loop {
            if let Ok(Ok(mut socket)) = timeout(TIMEOUT, endpoint.connect()).await {
                while let Ok(length) = socket.read_u32().await {
                    if !(1..=FRAME_LIMIT).contains(&(length as usize)) {
                        break;
                    }
                    let mut bytes = vec![0; length as usize];
                    if !matches!(
                        timeout(TIMEOUT, socket.read_exact(&mut bytes)).await,
                        Ok(Ok(_))
                    ) {
                        break;
                    }
                    if let Ok(value) = serde_json::from_slice::<Prediction>(&bytes) {
                        if value.valid() {
                            publish(value);
                        }
                    }
                }
            }
            sleep(Duration::from_secs(2)).await;
        }
    }
}

pub(crate) struct Publisher {
    endpoint: Endpoint,
    outgoing: broadcast::Sender<Prediction>,
    task: JoinHandle<()>,
}

impl Publisher {
    pub(crate) async fn start() -> Option<Self> {
        let listener = TcpListener::bind((Ipv4Addr::LOCALHOST, 0)).await.ok()?;
        let endpoint = Endpoint {
            port: listener.local_addr().ok()?.port(),
            token: rand::rngs::OsRng
                .sample_iter(Alphanumeric)
                .take(64)
                .map(char::from)
                .collect(),
        };
        let (outgoing, _) = broadcast::channel(32);
        let sender = outgoing.clone();
        let token = endpoint.token.clone();
        let task = tokio::spawn(async move {
            // 正常情况下只有一个网关。给新旧进程交接和未完成的握手留少量空间；
            // 不让本机的半开连接无限占用任务，也不能让慢网关拖住桌面转发。
            let mut clients = JoinSet::new();
            loop {
                tokio::select! {
                    _ = clients.join_next(), if !clients.is_empty() => {}
                    accepted = listener.accept(), if clients.len() < 4 => {
                        let Ok((socket, _)) = accepted else {
                            sleep(Duration::from_millis(250)).await;
                            continue;
                        };
                        clients.spawn(serve(socket, token.clone(), sender.subscribe()));
                    }
                }
            }
        });
        Some(Self {
            endpoint,
            outgoing,
            task,
        })
    }

    pub(crate) fn endpoint(&self) -> &Endpoint {
        &self.endpoint
    }

    pub(crate) fn publish(&self, value: Prediction) {
        // 向已连接的网关尽力投递；网关未启动时直接丢弃，不保留未授权的历史副本。
        let _ = self.outgoing.send(value);
    }

    #[cfg(test)]
    pub(crate) fn subscribe_for_test(&self) -> broadcast::Receiver<Prediction> {
        self.outgoing.subscribe()
    }
}

impl Drop for Publisher {
    fn drop(&mut self) {
        // 取消监听循环也会释放 JoinSet，关闭所有旧连接。
        self.task.abort();
    }
}

async fn serve(
    mut socket: TcpStream,
    token: String,
    mut incoming: broadcast::Receiver<Prediction>,
) -> io::Result<()> {
    let (client, server) = token.as_bytes().split_at(32);
    timeout(TIMEOUT, async {
        verify(&mut socket, client).await?;
        socket.write_all(server).await
    })
    .await??;
    loop {
        // 鉴权之后是单向通道。及时回收已离线的网关，即使一直没有新的建议。
        let mut byte = [0];
        let value = tokio::select! {
            _ = socket.read(&mut byte) => return Ok(()),
            next = incoming.recv() => match next {
                Ok(value) => value,
                Err(_) => return Ok(()),
            }
        };
        let bytes = serde_json::to_vec(&value)?;
        timeout(TIMEOUT, async {
            socket.write_u32(bytes.len() as u32).await?;
            socket.write_all(&bytes).await
        })
        .await??;
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    fn suggestion(text: &str) -> Prediction {
        Prediction {
            thread_id: "会话".into(),
            source_turn_id: "turn-1".into(),
            text: text.into(),
        }
    }

    #[tokio::test]
    async fn local_channel_authenticates_both_peers_and_never_replays() {
        let publisher = Publisher::start().await.unwrap();
        let endpoint = publisher.endpoint();
        assert!(endpoint.valid());
        let mut wrong_client = endpoint.clone();
        wrong_client.token.replace_range(..32, &"_".repeat(32));
        let mut wrong_server = endpoint.clone();
        wrong_server.token.replace_range(32.., &"_".repeat(32));
        // 绕过本地格式检查，分别确认适配器拒绝错误的网关、网关拒绝错误的服务端。
        assert!(timeout(TIMEOUT, wrong_client.connect())
            .await
            .unwrap()
            .is_err());
        assert!(timeout(TIMEOUT, wrong_server.connect())
            .await
            .unwrap()
            .is_err());

        publisher.publish(suggestion("网关离线期间的旧结果"));
        let mut socket = timeout(TIMEOUT, endpoint.connect()).await.unwrap().unwrap();
        let current = suggestion("继续测试\n检查第二行");
        publisher.publish(current.clone());
        let received = timeout(TIMEOUT, async {
            let size = socket.read_u32().await.unwrap() as usize;
            assert!(size <= FRAME_LIMIT);
            let mut bytes = vec![0; size];
            socket.read_exact(&mut bytes).await.unwrap();
            serde_json::from_slice::<Prediction>(&bytes).unwrap()
        })
        .await
        .unwrap();
        assert_eq!(received, current);
        // 桌面结束后不能让监听端口和旧连接继续驻留。
        drop(publisher);
        assert_eq!(
            timeout(TIMEOUT, socket.read(&mut [0]))
                .await
                .unwrap()
                .unwrap(),
            0
        );
    }

    #[test]
    fn malformed_records_and_private_payloads_are_rejected() {
        let mut endpoint = Endpoint {
            port: 0,
            token: "a".repeat(64),
        };
        assert!(!endpoint.valid());
        endpoint.port = 1234;
        endpoint.token = "中".repeat(64);
        assert!(!endpoint.valid());
        assert!(!suggestion("  ").valid());
        assert!(!suggestion("异常\u{0000}控制符").valid());
        assert!(!suggestion(&"中".repeat(3000)).valid());
        assert!(serde_json::from_value::<Prediction>(serde_json::json!({
            "threadId":"thread","sourceTurnId":"turn","text":"正常","prompt":"额外字段"
        }))
        .is_err());
    }
}
