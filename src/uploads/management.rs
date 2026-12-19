//! 两端原生设置共享的附件管理。窗口仅投递命令和读取快照，磁盘扫描、RPC 和删除
//! 均在主机工作线程执行。只有当前服务持有上传仓库和共享连接，停止服务即停止清理。
use super::{matches_upload, validate_id, validate_name, StoredUpload, UploadStore};
use crate::{attachments::canonical_local, bridge::Bridge, storage::write_json};
use serde::{Deserialize, Serialize};
use std::{
    collections::BTreeMap,
    fs, io,
    path::Path,
    sync::Arc,
    time::{Duration, SystemTime},
};
use tokio::{
    sync::{mpsc, watch},
    task::JoinHandle,
};

const DAY: Duration = Duration::from_secs(24 * 60 * 60);

#[derive(Clone, Copy, Deserialize)]
#[serde(tag = "command", rename_all = "camelCase")]
pub enum UploadCommand {
    Refresh,
    Retain { days: u16 },
    Clear { revision: u64 },
}

#[derive(Clone, Serialize)]
#[serde(rename_all = "camelCase")]
pub struct UploadStatus {
    pub directory: String,
    pub revision: u64,
    pub days: u16,
    pub summary: String,
    pub message: String,
    pub busy: bool,
    pub can_clear: bool,
}

impl Default for UploadStatus {
    fn default() -> Self {
        Self {
            directory: String::new(),
            revision: 0,
            days: 0,
            summary: "服务未就绪".into(),
            message: "请先启动主机服务，再管理本机附件。".into(),
            busy: false,
            can_clear: false,
        }
    }
}

pub struct UploadManager {
    commands: mpsc::Sender<UploadCommand>,
    status: watch::Receiver<UploadStatus>,
}

impl UploadManager {
    pub(crate) fn start(store: Arc<UploadStore>, bridge: Arc<Bridge>) -> (Self, JoinHandle<()>) {
        Self::with_timer(store, bridge, tokio::time::interval(DAY))
    }

    fn with_timer(
        store: Arc<UploadStore>,
        bridge: Arc<Bridge>,
        mut timer: tokio::time::Interval,
    ) -> (Self, JoinHandle<()>) {
        let (commands, mut requests) = mpsc::channel(1);
        let view = UploadStatus {
            directory: canonical_local(store.directory.clone()).unwrap_or_default(),
            summary: "正在统计…".into(),
            message: String::new(),
            ..UploadStatus::default()
        };
        let (updates, status) = watch::channel(view.clone());
        let task = tokio::spawn(async move {
            let mut worker = Worker {
                store,
                bridge,
                view,
                preview: Vec::new(),
            };
            // interval 第一次立即触发，补做关机期间到期的清理。休眠唤醒最多补做一次。
            timer.set_missed_tick_behavior(tokio::time::MissedTickBehavior::Skip);
            loop {
                let action = tokio::select! {
                    Some(command) = requests.recv() => Some(command),
                    _ = timer.tick() => None,
                };
                worker.process(action, &updates).await;
            }
        });
        (Self { commands, status }, task)
    }

    /// 控件得到即时忙碌状态，防止连续点击重复排队。服务停止后旧通道不能控制新服务。
    pub fn request(&mut self, command: UploadCommand) -> UploadStatus {
        let mut view = self.status.borrow_and_update().clone();
        if self.commands.is_closed() {
            return UploadStatus::default();
        }
        if !view.busy {
            // 队列已满时已有操作会发布结果，窗口继续保持忙碌，不能重复提交。
            if let Err(mpsc::error::TrySendError::Closed(_)) = self.commands.try_send(command) {
                return UploadStatus::default();
            }
            view.busy = true;
            view.message = "正在处理…".into();
        }
        view
    }

    pub fn changed(&mut self) -> Option<UploadStatus> {
        self.status
            .has_changed()
            .ok()?
            .then(|| self.status.borrow_and_update().clone())
    }
}

/// 定时任务与用户操作共用一个串行队列和一份快照。预览只留在后台，窗口收到的
/// 是汇总和版本号，既不复制附件内容，也不让过时的确认框授权清理一批新文件。
struct Worker {
    store: Arc<UploadStore>,
    bridge: Arc<Bridge>,
    view: UploadStatus,
    preview: Vec<FileEntry>,
}

impl Worker {
    async fn process(
        &mut self,
        action: Option<UploadCommand>,
        updates: &watch::Sender<UploadStatus>,
    ) {
        let policy = self.store.directory.with_file_name("upload-retention.json");
        // 保留期与连接口令分开保存，切换无需重启。写入失败时绝不能按新选项删除。
        if let Some(UploadCommand::Retain { days }) = action {
            if !valid_days(days)
                || write_json(&policy, &serde_json::json!({"days":days}))
                    .await
                    .is_err()
            {
                self.view.message = "保留设置未保存，请检查运行目录的写入权限。".into();
                updates.send_replace(self.view.clone());
                return;
            }
        }
        let saved = retention(&policy).await;
        if let Some(UploadCommand::Retain { days }) = action {
            if saved != Some(days) {
                self.view.message = "无法确认保留设置，未清理。请刷新后重试。".into();
                updates.send_replace(self.view.clone());
                return;
            }
        }
        self.view.days = saved.unwrap_or_default();
        if action.is_none() && self.view.days == 0 {
            // 默认永久保留。未打开管理页时，连历史上传目录也不需要遍历。
            if saved.is_none() {
                self.view.message = "保留设置无法读取，已暂停自动清理。".into();
                updates.send_replace(self.view.clone());
            }
            return;
        }
        self.view.busy = true;
        self.view.message = "正在检查附件…".into();
        updates.send_replace(self.view.clone());
        self.view.message = match action {
            Some(UploadCommand::Clear { revision }) if revision != self.view.revision => {
                "统计已变化，请核对后再清理。".into()
            }
            Some(UploadCommand::Clear { .. }) => {
                // 只处理上次显示过的集合，确认期间新到的文件不在其中。
                let files = std::mem::take(&mut self.preview);
                cleanup(&self.store, &self.bridge, files, 0, SystemTime::now())
                    .await
                    .describe()
            }
            _ if saved.is_none() => "保留设置无法读取，已暂停自动清理。".into(),
            Some(UploadCommand::Refresh) => String::new(),
            _ if self.view.days == 0 => "已设为永久保留。".into(),
            _ => match scan(&self.store.directory).await {
                Ok(index) => cleanup(
                    &self.store,
                    &self.bridge,
                    index.files,
                    self.view.days,
                    SystemTime::now(),
                )
                .await
                .describe(),
                Err(_) => "无法检查附件，未清理。".into(),
            },
        };
        self.refresh().await;
        self.view.busy = false;
        updates.send_replace(self.view.clone());
    }

    async fn refresh(&mut self) {
        self.view.revision += 1;
        match scan(&self.store.directory).await {
            Ok(index) => {
                self.preview = index.files;
                let size = self
                    .preview
                    .iter()
                    .fold(0u64, |total, file| total.saturating_add(file.size));
                self.view.summary = format!("{} 个附件 · {}", self.preview.len(), size_text(size));
                self.view.can_clear = !self.preview.is_empty();
                if index.invalid != 0 {
                    self.view
                        .message
                        .push_str(&format!("另有 {} 条异常记录已跳过。", index.invalid));
                }
            }
            Err(_) => {
                self.preview.clear();
                self.view.can_clear = false;
                self.view.summary = "无法统计附件".into();
                self.view.message = "请检查上传目录和读取权限，或稍后重试。".into();
            }
        }
    }
}

fn valid_days(days: u16) -> bool {
    matches!(days, 0 | 7 | 30 | 90)
}

/// 旧版本没有策略文件，按永久保留处理。损坏、未知或不可读的配置一律禁止自动删除。
async fn retention(path: &Path) -> Option<u16> {
    #[derive(Deserialize)]
    struct Policy {
        days: u16,
    }
    match tokio::fs::read(path).await {
        Ok(data) => {
            let days = serde_json::from_slice::<Policy>(&data).ok()?.days;
            valid_days(days).then_some(days)
        }
        Err(e) if e.kind() == io::ErrorKind::NotFound => Some(0),
        Err(_) => None,
    }
}

fn size_text(bytes: u64) -> String {
    let mut size = bytes as f64;
    for unit in ["B", "KiB", "MiB", "GiB", "TiB"] {
        if size < 1024.0 || unit == "TiB" {
            return if unit == "B" {
                format!("{bytes} B")
            } else {
                format!("{size:.2} {unit}")
            };
        }
        size /= 1024.0;
    }
    unreachable!()
}

#[derive(PartialEq)]
struct FileEntry {
    id: String,
    thread: String,
    name: String,
    size: u64,
    sha256: String,
    uploaded: SystemTime,
    modified: SystemTime,
    // Unix 打开的文件仍能被替换或改写，设备、inode 和状态变化时间用于删除前复查。
    #[cfg(unix)]
    identity: (u64, u64, i64, i64),
}

#[cfg(unix)]
fn identity(info: &fs::Metadata) -> (u64, u64, i64, i64) {
    use std::os::unix::fs::MetadataExt;
    (info.dev(), info.ino(), info.ctime(), info.ctime_nsec())
}

#[derive(Default)]
struct Index {
    files: Vec<FileEntry>,
    invalid: usize,
}

/// macOS 符号链接和 Windows 联接点均可把看似普通的子目录指向仓库外。
/// 只接受原始目录和普通文件，拒绝沿链接检查或删除目标。
fn metadata(path: &Path) -> io::Result<fs::Metadata> {
    let info = fs::symlink_metadata(path)?;
    #[cfg(windows)]
    {
        use std::os::windows::fs::MetadataExt;
        use windows_sys::Win32::Storage::FileSystem::FILE_ATTRIBUTE_REPARSE_POINT;
        if info.file_attributes() & FILE_ATTRIBUTE_REPARSE_POINT != 0 {
            return Err(io::ErrorKind::InvalidData.into());
        }
    }
    if info.is_symlink() {
        return Err(io::ErrorKind::InvalidData.into());
    }
    Ok(info)
}

/// 元数据只用作交叉核对，绝不直接对 JSON 中的绝对路径执行删除。旧版同样先发布
/// 正文再原子写入记录，因此记录修改时间可兼容新旧附件，也不会被预览或下载刷新。
fn inspect(root: &Path, id: &str) -> Option<FileEntry> {
    validate_id(id).ok()?;
    let record = root.join(format!("{id}.json"));
    let info = metadata(&record).ok()?;
    if !info.is_file() || info.len() > 64 * 1024 {
        return None;
    }
    let StoredUpload {
        attachment: saved,
        sha256,
    } = serde_json::from_slice(&fs::read(record).ok()?).ok()?;
    // 统计只检查上传时保存的摘要格式。将摘要纳入预览快照，防止确认后换掉记录，
    // 也避免用户每次打开或刷新管理页都要读完所有附件正文。
    if sha256.len() != 64
        || !sha256
            .bytes()
            .all(|b| b.is_ascii_hexdigit() && !b.is_ascii_uppercase())
    {
        return None;
    }
    let folder = root.join(id);
    if saved.id != id
        || saved.thread_id.is_empty()
        || validate_name(&saved.name).is_err()
        || !metadata(&folder).ok()?.is_dir()
    {
        return None;
    }
    let file = folder.join(&saved.name);
    let body = metadata(&file).ok()?;
    if !body.is_file()
        || canonical_local(fs::canonicalize(&file).ok()?).ok()? != saved.path
        || body.len() != saved.size
    {
        return None;
    }
    Some(FileEntry {
        id: saved.id,
        thread: saved.thread_id,
        name: saved.name,
        size: saved.size,
        sha256,
        uploaded: info.modified().ok()?,
        modified: body.modified().ok()?,
        #[cfg(unix)]
        identity: identity(&body),
    })
}

/// 只读取已经核对过的仓库内路径，不以记录中的绝对路径打开文件。无法打开、
/// 读到一半失败、文件被替换或摘要不符时，一律保留正文和上传记录。
async fn verified_body(root: &Path, file: &FileEntry) -> Option<tokio::fs::File> {
    if !metadata(root).ok()?.is_dir() || inspect(root, &file.id).as_ref() != Some(file) {
        return None;
    }
    let mut options = tokio::fs::OpenOptions::new();
    options.read(true);
    #[cfg(windows)]
    {
        use windows_sys::Win32::Storage::FileSystem::{
            FILE_FLAG_OPEN_REPARSE_POINT, FILE_SHARE_READ,
        };
        // 允许其他读取，拒绝并发写入或换名，直到最终检查完成、即将删除时才释放句柄。
        options
            .share_mode(FILE_SHARE_READ)
            .custom_flags(FILE_FLAG_OPEN_REPARSE_POINT);
    }
    #[cfg(unix)]
    options.custom_flags(libc::O_NOFOLLOW | libc::O_NONBLOCK);
    let mut body = options
        .open(root.join(&file.id).join(&file.name))
        .await
        .ok()?;
    let info = body.metadata().await.ok()?;
    if !info.is_file() || info.len() != file.size || info.modified().ok()? != file.modified {
        return None;
    }
    #[cfg(unix)]
    if identity(&info) != file.identity {
        return None;
    }
    matches_upload(&mut body, file.size, &file.sha256)
        .await
        .ok()?
        .then_some(body)
}

/// 一次阻塞任务完成一批小文件的元数据读取，避免在 UI 线程遍历数千条记录。
/// 只辨认已发布的编号记录，忽略半成品、其他软件的文件和用户放入的子目录。
async fn scan(root: &Path) -> io::Result<Index> {
    let root = root.to_owned();
    tokio::task::spawn_blocking(move || {
        if !metadata(&root)?.is_dir() || fs::canonicalize(&root)? != root {
            return Err(io::ErrorKind::InvalidData.into());
        }
        let mut index = Index::default();
        for item in fs::read_dir(&root)? {
            let name = item?.file_name();
            let Some(id) = name.to_str().and_then(|name| name.strip_suffix(".json")) else {
                continue;
            };
            if validate_id(id).is_err() {
                continue;
            }
            match inspect(&root, id) {
                Some(file) => index.files.push(file),
                None => index.invalid += 1,
            }
        }
        Ok(index)
    })
    .await?
}

#[derive(Default)]
struct Report {
    removed: usize,
    bytes: u64,
    skipped: usize,
    failed: usize,
}

impl Report {
    fn describe(&self) -> String {
        let mut result = format!(
            "已清理 {} 个附件，释放 {}。",
            self.removed,
            size_text(self.bytes)
        );
        if self.skipped > 0 {
            result.push_str(&format!(
                "已保护 {} 个使用中、已变更或状态不明的附件。",
                self.skipped
            ));
        }
        if self.failed > 0 {
            result.push_str(&format!("{} 项未完全清理，请检查权限。", self.failed));
        }
        result
    }
}

/// 按会话合并只读检查。每批限制数量，减少占用发送锁的时间，也能及时察觉桌面新任务。
async fn cleanup(
    store: &UploadStore,
    bridge: &Bridge,
    files: Vec<FileEntry>,
    days: u16,
    now: SystemTime,
) -> Report {
    let mut report = Report::default();
    let mut groups = BTreeMap::<String, Vec<FileEntry>>::new();
    for file in files {
        if !now
            .duration_since(file.uploaded)
            .is_ok_and(|age| age >= DAY * u32::from(days))
        {
            continue;
        }
        if file.modified > file.uploaded {
            report.skipped += 1;
            continue;
        }
        groups.entry(file.thread.clone()).or_default().push(file);
    }
    for (thread, files) in groups {
        for batch in files.chunks(32) {
            // 大文件校验可能耗时，先在发送锁和上传发布锁之外逐个读取。每批最多
            // 保留 32 个读句柄，校验结束后再向桌面查询当前状态，避免沿用旧的空闲结果。
            let root = &store.directory;
            let mut verified = Vec::new();
            for file in batch {
                if let Some(body) = verified_body(root, file).await {
                    verified.push((file, body));
                } else {
                    report.skipped += 1;
                }
            }
            if verified.is_empty() {
                continue;
            }
            let Some(_idle) = bridge.idle_for_cleanup(&thread).await else {
                report.skipped += verified.len();
                continue;
            };
            // 与最终发布和上传重试互斥。批次内再次核对记录及正文，绝不递归删除目录，
            // 即使目录里多了用户自己的资料，也只移除实际上传的那个文件和对应记录。
            // 不等待正在写入的上传，避免持有会话锁期间阻塞用户发送或沿用过时的空闲状态。
            let Ok(_publishing) = store.writing.try_lock() else {
                report.skipped += verified.len();
                continue;
            };
            for (file, body) in verified {
                if metadata(root).is_err() || inspect(root, &file.id).as_ref() != Some(file) {
                    report.skipped += 1;
                    continue;
                }
                let folder = root.join(&file.id);
                // Windows 需要先释放拒绝删除共享的句柄。复查和删除之间不再等待异步操作。
                drop(body);
                if fs::remove_file(folder.join(&file.name)).is_err() {
                    report.failed += 1;
                    continue;
                }
                report.removed += 1;
                report.bytes = report.bytes.saturating_add(file.size);
                if fs::remove_file(root.join(format!("{}.json", file.id))).is_err() {
                    report.failed += 1;
                }
                let _ = fs::remove_dir(folder);
            }
        }
    }
    report
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::rpc::test_support::mock;
    use serde_json::{json, Value};

    /// 只用临时目录、合成时间和本机回环模拟服务，绝不连接机器上的真实 Codex 实例。
    async fn fixture() -> (
        tempfile::TempDir,
        Arc<UploadStore>,
        Arc<Bridge>,
        JoinHandle<()>,
    ) {
        let temp = tempfile::tempdir().unwrap();
        let store = UploadStore::open(temp.path().into()).await.unwrap();
        let (rpc, _, _, server) = mock(|method, params| match method {
            "thread/read" => {
                assert_eq!(params["includeTurns"], false);
                let id = &params["threadId"];
                let status = match id.as_str().unwrap() {
                    "running" => "active",
                    "idle" => "idle",
                    "old" => "notLoaded",
                    "unknown" => "unknown",
                    _ => return json!({"error":{"code":-1,"message":"not found"}}),
                };
                json!({"result":{"thread":{"id":id, "status":{"type":status}}}})
            }
            _ => panic!("清理不应恢复会话或启动任务：{method}"),
        })
        .await;
        (temp, store, Bridge::new(rpc), server)
    }

    async fn add(store: &UploadStore, number: usize, thread: &str, age: u32) -> std::path::PathBuf {
        let id = format!("{number:032x}");
        let item = store
            .put(thread, &id, "说明.txt", false, b"abc")
            .await
            .unwrap();
        let file = std::path::PathBuf::from(item.path);
        let time = SystemTime::now() - DAY * age;
        for path in [&file, &store.directory.join(format!("{id}.json"))] {
            fs::File::options()
                .write(true)
                .open(path)
                .unwrap()
                .set_modified(time)
                .unwrap();
        }
        file
    }

    async fn completed(manager: &mut UploadManager) -> UploadStatus {
        tokio::time::timeout(Duration::from_secs(5), async {
            loop {
                manager.status.changed().await.unwrap();
                let view = manager.status.borrow_and_update().clone();
                if !view.busy {
                    return view;
                }
            }
        })
        .await
        .expect("管理操作未完成")
    }

    #[tokio::test]
    async fn manual_clear_only_removes_confirmed_idle_uploads() {
        let (_temp, store, bridge, server) = fixture().await;
        let idle = add(&store, 1, "idle", 0).await;
        let old = add(&store, 2, "old", 100).await;
        let active = add(&store, 3, "running", 100).await;
        let unknown = add(&store, 4, "unknown", 100).await;
        let missing = add(&store, 5, "missing", 100).await;
        let private = idle.with_file_name("我自己的资料");
        fs::write(&private, "保留").unwrap();
        let part = store.directory.join(".upload-example.part");
        fs::write(&part, "未完成").unwrap();
        let (mut manager, task) = UploadManager::start(store.clone(), bridge);
        manager.request(UploadCommand::Refresh);
        let view = completed(&mut manager).await;
        assert_eq!(view.summary, "5 个附件 · 15 B");
        assert_eq!(view.days, 0);
        assert!(view.can_clear);
        let later = add(&store, 6, "idle", 0).await;
        manager.request(UploadCommand::Clear {
            revision: view.revision,
        });
        let result = completed(&mut manager).await;
        assert_eq!(result.summary, "4 个附件 · 12 B");
        assert!(result.message.contains("释放 6 B"));
        assert!(result.message.contains("已保护 3 个"));
        assert!(!idle.exists() && !old.exists());
        assert!(!old.parent().unwrap().exists());
        assert!(!store.directory.join(format!("{:032x}.json", 1)).exists());
        for kept in [active, unknown, missing, part, private, later] {
            assert!(kept.exists());
        }
        manager.request(UploadCommand::Clear {
            revision: view.revision,
        });
        let stale = completed(&mut manager).await;
        assert!(stale.message.contains("统计已变化"));
        assert_eq!(stale.summary, result.summary);
        task.abort();
        server.abort();
    }

    #[tokio::test]
    async fn cleanup_keeps_replaced_content_with_original_size_and_time() {
        let (_temp, store, bridge, server) = fixture().await;
        // 模拟复制工具保留旧修改时间。手动清理使用替换前的预览，自动清理则在
        // 替换后扫描；两条路径都不能仅凭长度和时间戳把新正文当成上传原件。
        for (number, days) in [(1, 0), (2, 30)] {
            let file = add(&store, number, "idle", 31).await;
            let id = format!("{number:032x}");
            let record = store.directory.join(format!("{id}.json"));
            let original = fs::read(&record).unwrap();
            let before = inspect(&store.directory, &id).unwrap();
            fs::write(&file, b"xyz").unwrap();
            fs::File::options()
                .write(true)
                .open(&file)
                .unwrap()
                .set_modified(before.modified)
                .unwrap();
            let after = inspect(&store.directory, &id).unwrap();
            assert_eq!((before.size, before.modified), (after.size, after.modified));
            let candidate = if days == 0 { before } else { after };
            let report = cleanup(&store, &bridge, vec![candidate], days, SystemTime::now()).await;
            assert_eq!((report.removed, report.bytes, report.skipped), (0, 0, 1));
            assert_eq!(fs::read(&file).unwrap(), b"xyz");
            assert_eq!(fs::read(&record).unwrap(), original);
        }
        server.abort();
    }

    #[tokio::test]
    async fn cleanup_requires_valid_and_unchanged_upload_digest() {
        let (_temp, store, bridge, server) = fixture().await;
        let file = add(&store, 1, "idle", 31).await;
        let id = format!("{:032x}", 1);
        let record = store.directory.join(format!("{id}.json"));
        let mut saved: Value = serde_json::from_slice(&fs::read(&record).unwrap()).unwrap();
        // 旧记录缺少摘要、长度错误或包含非十六进制字符时，不能进入可清理集合。
        let original = saved.as_object_mut().unwrap().remove("sha256").unwrap();
        fs::write(&record, saved.to_string()).unwrap();
        assert_eq!(scan(&store.directory).await.unwrap().invalid, 1);
        for invalid in [String::new(), "0".repeat(63), "g".repeat(64)] {
            saved["sha256"] = json!(invalid);
            fs::write(&record, saved.to_string()).unwrap();
            assert!(inspect(&store.directory, &id).is_none());
        }

        // 预览时记录里是格式正确的错误摘要。随后即使恢复正确摘要和原时间，
        // 也必须要求重新统计，旧确认不能删除与其快照不一致的记录。
        saved["sha256"] = json!("0".repeat(64));
        fs::write(&record, saved.to_string()).unwrap();
        let preview = inspect(&store.directory, &id).unwrap();
        saved["sha256"] = original;
        fs::write(&record, saved.to_string()).unwrap();
        fs::File::options()
            .write(true)
            .open(&record)
            .unwrap()
            .set_modified(preview.uploaded)
            .unwrap();
        let report = cleanup(&store, &bridge, vec![preview], 0, SystemTime::now()).await;
        assert_eq!((report.removed, report.skipped), (0, 1));
        assert!(file.exists() && record.exists());
        server.abort();
    }

    #[tokio::test]
    async fn cleanup_checks_last_chunk_and_only_counts_verified_bytes() {
        let (_temp, store, bridge, server) = fixture().await;
        let intact = add(&store, 1, "idle", 31).await;
        let id = format!("{:032x}", 2);
        let mut data = vec![0u8; 64 * 1024 + 1];
        let upload = store
            .put("idle", &id, "文档.bin", false, &data)
            .await
            .unwrap();
        let file = Path::new(&upload.path);
        let time = fs::metadata(file).unwrap().modified().unwrap();
        // 第一块内容完全相同，只有最后一个字节不同。同批另一项必须照常清理。
        *data.last_mut().unwrap() = 1;
        fs::write(file, &data).unwrap();
        fs::File::options()
            .write(true)
            .open(file)
            .unwrap()
            .set_modified(time)
            .unwrap();
        let index = scan(&store.directory).await.unwrap();
        let report = cleanup(&store, &bridge, index.files, 0, SystemTime::now()).await;
        assert_eq!((report.removed, report.bytes, report.skipped), (1, 3, 1));
        assert!(!intact.exists() && store.directory.join(format!("{id}.json")).exists());
        assert_eq!(fs::read(file).unwrap(), data);
        server.abort();
    }

    #[cfg(windows)]
    #[tokio::test]
    async fn windows_cleanup_keeps_upload_when_body_cannot_be_read() {
        use std::os::windows::fs::OpenOptionsExt;
        let (_temp, store, bridge, server) = fixture().await;
        let file = add(&store, 1, "idle", 31).await;
        let index = scan(&store.directory).await.unwrap();
        // 允许其他进程删除，但禁止读取。仅依赖 remove_file 失败不能保护这份附件。
        let lock = fs::File::options()
            .read(true)
            .share_mode(windows_sys::Win32::Storage::FileSystem::FILE_SHARE_DELETE)
            .open(&file)
            .unwrap();
        let report = cleanup(&store, &bridge, index.files, 30, SystemTime::now()).await;
        drop(lock);
        assert_eq!((report.removed, report.skipped, report.failed), (0, 1, 0));
        assert_eq!(fs::read(file).unwrap(), b"abc");
        assert!(store.directory.join(format!("{:032x}.json", 1)).exists());
        server.abort();
    }

    #[tokio::test]
    async fn automatic_expiry_respects_boundaries_and_protects_changed_files() {
        let (_temp, store, bridge, server) = fixture().await;
        let exact = add(&store, 1, "idle", 7).await;
        let recent = add(&store, 2, "idle", 6).await;
        let changed = add(&store, 3, "idle", 30).await;
        let active = add(&store, 4, "running", 30).await;
        let replaced = add(&store, 5, "idle", 30).await;
        fs::write(&changed, "xyz").unwrap();
        let index = scan(&store.directory).await.unwrap();
        let boundary = index
            .files
            .iter()
            .find(|f| f.id == format!("{:032x}", 1))
            .unwrap()
            .uploaded
            + DAY * 7;
        fs::write(&replaced, "扫描后已被替换").unwrap();
        let report = cleanup(&store, &bridge, index.files, 7, boundary).await;
        assert_eq!((report.removed, report.bytes, report.skipped), (1, 3, 3));
        assert!(
            !exact.exists()
                && recent.exists()
                && changed.exists()
                && active.exists()
                && replaced.exists()
        );
        server.abort();
    }

    #[tokio::test]
    async fn retention_is_opt_in_persistent_and_applied_at_startup_and_on_timer() {
        let (temp, store, bridge, server) = fixture().await;
        let policy = temp.path().join("upload-retention.json");
        let old = add(&store, 1, "old", 100).await;
        assert_eq!(retention(&policy).await, Some(0));
        for data in ["{", r#"{"days":-1}"#, r#"{"days":8}"#, r#"{"days":"7"}"#] {
            fs::write(&policy, data).unwrap();
            assert_eq!(retention(&policy).await, None);
        }
        let (mut manager, task) = UploadManager::start(store.clone(), bridge.clone());
        let invalid = completed(&mut manager).await;
        assert!(invalid.message.contains("已暂停") && old.exists());
        manager.request(UploadCommand::Retain { days: 90 });
        let enabled = completed(&mut manager).await;
        assert_eq!(enabled.days, 90);
        assert_eq!(retention(&policy).await, Some(90));
        assert!(!old.exists() && !enabled.can_clear);
        manager.request(UploadCommand::Retain { days: 1 });
        let failed = completed(&mut manager).await;
        assert!(failed.message.contains("未保存"));
        assert_eq!(retention(&policy).await, Some(90));
        task.abort();
        let _ = task.await;
        let on_start = add(&store, 2, "idle", 91).await;
        let retained = add(&store, 3, "idle", 89).await;
        // 仅缩短调度间隔，过期计算仍然按真实的 24 小时一天执行。
        let (mut manager, task) = UploadManager::with_timer(
            store.clone(),
            bridge,
            tokio::time::interval(Duration::from_millis(200)),
        );
        let first = completed(&mut manager).await;
        assert_eq!(first.days, 90);
        assert!(!on_start.exists() && retained.exists());
        let periodic = add(&store, 4, "idle", 100).await;
        let _ = completed(&mut manager).await;
        assert!(!periodic.exists() && retained.exists());
        manager.request(UploadCommand::Retain { days: 0 });
        let disabled = completed(&mut manager).await;
        assert_eq!(disabled.days, 0);
        assert_eq!(retention(&policy).await, Some(0));
        let forever = add(&store, 5, "idle", 100).await;
        tokio::time::sleep(Duration::from_millis(300)).await;
        assert!(forever.exists() && retained.exists());
        task.abort();
        server.abort();
    }

    #[tokio::test]
    async fn month_retention_skips_recent_and_active_uploads_and_survives_manual_clear() {
        let (temp, store, bridge, server) = fixture().await;
        let expired = add(&store, 1, "idle", 30).await;
        let recent = add(&store, 2, "idle", 29).await;
        let active = add(&store, 3, "running", 31).await;
        // 延后首次定时检查，保证这里观察到的是用户确认设置后立即执行的清理。
        let timer = tokio::time::interval_at(tokio::time::Instant::now() + DAY, DAY);
        let (mut manager, task) = UploadManager::with_timer(store, bridge, timer);
        manager.request(UploadCommand::Retain { days: 30 });
        let view = completed(&mut manager).await;
        assert_eq!(view.days, 30);
        assert_eq!(view.summary, "2 个附件 · 6 B");
        assert!(!expired.exists() && recent.exists() && active.exists());

        // 手动确认应允许移除尚未到期的空闲附件，但不能修改策略或清理运行中的任务。
        manager.request(UploadCommand::Clear {
            revision: view.revision,
        });
        let cleared = completed(&mut manager).await;
        assert_eq!(cleared.summary, "1 个附件 · 3 B");
        assert!(!recent.exists() && active.exists());
        let policy = temp.path().join("upload-retention.json");
        assert_eq!(retention(&policy).await, Some(30));
        task.abort();
        server.abort();
    }

    #[tokio::test]
    async fn publishing_uploads_and_unsaved_policies_cannot_trigger_deletion() {
        let (temp, store, bridge, server) = fixture().await;
        let file = add(&store, 1, "idle", 45).await;
        let index = scan(&store.directory).await.unwrap();
        let publishing = store.writing.lock().await;
        let report = tokio::time::timeout(
            Duration::from_secs(2),
            cleanup(&store, &bridge, index.files, 30, SystemTime::now()),
        )
        .await
        .expect("清理不应等待正在发布的上传");
        drop(publishing);
        assert_eq!((report.removed, report.skipped), (0, 1));
        assert!(file.exists());

        // 用同名目录模拟无法原子替换策略文件，失败的 30 天设置不得引发首次清理。
        fs::create_dir(temp.path().join("upload-retention.json")).unwrap();
        let (mut manager, task) = UploadManager::start(store, bridge);
        let _ = completed(&mut manager).await;
        manager.request(UploadCommand::Retain { days: 30 });
        let result = completed(&mut manager).await;
        assert_eq!(result.days, 0);
        assert!(result.message.contains("未保存") && file.exists());
        task.abort();
        server.abort();
    }

    #[tokio::test]
    async fn invalid_or_redirected_records_never_authorize_deletion() {
        let (temp, store, bridge, server) = fixture().await;
        let external = temp.path().join("original");
        fs::write(&external, "abc").unwrap();
        let first = add(&store, 1, "idle", 30).await;
        let second = add(&store, 2, "idle", 30).await;
        let record = store.directory.join(format!("{:032x}.json", 1));
        let mut saved: Value = serde_json::from_slice(&fs::read(&record).unwrap()).unwrap();
        saved["attachment"]["path"] = json!(external);
        fs::write(&record, saved.to_string()).unwrap();
        let malformed = store.directory.join(format!("{:032x}.json", 2));
        fs::write(malformed, "{").unwrap();
        let index = scan(&store.directory).await.unwrap();
        assert_eq!(index.invalid, 2);
        assert!(index.files.is_empty());
        let report = cleanup(&store, &bridge, index.files, 0, SystemTime::now()).await;
        assert_eq!(report.removed, 0);
        assert!(first.exists() && second.exists() && external.exists());
        server.abort();
    }

    #[cfg(windows)]
    #[tokio::test]
    async fn windows_junction_after_preview_protects_upload_and_record() {
        let (temp, store, bridge, server) = fixture().await;
        let file = add(&store, 1, "idle", 31).await;
        let index = scan(&store.directory).await.unwrap();
        assert_eq!(index.files.len(), 1);

        // 两端都在同一个临时目录内。模拟预览完成后，用户把附件子目录迁走，
        // 用目录联接保留旧路径。即使联接目标中的文件与原记录完全一致也要保护。
        let id = format!("{:032x}", 1);
        let folder = store.directory.join(&id);
        let moved = temp.path().join("outside");
        fs::rename(&folder, &moved).unwrap();
        let result = std::process::Command::new("cmd.exe")
            .current_dir(temp.path())
            .args([
                "/d",
                "/c",
                "mklink",
                "/J",
                &format!(r"uploads\{id}"),
                "outside",
            ])
            .output()
            .unwrap();
        assert!(result.status.success(), "创建测试联接点失败：{result:?}");
        assert!(file.is_file());
        assert_eq!(scan(&store.directory).await.unwrap().invalid, 1);
        let report = cleanup(&store, &bridge, index.files, 0, SystemTime::now()).await;
        assert_eq!((report.removed, report.skipped), (0, 1));
        fs::remove_dir(&folder).unwrap();
        assert_eq!(fs::read(moved.join("说明.txt")).unwrap(), b"abc");
        assert!(store.directory.join(format!("{id}.json")).is_file());
        server.abort();
    }

    #[cfg(unix)]
    #[tokio::test]
    async fn directory_link_swapped_after_preview_cannot_escape_upload_root() {
        use std::os::unix::fs::symlink;
        let (temp, store, bridge, server) = fixture().await;
        let file = add(&store, 1, "idle", 30).await;
        let index = scan(&store.directory).await.unwrap();
        let folder = file.parent().unwrap();
        let moved = temp.path().join("outside");
        fs::rename(folder, &moved).unwrap();
        symlink(&moved, folder).unwrap();
        assert_eq!(scan(&store.directory).await.unwrap().invalid, 1);
        let result = cleanup(&store, &bridge, index.files, 0, SystemTime::now()).await;
        assert_eq!(result.skipped, 1);
        assert!(file.exists());
        fs::rename(&store.directory, temp.path().join("elsewhere")).unwrap();
        symlink(&moved, &store.directory).unwrap();
        assert!(scan(&store.directory).await.is_err());
        server.abort();
    }
}
