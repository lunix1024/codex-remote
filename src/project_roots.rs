//! 补充项目所属的 Git Worktree 路径，供客户端目录匹配和 Catalog 项目筛选共用。
//! 只读取 Git 登记信息，不修改原生项目 ID、主目录或会话运行位置。
use serde_json::{json, Value};
use std::{path::Path, process::Stdio, time::Duration};

/// 路径身份只用于去重和确认项目根；不按目录名、前缀或分支名推断仓库关系。
/// Windows 的 Git 输出使用正斜杠，系统规范路径还可能带长路径前缀，需要统一比较。
fn identity(path: &str) -> String {
    #[cfg(windows)]
    {
        let path = path.replace('\\', "/");
        let path = if path.to_lowercase().starts_with("//?/unc/") {
            format!("//{}", &path[8..])
        } else {
            path.strip_prefix("//?/").unwrap_or(&path).to_owned()
        };
        path.trim_end_matches('/').to_lowercase()
    }
    #[cfg(not(windows))]
    {
        path.trim_end_matches('/').to_owned()
    }
}

/// 先做无 IO 的字符串比较；Windows 短路径和 macOS /var 等别名按实际目录确认。
/// 必须匹配登记根本身，不能因为祖先目录相同就扩张项目范围。
pub(crate) fn same_root(left: &str, right: &str) -> bool {
    if identity(left) == identity(right) {
        return true;
    }
    #[cfg(any(windows, target_os = "macos"))]
    {
        match (std::fs::canonicalize(left), std::fs::canonicalize(right)) {
            (Ok(left), Ok(right)) => {
                identity(&left.to_string_lossy()) == identity(&right.to_string_lossy())
            }
            _ => false,
        }
    }
    #[cfg(not(any(windows, target_os = "macos")))]
    false
}

/// 上游用原 cwd 字符串筛选历史，因此除了 Git 完整路径，还要保留项目入口的别名。
/// 从已确认的物理根推导别名祖先，只对仍指向同一物理目录的候选追加原拼写。
#[cfg(any(windows, target_os = "macos"))]
fn caller_aliases(mut paths: Vec<String>, root: &str) -> Vec<String> {
    let Ok(canonical_root) = std::fs::canonicalize(root) else {
        return paths;
    };
    let mut caller = Path::new(root);
    let mut canonical = canonical_root.as_path();
    while let (Some(caller_name), Some(canonical_name)) =
        (caller.file_name(), canonical.file_name())
    {
        if caller_name.to_string_lossy().to_lowercase()
            != canonical_name.to_string_lossy().to_lowercase()
        {
            break;
        }
        let (Some(caller_parent), Some(canonical_parent)) = (caller.parent(), canonical.parent())
        else {
            break;
        };
        caller = caller_parent;
        canonical = canonical_parent;
    }
    let original_count = paths.len();
    for index in 0..original_count {
        let Ok(physical) = std::fs::canonicalize(&paths[index]) else {
            continue;
        };
        let Ok(suffix) = physical.strip_prefix(canonical) else {
            continue;
        };
        let alias = caller.join(suffix).to_string_lossy().into_owned();
        if same_root(&alias, &paths[index])
            && !paths
                .iter()
                .any(|existing| identity(existing) == identity(&alias))
        {
            paths.push(alias);
        }
    }
    paths
}

/// -z 使文件名原文输出，中文、空格、换行和反斜杠都不会变成 Git 的引用转义。
/// 仅在传入目录确实是某个登记根目录时才扩展，避免将仓库内的子目录项目扩大到整个仓库。
fn registered_paths(output: &[u8], root: &str) -> Vec<String> {
    let Ok(output) = std::str::from_utf8(output) else {
        return Vec::new();
    };
    let paths: Vec<String> = output
        .split('\0')
        .filter_map(|field| field.strip_prefix("worktree "))
        .filter(|path| !path.is_empty() && Path::new(path).is_absolute())
        .map(|path| {
            // 上游历史库按 cwd 字符串筛选，Windows 需要还原为原生分隔符，
            // 不能只让客户端规范化后能匹配，却在服务端项目筛选时漏掉会话。
            #[cfg(windows)]
            {
                path.replace('/', "\\")
            }
            #[cfg(not(windows))]
            {
                path.to_owned()
            }
        })
        .collect();
    let registered_as_written = paths.iter().any(|path| identity(path) == identity(root));
    if !registered_as_written && !paths.iter().any(|path| same_root(path, root)) {
        return Vec::new();
    }
    #[cfg(any(windows, target_os = "macos"))]
    let paths = if registered_as_written {
        paths
    } else {
        caller_aliases(paths, root)
    };
    paths
}

/// 项目来源为上游，不接受客户端传入的命令或路径；直接启动 Git，不经 shell。
/// 非仓库、Git 不可用和超时均保留原来的项目列表，不让辅助归属识别阻塞核心功能。
async fn worktree_paths(root: &str) -> Vec<String> {
    if !Path::new(root).is_absolute()
        || tokio::fs::symlink_metadata(Path::new(root).join(".git"))
            .await
            .is_err()
    {
        return Vec::new();
    }
    let mut command = tokio::process::Command::new("git");
    command
        .args([
            "--no-optional-locks",
            "-C",
            root,
            "worktree",
            "list",
            "--porcelain",
            "-z",
        ])
        .stdin(Stdio::null())
        .stderr(Stdio::null())
        .kill_on_drop(true);
    #[cfg(windows)]
    command.creation_flags(windows_sys::Win32::System::Threading::CREATE_NO_WINDOW);
    match tokio::time::timeout(Duration::from_secs(2), command.output()).await {
        Ok(Ok(output)) if output.status.success() => registered_paths(&output.stdout, root),
        _ => Vec::new(),
    }
}

/// 保留全部原生根目录及其扩展字段，将额外 Worktree 追加到末尾。
/// 首个根目录和 path 始终不变，因此新建会话仍使用用户选择的项目主目录。
pub(crate) async fn enrich(mut project: Value) -> Value {
    let roots = project["roots"].as_array().cloned().unwrap_or_default();
    let mut expanded = roots.clone();
    for root in roots.iter().filter_map(|root| root["path"].as_str()) {
        for path in worktree_paths(root).await {
            if !expanded.iter().any(|entry| {
                entry["path"]
                    .as_str()
                    .is_some_and(|existing| identity(existing) == identity(&path))
            }) {
                expanded.push(json!({"path":path}));
            }
        }
    }
    project["roots"] = json!(expanded);
    project
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn parses_literal_paths_and_requires_a_registered_root() {
        let root = std::env::temp_dir().join("主项目");
        let linked = std::env::temp_dir().join("工作树 空格\n换行");
        let root = root.to_str().unwrap();
        let linked = linked.to_str().unwrap();
        let output = format!("worktree {root}\0HEAD abc\0branch refs/heads/main\0\0worktree {linked}\0HEAD def\0detached\0\0");
        assert_eq!(
            registered_paths(output.as_bytes(), root),
            vec![root, linked]
        );
        assert_eq!(
            registered_paths(output.as_bytes(), linked),
            vec![root, linked]
        );
        assert!(registered_paths(output.as_bytes(), &format!("{root}/子项目")).is_empty());
        assert!(registered_paths(b"worktree relative\0\0", root).is_empty());
        assert!(registered_paths(&[255], root).is_empty());
    }

    #[tokio::test]
    async fn unavailable_roots_keep_native_project_data() {
        let fixture = tempfile::tempdir().unwrap();
        let project = json!({"id":"native","path":fixture.path(),"roots":[
            {"path":fixture.path(),"kind":"主目录"}, {"path":"relative","kind":"其他目录"}
        ]});
        assert_eq!(enrich(project.clone()).await, project);
    }

    /// Windows 构建机的临时目录可能经过 RUNNER~1 等短路径进入；
    /// Git 则返回完整目录，项目归属和按原 cwd 的筛选必须同时覆盖两种写法。
    #[cfg(windows)]
    #[test]
    fn short_alias_keeps_both_git_and_caller_worktree_paths() {
        use std::os::windows::ffi::{OsStrExt, OsStringExt};

        let fixture = tempfile::Builder::new()
            .prefix("codex-worktree-long-directory-")
            .tempdir()
            .unwrap();
        let parent = std::fs::canonicalize(fixture.path()).unwrap();
        let wide: Vec<u16> = parent.as_os_str().encode_wide().chain(Some(0)).collect();
        let mut buffer = vec![0u16; 32768];
        // 输入与输出缓冲区均在调用期间有效，返回值限定后续 UTF-16 解码长度。
        let length = unsafe {
            windows_sys::Win32::Storage::FileSystem::GetShortPathNameW(
                wide.as_ptr(),
                buffer.as_mut_ptr(),
                buffer.len() as u32,
            )
        };
        assert!(length > 0 && (length as usize) < buffer.len());
        let alias =
            std::path::PathBuf::from(std::ffi::OsString::from_wide(&buffer[..length as usize]));
        if identity(alias.to_str().unwrap()) == identity(parent.to_str().unwrap()) {
            // 部分磁盘禁用 8.3 名称；真实 Git 桥接回归仍会在该环境执行。
            return;
        }
        let main = parent.join("主项目");
        let linked = parent.join("独立工作树");
        std::fs::create_dir(&main).unwrap();
        std::fs::create_dir(&linked).unwrap();
        let caller_root = alias.join("主项目");
        let caller_linked = alias.join("独立工作树");
        let output = format!(
            "worktree {}\0HEAD abc\0\0worktree {}\0HEAD def\0\0",
            main.display(),
            linked.display(),
        );
        let paths = registered_paths(output.as_bytes(), caller_root.to_str().unwrap());
        assert!(paths
            .iter()
            .any(|path| identity(path) == identity(linked.to_str().unwrap())));
        assert!(paths
            .iter()
            .any(|path| identity(path) == identity(caller_linked.to_str().unwrap())));

        // 物理路径确认不能把仓库内部子项目扩大为整个 Git 项目的范围。
        let nested = caller_root.join("子项目");
        std::fs::create_dir(&nested).unwrap();
        assert!(registered_paths(output.as_bytes(), nested.to_str().unwrap()).is_empty());
    }
}
