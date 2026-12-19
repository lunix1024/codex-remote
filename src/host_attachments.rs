//! Win32 只负责展示共享仓库的统计和发送已确认的命令。
//! 所有路径都来自本轮主机实际打开的上传仓库，兼容旧安装目录和自定义运行目录。
use super::*;
use codex_remote::uploads::UploadCommand;

pub(super) const NAV: usize = 141;
pub(super) const REFRESH: usize = 142;
pub(super) const OPEN: usize = 143;
pub(super) const CLEAR: usize = 144;
pub(super) const FOREVER: usize = 145;
pub(super) const WEEK: usize = 146;
pub(super) const MONTH: usize = 147;
pub(super) const QUARTER: usize = 148;
pub(super) const OPTIONS: [(usize, u16, &str); 4] = [
    (FOREVER, 0, "永久保留"),
    (WEEK, 7, "7 天"),
    (MONTH, 30, "30 天"),
    (QUARTER, 90, "90 天"),
];

unsafe fn submit(w: &mut Window, action: UploadCommand) {
    w.upload_status = w
        .uploads
        .as_mut()
        .map(|manager| manager.request(action))
        .unwrap_or_default();
    w.layout();
}

pub(super) unsafe fn refresh(w: &mut Window) {
    submit(w, UploadCommand::Refresh);
}

pub(super) unsafe fn command(w: &mut Window, id: usize) {
    if w.stopping || w.closing || w.upload_status.directory.is_empty() {
        return;
    }
    if id == OPEN {
        // 文件夹作为单独的 Unicode 参数交给系统，路径中有空格也无需拼接命令行。
        let result = ShellExecuteW(
            w.hwnd,
            wide("open").as_ptr(),
            wide(&w.upload_status.directory).as_ptr(),
            null(),
            null(),
            SW_SHOWNORMAL,
        );
        if result as isize <= 32 {
            w.upload_status.message = "无法打开附件文件夹，请检查目录权限。".into();
            w.layout();
        }
        return;
    }
    if w.upload_status.busy {
        return;
    }
    match id {
        REFRESH => refresh(w),
        CLEAR if w.upload_status.can_clear => {
            let message = format!(
                "本次统计为 {}。将清理所有可清理的附件，包括未到期的文件。已删除的附件无法恢复。",
                w.upload_status.summary
            );
            visual::ask(w, id, "清理本机附件？", &message, "确认清理");
        }
        FOREVER..=QUARTER => {
            let days = OPTIONS[id - FOREVER].1;
            if days == w.upload_status.days {
                return;
            }
            if days == 0 {
                apply(w, id);
            } else {
                let message = format!("将立即并定期删除上传已满 {days} 天的附件。历史消息中的附件可能无法再打开，删除后无法恢复。");
                visual::ask(w, id, "启用自动清理？", &message, "确认启用");
            }
        }
        _ => {}
    }
}

/// 只有从确认页明确接受后才能提交删除或启用自动清理。取消不改变分段按钮的选中态。
pub(super) unsafe fn apply(w: &mut Window, id: usize) {
    if w.visual.page != visual::Page::Attachments || w.stopping || w.closing || w.upload_status.busy
    {
        return;
    }
    match id {
        CLEAR if w.upload_status.can_clear => submit(
            w,
            UploadCommand::Clear {
                revision: w.upload_status.revision,
            },
        ),
        FOREVER..=QUARTER => submit(
            w,
            UploadCommand::Retain {
                days: OPTIONS[id - FOREVER].1,
            },
        ),
        _ => {}
    }
}
