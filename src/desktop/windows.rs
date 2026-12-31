//! Windows 的应用执行别名通过 CreateProcess 激活已注册的 MSIX，仍可逐次传环境块。
//! ActivateApplication 只能传参数，不能把桥接参数放进命令行或用户全局环境。

use super::{same_path, AppError, Result};
use std::os::windows::{fs::OpenOptionsExt, io::AsRawHandle};
use std::path::{Path, PathBuf};
use tokio::process::{Child, Command};
use windows_sys::Win32::{
    Storage::{FileSystem::FILE_FLAG_OPEN_REPARSE_POINT, Packaging::Appx::GetPackageFamilyName},
    System::{
        Ioctl::FSCTL_GET_REPARSE_POINT, SystemServices::IO_REPARSE_TAG_APPEXECLINK,
        Threading::QueryFullProcessImageNameW, IO::DeviceIoControl,
    },
};

pub(super) const FAMILY: &str = "OpenAI.Codex_2p2nqsd0c76g0";
const ALIAS: &str = "chatgpt-desktop.exe";

/// 只接受当前用户、指定包族的专用别名。PATH 及 WindowsApps 根目录下的同名
/// 全局别名可能属于其他应用。旧包、禁用别名和自定义安装继续使用已校验的 EXE。
pub(super) fn launch_program(executable: &Path) -> PathBuf {
    let Some(local) = std::env::var_os("LOCALAPPDATA").map(PathBuf::from) else {
        return executable.to_owned();
    };
    let alias = local.join("Microsoft/WindowsApps").join(FAMILY).join(ALIAS);
    if alias.is_absolute() && alias_matches(&alias, executable) {
        alias
    } else {
        executable.to_owned()
    }
}

fn alias_matches(alias: &Path, executable: &Path) -> bool {
    // 读取重解析点自身，不跟随链接打开目标。不能仅凭文件存在或长度为零就执行
    // 用户可写目录里的程序，也不能用普通符号链接代替系统注册的应用执行别名。
    let Ok(link) = std::fs::OpenOptions::new()
        .access_mode(0)
        .custom_flags(FILE_FLAG_OPEN_REPARSE_POINT)
        .open(alias)
    else {
        return false;
    };
    let mut data = [0u8; 16 * 1024];
    let mut used = 0;
    // 同步查询期间文件和输出缓冲区均存活；系统返回的实际长度是唯一解析边界。
    let ok = unsafe {
        DeviceIoControl(
            link.as_raw_handle(),
            FSCTL_GET_REPARSE_POINT,
            std::ptr::null(),
            0,
            data.as_mut_ptr().cast(),
            data.len() as u32,
            &mut used,
            std::ptr::null_mut(),
        )
    };
    ok != 0
        && data
            .get(..used as usize)
            .is_some_and(|raw| matches_target(raw, executable))
}

/// 仅识别本机验证过的 AppExecLink 布局。八字节重解析头后是版本及多个以
/// NUL 结尾的 UTF-16 字段。系统更新后遇到未知布局，宁可退回原有直启路径。
fn matches_target(raw: &[u8], executable: &Path) -> bool {
    if raw.len() < 12
        || raw.len() % 2 != 0
        || raw[..4] != IO_REPARSE_TAG_APPEXECLINK.to_le_bytes()
        || usize::from(u16::from_le_bytes([raw[4], raw[5]])) + 8 != raw.len()
        || raw[8..12] != 3u32.to_le_bytes()
        || !raw.ends_with(&[0, 0])
    {
        return false;
    }
    let words: Vec<_> = raw[12..]
        .chunks_exact(2)
        .map(|pair| u16::from_le_bytes([pair[0], pair[1]]))
        .collect();
    let Ok(text) = String::from_utf16(&words) else {
        return false;
    };
    let mut fields = text.split_terminator('\0');
    fields.next() == Some(FAMILY)
        && fields.next() == Some(format!("{FAMILY}!App").as_str())
        && fields
            .next()
            .is_some_and(|target| same_path(Path::new(target), executable))
}

/// 对已核验的 ChatGPT 包别名，使用 Windows 通知激活 ChatGPT.exe 时的浏览器目录。
/// 这个版本的 Owl 按启动入口选择单实例锁。别名默认落在 web\chatgpt-desktop，
/// 通知则落在 web\Codex。两份锁都能成功取得，导致点击通知时另起一套桌面和后端。
fn notification_profile(executable: &Path, roaming: &Path) -> Option<PathBuf> {
    if !roaming.is_absolute() || !executable.file_name()?.eq_ignore_ascii_case("ChatGPT.exe") {
        return None;
    }
    // 仅匹配已验证的正式版布局。旧版、其他分发渠道或未知目录布局沿用桌面默认值。
    // 不把配置文件中的任意字符串拼成路径，也不对目录做 canonicalize：首次启动时
    // 目录可能尚不存在，MSIX 的实际落盘位置由桌面进程自行重定向。
    let settings =
        std::fs::read_to_string(executable.parent()?.join("resources/owl-app.ini")).ok()?;
    let mut lines = settings
        .trim_start_matches('\u{feff}')
        .lines()
        .map(str::trim);
    if lines.next()? != "[Owl]"
        || !lines
            .take_while(|line| !line.starts_with('['))
            .any(|line| line == "UserDataDirectoryName=Codex")
    {
        return None;
    }
    Some(roaming.join(r"Codex\web\Codex"))
}

/// 仅在创建 Windows 桌面进程前补齐参数。隔离验收自行指定的目录优先，直启 EXE
/// 不需要修正。返回值仍只表示是否使用包别名，与能否识别浏览器目录无关。
fn prepare_launch(command: &mut Command, executable: &Path, roaming: Option<&Path>) -> bool {
    let packaged = !same_path(Path::new(command.as_std().get_program()), executable);
    if packaged && command.as_std().get_args().next().is_none() {
        if let Some(profile) = roaming.and_then(|root| notification_profile(executable, root)) {
            // 只指定 Chromium 的实例目录，不改 CODEX_HOME、登录配置或桥接环境。
            // 整个开关是一个参数，避免用户名含空格时路径被拆成多个启动参数。
            let mut argument = std::ffi::OsString::from("--user-data-dir=");
            argument.push(profile);
            command.arg(argument);
        }
    }
    packaged
}

/// 别名在校验后仍可能遇到 Store 更新。用本次创建的进程句柄复查包族及主程序
/// 路径。若无法确认，只报告异常；不补开另一个实例，也不终止已经启动的桌面。
pub(super) fn spawn(command: &mut Command, executable: &Path) -> Result<Child> {
    let roaming = std::env::var_os("APPDATA").map(PathBuf::from);
    let packaged = prepare_launch(command, executable, roaming.as_deref());
    let child = command
        .spawn()
        .map_err(|_| AppError::internal("无法启动 Codex App，请检查应用执行别名和安装权限。"))?;
    if packaged && !matches_process(&child, executable) {
        return Err(AppError::internal(
            "无法确认 ChatGPT 的应用包或版本。请检查桌面状态，等待商店更新完成后再连接。",
        ));
    }
    Ok(child)
}

/// 正式启动与隔离验收共用此检查，防止将“能打开同名 EXE”误判成“已恢复包身份”。
pub fn matches_process(child: &Child, executable: &Path) -> bool {
    use std::os::windows::ffi::OsStringExt;
    let Some(handle) = child.raw_handle() else {
        return false;
    };
    let mut family = [0u16; 256];
    let mut size = family.len() as u32;
    let mut path = vec![0u16; 32768];
    let mut length = path.len() as u32;
    // 包族长度包含末尾 NUL，映像路径返回的长度不包含 NUL。句柄由 Child 所有。
    unsafe {
        if GetPackageFamilyName(handle, &mut size, family.as_mut_ptr()) != 0
            || family.get(..size as usize) != Some(crate::platform::wide(FAMILY).as_slice())
            || QueryFullProcessImageNameW(handle, 0, path.as_mut_ptr(), &mut length) == 0
        {
            return false;
        }
    }
    let actual = PathBuf::from(std::ffi::OsString::from_wide(&path[..length as usize]));
    same_path(&actual, executable)
}

#[cfg(test)]
mod notification_test;

#[cfg(test)]
mod tests {
    use super::*;

    fn fixture(family: &str, app: &str, target: &str) -> Vec<u8> {
        let mut bytes = IO_REPARSE_TAG_APPEXECLINK.to_le_bytes().to_vec();
        bytes.extend([0; 4]);
        bytes.extend(3u32.to_le_bytes());
        for value in [family, app, target, "0"] {
            bytes.extend(
                crate::platform::wide(value)
                    .into_iter()
                    .flat_map(u16::to_le_bytes),
            );
        }
        let size = (bytes.len() - 8) as u16;
        bytes[4..6].copy_from_slice(&size.to_le_bytes());
        bytes
    }

    #[test]
    fn alias_must_match_family_app_and_selected_version() {
        let path = r"C:\Apps\官方版\app\ChatGPT.exe";
        let selected = Path::new(r"\\?\C:\Apps\官方版\app\ChatGPT.exe");
        let app = format!("{FAMILY}!App");
        let valid = fixture(FAMILY, &app, path);
        assert!(matches_target(&valid, selected));
        for wrong in [
            fixture("Other", &app, path),
            fixture(FAMILY, &format!("{FAMILY}!CodexCoreCommandRunner"), path),
            fixture(FAMILY, &app, r"C:\Apps\旧版\app\ChatGPT.exe"),
        ] {
            assert!(!matches_target(&wrong, selected));
        }
        for end in 0..valid.len() {
            assert!(!matches_target(&valid[..end], selected));
        }
        for index in [0, 4, 8, valid.len() - 1] {
            let mut wrong = valid.clone();
            wrong[index] ^= 1;
            assert!(!matches_target(&wrong, selected));
        }
    }

    #[test]
    fn ordinary_file_cannot_replace_registered_alias() {
        let dir = tempfile::tempdir().unwrap();
        let fake = dir.path().join(ALIAS);
        std::fs::write(&fake, b"MZ").unwrap();
        assert!(!alias_matches(&fake, &fake));
    }

    #[test]
    fn notification_and_alias_share_the_native_profile() {
        // Windows 点击通知时使用清单里的 ChatGPT.exe。别名激活必须指向同一把
        // 单实例锁，且保留包激活入口、桥接环境及含空格的中文目录边界。
        let dir = tempfile::tempdir().unwrap();
        let executable = dir.path().join("ChatGPT.exe");
        let resources = dir.path().join("resources");
        std::fs::create_dir(&resources).unwrap();
        std::fs::write(
            resources.join("owl-app.ini"),
            "[Owl]\r\nUserDataDirectoryName=Codex\r\nAppVersion=26.1218.102019\r\n",
        )
        .unwrap();
        let roaming = Path::new(r"C:\Users\测试 用户\AppData\Roaming");
        let mut command = Command::new(ALIAS);
        command.env("CODEX_CLI_PATH", "adapter.exe");
        assert!(prepare_launch(&mut command, &executable, Some(roaming)));
        let command = command.as_std();
        assert_eq!(command.get_program(), ALIAS);
        assert_eq!(
            command.get_args().collect::<Vec<_>>(),
            [r"--user-data-dir=C:\Users\测试 用户\AppData\Roaming\Codex\web\Codex"],
            "不能让别名使用 web\\chatgpt-desktop，否则通知会在 web\\Codex 另开主窗口"
        );
        assert!(command.get_envs().any(|(name, value)| {
            name == "CODEX_CLI_PATH" && value == Some(std::ffi::OsStr::new("adapter.exe"))
        }));
    }

    #[test]
    fn notification_profile_preserves_fallbacks_and_isolation() {
        let dir = tempfile::tempdir().unwrap();
        let executable = dir.path().join("ChatGPT.exe");
        let roaming = dir.path();
        let config = dir.path().join("resources/owl-app.ini");
        std::fs::create_dir(config.parent().unwrap()).unwrap();
        // 不支持的安装仍然需要复核 MSIX 身份，不能因未加参数就退回直启模式。
        let mut unknown = Command::new(ALIAS);
        assert!(prepare_launch(&mut unknown, &executable, Some(roaming)));
        assert!(unknown.as_std().get_args().next().is_none());
        for other in [
            "[Owl]\nUserDataDirectoryName=Codex (Beta)",
            "[Owl]\nUserDataDirectoryName=..\\Custom",
            "[Owl]\n[Other]\nUserDataDirectoryName=Codex",
        ] {
            std::fs::write(&config, other).unwrap();
            assert!(notification_profile(&executable, roaming).is_none());
        }
        std::fs::write(&config, "[Owl]\nUserDataDirectoryName=Codex").unwrap();
        assert!(notification_profile(&executable, Path::new("relative")).is_none());
        assert!(notification_profile(&dir.path().join("Codex.exe"), roaming).is_none());
        let mut direct = Command::new(&executable);
        assert!(!prepare_launch(&mut direct, &executable, Some(roaming)));
        assert!(direct.as_std().get_args().next().is_none());

        // 显式传入的隔离目录必须保持唯一，不能追加指向个人桌面的第二个参数。
        let mut isolated = Command::new(ALIAS);
        let custom = r"--user-data-dir=D:\test\空白目录";
        isolated.arg(custom);
        assert!(prepare_launch(&mut isolated, &executable, Some(roaming)));
        assert_eq!(isolated.as_std().get_args().collect::<Vec<_>>(), [custom]);
    }
}
