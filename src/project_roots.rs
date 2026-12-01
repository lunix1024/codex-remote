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
    if paths.iter().any(|path| identity(path) == identity(root)) {
        paths
    } else {
        Vec::new()
    }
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
}
