//! Windows 的 Dot 权限属于当前用户，不跟随 EXE 迁移，也不从旧连接配置导入。
//! 一条记录同时表达查看和发送，避免两个独立文件只成功保存其一而恢复错误权限。

use super::*;
use std::io::{self, Read, Write};

pub(super) const VIEW: usize = 149;
pub(super) const SEND: usize = 150;
pub(super) const VIEW_LABEL: &str = "允许远程查看 Dot";
pub(super) const SEND_LABEL: &str = "允许远程发送 Dot 消息";
const FILE_NAME: &str = "dot-access";
const READ_ONLY: &[u8] = b"v1:view";
const READ_WRITE: &[u8] = b"v1:view-and-send";

/// 不存在“不可查看但可发送”的状态。关闭查看后再次开启只能回到只读。
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub(super) enum Access {
    Disabled,
    View,
    Send,
}

impl Access {
    fn load(directory: &Path) -> Self {
        // 只认可两个完整、版本匹配的授权值。缺失、损坏和无权读取都不授予任何访问。
        // 只读到最长合法值后一个字节，既能识别多余后缀，也不会因异常大文件消耗大量内存。
        let mut record = Vec::new();
        let read = std::fs::File::open(directory.join(FILE_NAME)).and_then(|file| {
            file.take(READ_WRITE.len() as u64 + 1)
                .read_to_end(&mut record)
        });
        match (read, record.as_slice()) {
            (Ok(_), READ_ONLY) => Self::View,
            (Ok(_), READ_WRITE) => Self::Send,
            _ => Self::Disabled,
        }
    }

    fn save(self, directory: &Path) -> io::Result<()> {
        let record: &[u8] = match self {
            Self::Disabled => b"v1:off",
            Self::View => READ_ONLY,
            Self::Send => READ_WRITE,
        };
        // 写在用户设置目录内的私有临时文件中，完整写入并落盘后再替换旧记录。
        // 不在权限文件中保存连接口令、账号或对话内容。
        // tempfile 最后会直接调用 MoveFileExW，使用 Windows 扩展路径兼容长用户目录。
        let directory = directory.canonicalize()?;
        let mut file = tempfile::NamedTempFile::new_in(&directory)?;
        codex_remote::platform::private_directory(file.path()).map_err(io::Error::other)?;
        file.write_all(record)?;
        file.as_file().sync_all()?;
        file.persist(directory.join(FILE_NAME))?;
        Ok(())
    }

    fn publish(self) {
        // 共享服务在撤销查看时同时撤销发送。先建立查看权限，再单独传递发送授权，
        // 让已打开的客户端立即结束旧租约，不在原连接上静默升级权限。
        codex_remote::set_dot_enabled(self != Self::Disabled);
        if self != Self::Disabled {
            codex_remote::set_dot_send_enabled(self == Self::Send);
        }
    }

    pub(super) fn restore(directory: &Path) -> Self {
        let access = Self::load(directory);
        access.publish();
        access
    }

    fn toggle(&mut self, id: usize, directory: &Path) -> std::result::Result<(), &'static str> {
        let (next, revoke) = match (*self, id) {
            (Self::Disabled, VIEW) => (Self::View, false),
            (Self::View | Self::Send, VIEW) => (Self::Disabled, true),
            (Self::View, SEND) => (Self::Send, false),
            (Self::Send, SEND) => (Self::View, true),
            // 禁用的发送开关即使收到排队的旧点击，也不能自行开启查看。
            _ => return Ok(()),
        };
        if revoke {
            // 用户撤销权限后，即使写盘失败也不能让旧连接继续查看或发送。
            *self = next;
            next.publish();
            next.save(directory).map_err(|_| {
                "本次已撤销权限，但无法保存。重新打开程序时可能恢复原有授权，请检查用户目录的写入权限。"
            })?;
        } else {
            // 新增权限必须先持久化，失败时保留原有开关和已连接客户端的权限。
            next.save(directory)
                .map_err(|_| "无法保存 Dot 权限，未开启新授权。请检查用户目录的写入权限。")?;
            *self = next;
            next.publish();
        }
        Ok(())
    }
}

pub(super) unsafe fn sync(w: &Window) {
    let view = GetDlgItem(w.hwnd, VIEW as i32);
    let send = GetDlgItem(w.hwnd, SEND as i32);
    visual::set_switch(view, VIEW_LABEL, w.dot != Access::Disabled);
    visual::set_switch(send, SEND_LABEL, w.dot == Access::Send);
    EnableWindow(send, (w.dot != Access::Disabled) as i32);
}

pub(super) unsafe fn command(w: &mut Window, id: usize) {
    // 控件隐藏、收起托盘或窗口退出时，忽略此前排队的授权操作。
    if w.closing || w.visual.page != visual::Page::Preferences || IsWindowVisible(w.hwnd) == 0 {
        return;
    }
    let result = w.dot.toggle(id, &w.form.directory);
    sync(w);
    if let Err(message) = result {
        show_error(message);
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn dot_permissions_handle_long_user_directory() {
        // 每段路径短于单个文件名的限制，但整条路径超过 Win32 传统的 MAX_PATH。
        let root = tempfile::tempdir().unwrap();
        let path = root
            .path()
            .join("用户目录".repeat(32))
            .join("偏好设置".repeat(32));
        std::fs::create_dir_all(&path).unwrap();
        Access::Send.save(&path).unwrap();
        assert_eq!(Access::load(&path), Access::Send);
        Access::Disabled.save(&path).unwrap();
        assert_eq!(Access::load(&path), Access::Disabled);
    }

    #[test]
    fn dot_permissions_are_explicit_and_reopening_starts_read_only() {
        let directory = tempfile::tempdir().unwrap();
        let path = directory.path();
        let mut access = Access::restore(path);
        assert_eq!(access, Access::Disabled);
        access.toggle(SEND, path).unwrap();
        assert_eq!(access, Access::Disabled);
        assert!(!path.join(FILE_NAME).exists());

        // 每次切换都从临时用户目录重新读取，覆盖程序重启及两级权限的相互约束。
        for (command, expected) in [
            (VIEW, Access::View),
            (SEND, Access::Send),
            (SEND, Access::View),
            (SEND, Access::Send),
            (VIEW, Access::Disabled),
            (VIEW, Access::View),
        ] {
            access.toggle(command, path).unwrap();
            assert_eq!(access, expected);
            access = Access::restore(path);
            assert_eq!(access, expected);
        }
        // 写入失败时拒绝升权；撤销则必须先在当前进程生效并明确告知持久化失败。
        let blocked = path.join(FILE_NAME);
        assert!(access.toggle(SEND, &blocked).is_err());
        assert_eq!(access, Access::View);
        assert!(access.toggle(VIEW, &blocked).is_err());
        assert_eq!(access, Access::Disabled);
        assert_eq!(Access::load(path), Access::View);
        for invalid in [
            "v1:send",
            "v1:view-and-",
            "v1:view\n",
            "v1:view-and-send!",
            "v2:view-and-send",
        ] {
            std::fs::write(&blocked, invalid).unwrap();
            assert_eq!(Access::load(path), Access::Disabled);
        }
    }
}
