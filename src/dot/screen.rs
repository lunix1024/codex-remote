//! 只识别内置 Codex 的英文 Dot 界面。输入为终端已渲染的行，禁止把整屏、提示、
//! 错误或未归属的行作为消息返回。布局依据 codex-rs/tui/src/dot/irc.rs 的 Gutter。
use serde::Serialize;
use unicode_width::UnicodeWidthStr;

#[derive(Debug, Clone, PartialEq, Eq, Serialize)]
pub(super) struct Message {
    pub(super) time: String,
    pub(super) speaker: String,
    pub(super) text: String,
    pub(super) mine: bool,
}

const FOOTER_SEARCH: usize = 6;
const COLUMNS: usize = 140;

/// 只在底部找导航提示。正文也可能提到 /dot 或显示整段帮助，不能参与识别。
fn footer(lines: &[String]) -> String {
    lines[lines.len().saturating_sub(FOOTER_SEARCH)..]
        .iter()
        .filter(|line| !line.contains('│'))
        .map(|line| line.trim().to_ascii_lowercase())
        .collect::<Vec<_>>()
        .join("\n")
}

/// macOS 内置 CLI 0.180 和 Windows 都可能在启动重绘时把 › 切换成 »。
/// 两种提示符都只占一列。只剥离行首的固定前缀，绝不替换消息和草稿中的符号。
fn prompt_text(line: &str) -> Option<&str> {
    line.strip_prefix("› ").or_else(|| line.strip_prefix("» "))
}

/// 只在输入框开头接受固定命令。光标位置比按字符截取更可靠，空输入框可能显示占位语。
pub(super) fn ready(lines: &[String], cursor: (u16, u16)) -> bool {
    let row = usize::from(cursor.0);
    if cursor.1 != 2
        || row < lines.len().saturating_sub(FOOTER_SEARCH)
        || lines.get(row).and_then(|line| prompt_text(line)).is_none()
    {
        return false;
    }
    let status = footer(lines);
    status.contains("shortcuts") && status.contains("gpt-") && !status.contains("/dot")
}

/// 只有斜杠菜单和输入行同时匹配，调用方才允许按回车。普通草稿即使包含 /dot 也拒绝。
pub(super) fn dot_menu(lines: &[String], cursor: (u16, u16)) -> bool {
    const DESCRIPTION: &str = "open your Dot conversation";
    let row = usize::from(cursor.0);
    // 仅检查底部六行。菜单和单行输入框隔一行空白，光标紧跟完整命令。
    // 拒绝多行草稿、未画完的菜单，以及夹在输入和命令之间的其他选项。
    if cursor.1 != 6
        || row < 2
        || row - 2 < lines.len().saturating_sub(FOOTER_SEARCH)
        || row + 2 >= lines.len()
        || prompt_text(lines[row].trim_end_matches(' ')) != Some("/dot")
        || !lines[row - 1].trim().is_empty()
        || !lines[row + 1].trim().is_empty()
    {
        return false;
    }
    let above = lines[row - 2].trim();
    let below = &lines[row + 2..];
    let command = |line: &str| {
        line.strip_prefix("/dot ")
            .is_some_and(|text| text.trim_start_matches(' ') == DESCRIPTION)
    };
    // 新版在输入框上方显示候选列表。即使 /dot 在候选中，也必须有选中箭头，
    // 且同一行就是该命令和完整英文说明，不从正文或其他选项借用关键字。
    if !above.is_empty() {
        return above.strip_prefix("› ").is_some_and(command)
            && below
                .iter()
                .all(|line| !line.trim_start().starts_with(['›', '»', '/']));
    }
    // 兼容旧版下方单项提示。独立的说明行只在上方无候选、下方无其他命令时有效。
    let mut hints = below
        .iter()
        .map(|line| line.trim())
        .filter(|line| line.starts_with(['›', '»', '/']) || *line == DESCRIPTION);
    let Some(hint) = hints.next() else {
        return false;
    };
    hints.next().is_none() && (hint == DESCRIPTION || command(hint))
}

pub(super) fn in_room(lines: &[String]) -> bool {
    let recognized = |status: &str| {
        status.contains("to switch")
            && status.contains("to close")
            && status.contains("dot")
            && !status.contains("/dot")
    };
    // 默认界面的状态和导航占最后两行。草稿中讨论 /dot 命令不应让当前房间消失。
    // 只有底栏换行或位置变化时才检查更大的区域，仍须满足原有的全部判据。
    let bottom = &lines[lines.len().saturating_sub(2)..];
    recognized(&footer(bottom)) || (lines.len() > 2 && recognized(&footer(lines)))
}

fn prompt(line: &str) -> bool {
    prompt_text(line).is_some() || matches!(line, "›" | "»")
}

// 与内置 Codex 的 composer_layout.rs 一致。左侧留两列给输入提示，右侧一列给滚动箭头。
const INPUT_WIDTH: usize = COLUMNS - 2 - 1;

/// 发送时只信任输入区下方的状态和导航。正文或草稿里出现相同提示不能替代底栏。
/// 末四行依次为最后一行输入、空白边距、Dot 状态、快捷键。光标必须在输入末行，
/// 上边距也必须留空。切换到搜索、弹窗或布局改变时，宁可不发也不猜测输入位置。
/// 终端是否隐藏光标、是否完成整帧重绘由持有 vt100 状态的调用方另行检查。
fn composer(lines: &[String], cursor: (u16, u16)) -> Option<&[String]> {
    let end = lines.len().checked_sub(4)?;
    if usize::from(cursor.0) != end
        || !lines[end + 1].trim().is_empty()
        || !in_room(&lines[end + 2..])
        || !lines[end + 2].to_ascii_lowercase().contains("dot")
        || !lines[end + 3].contains(" to switch · ")
        || !lines[end + 3].trim_end().ends_with(" to close")
    {
        return None;
    }
    let input = &lines[..=end];
    let start = input.iter().rposition(|line| prompt(line))?;
    input[start.checked_sub(1)?]
        .trim()
        .is_empty()
        .then_some(&input[start..])
}

/// 空框才显示默认占位语和 shortcuts。只看光标列会把光标停在开头的旧草稿当成空框。
pub(super) fn empty_composer(lines: &[String], cursor: (u16, u16)) -> bool {
    cursor.1 == 2
        && matches!(composer(lines, cursor), Some([line])
            if prompt_text(line.trim_end_matches(' ')) == Some("Ask Codex to do anything"))
        && lines
            .last()
            .is_some_and(|line| line.contains("for shortcuts"))
}

/// 只去掉终端填充用的 ASCII 空格。续行必须对齐到第 3 列，缩进和其它 Unicode 空白
/// 均参与比对。vt100 对从未写过的空行会返回空字符串。
fn input_row(index: usize, line: &str) -> Option<&str> {
    let row = line.trim_end_matches(' ');
    match (index, row) {
        (_, "") => Some(""),
        (0, _) if prompt(row) => Some(prompt_text(row).unwrap_or("")),
        (0, _) => None,
        _ => row.strip_prefix("  "),
    }
}

/// 刚进入房间时，导航栏只有快捷键。首轮状态同步后，同一行会在快捷键前面
/// 加上 Dot 活动状态。仅允许这些已知状态和一组完整的导航键，不能把弹窗、
/// 空输入提示或正文中恰好提及切换键的文字当成可提交状态。
fn draft_navigation(line: &str) -> bool {
    // Windows 的快捷键标签拼写为 ctrl+c。仍须完整匹配结束键和导航，不能
    // 只按“to close”判断，避免弹窗或无关界面中的提示截获回车。
    let line = line.trim();
    let label = line.strip_suffix(" to switch · ⌃c to close");
    #[cfg(windows)]
    let label = label.or_else(|| line.strip_suffix(" to switch · ctrl+c to close"));
    let Some(label) = label else {
        return false;
    };
    let key = match label.strip_prefix("Dot · ") {
        Some(activity) => match activity.split_once(" · ") {
            Some(("idle" | "working" | "waiting on you" | "failed", key)) => key,
            _ => return false,
        },
        None => label,
    };
    // 切换键跟随终端键位设置，可以不是默认的 ⌃/。只接受单个按键提示。
    !key.is_empty() && !key.contains(['·', '│']) && !key.chars().any(char::is_whitespace)
}

/// 核对整份已粘贴的草稿，也适用于分段粘贴后的累计前缀。只有每一个可见字、段落和
/// 最终光标位置均匹配才允许确认。大粘贴占位、滚动截断、未完成的重绘都会匹配失败。
pub(super) fn matches_composer(lines: &[String], cursor: (u16, u16), text: &str) -> bool {
    let Some(input) = composer(lines, cursor) else {
        return false;
    };
    // Codex 的命令和补全菜单可覆盖历史，同时保留底栏和光标。对可能截获回车的
    // 命令前缀、光标处的文件或技能补全一律不确认。制表符渲染成空格，无法精确核对。
    if text.trim().is_empty()
        || text.trim_start().starts_with(['/', '!'])
        || text
            .split_whitespace()
            .next_back()
            .is_some_and(|word| word.starts_with(['@', '$']))
        || text.chars().any(|c| c.is_control() && c != '\n')
        || !lines.last().is_some_and(|line| draft_navigation(line))
    {
        return false;
    }
    let mut rows = input.iter().enumerate().map(|(i, line)| input_row(i, line));
    let mut column = 0;
    for mut part in text.split('\n') {
        // Codex 按字宽折行，也可能把放不下的英文单词整个移至下一行。用实际显示的
        // 一行从原文开头精确扣除，只有在已满或下一个单词放不下时才接受软换行。
        while part.width() > INPUT_WIDTH {
            let Some(Some(row)) = rows.next() else {
                return false;
            };
            let Some(rest) = part.strip_prefix(row) else {
                return false;
            };
            let next = rest.trim_start_matches(' ');
            let spaces = rest.len() - next.len();
            let used = row.width();
            let next_width = if spaces > 0 {
                next.split(' ').next().unwrap_or_default().width()
            } else {
                next.chars()
                    .next()
                    .and_then(unicode_width::UnicodeWidthChar::width)
                    .unwrap_or(0)
            };
            if row.is_empty() || used > INPUT_WIDTH || used + spaces + next_width <= INPUT_WIDTH {
                return false;
            }
            part = next;
        }
        if rows.next() != Some(Some(part.trim_end_matches(' '))) {
            return false;
        }
        column = part.width();
        // 源码 textarea/wrapping.rs 给刚好满宽的逻辑行额外保留一行插入位置。
        if column == INPUT_WIDTH {
            if rows.next() != Some(Some("")) {
                return false;
            }
            column = 0;
        }
    }
    rows.next().is_none() && usize::from(cursor.1) == 2 + column
}

fn is_clock(value: &str) -> bool {
    matches!(
        value.as_bytes(),
        [b'0'..=b'1', b'0'..=b'9', b':', b'0'..=b'5', b'0'..=b'9']
            | [b'2', b'0'..=b'3', b':', b'0'..=b'5', b'0'..=b'9']
    )
}

/// 宽屏的时钟占 9 列，之后是空格、3 列固定昵称和空格。单个反应表情会占用
/// 时钟左侧的填充位。只解析分隔线左侧，避免把正文里的时间或竖线误认成新消息。
fn header(left: &str) -> Option<(&str, &str)> {
    let (time_column, speaker) = left.strip_suffix(' ')?.rsplit_once(' ')?;
    if !matches!(speaker, "you" | "dot") || !(9..=13).contains(&time_column.width()) {
        return None;
    }
    let (prefix, time) = time_column.rsplit_once(' ')?;
    let reaction = prefix.trim();
    if !is_clock(time) || reaction.width() > 2 || reaction.contains(char::is_control) {
        return None;
    }
    Some((time, speaker))
}

/// 多行草稿的输入提示会向上移动，不能把草稿中模仿消息头的续行当作历史回显。
/// 仅在输入框尚未画出时保守排除末六行，避免正常情况下吞掉输入框上方的短回复。
fn history(lines: &[String]) -> &[String] {
    let end = lines
        .iter()
        .rposition(|line| prompt(line))
        .unwrap_or_else(|| lines.len().saturating_sub(FOOTER_SEARCH));
    &lines[..end]
}

/// 去掉 TUI 在竖线后固定补的一列。消息自己的额外空格可能是代码或列表缩进。
fn content(line: &str) -> &str {
    line.strip_prefix(' ').unwrap_or(line).trim_end()
}

fn continuation(line: &str, gutter: usize) -> Option<&str> {
    let (margin, next) = line.split_once('│')?;
    (margin.len() == gutter && margin.bytes().all(|b| b == b' ')).then(|| content(next))
}

/// 与 Codex 的 messages_with_receipt 一致。只有最后一条本人消息末尾的独立续行
/// 才可能是回执。旧消息、Dot 回复、正文首行和界面提示中的同名文字都不能作为证据。
fn latest_receipt(history: &[String]) -> Option<(usize, &str)> {
    let (index, gutter) = history.iter().enumerate().rev().find_map(|(index, line)| {
        let (left, _) = line.split_once('│')?;
        let (_, speaker) = header(left)?;
        (speaker == "you").then(|| (index, left.width()))
    })?;
    let last = history[index + 1..]
        .iter()
        .map_while(|line| continuation(line, gutter))
        .last()?;
    (matches!(last, "Delivered" | "Read" | "Sending…")
        || last.strip_prefix("Read ").is_some_and(is_clock))
    .then_some((index, last))
}

/// Codex 在服务端确认前就会显示本地气泡。此处仅识别待发标记，未识别到它不代表送达。
pub(super) fn sending(lines: &[String]) -> bool {
    in_room(lines) && matches!(latest_receipt(history(lines)), Some((_, "Sending…")))
}

/// Codex 的 Markdown 渲染器按列表层级计算悬挂缩进。顶层编号即便有两位数，
/// 续行仍缩进三列。无法从屏幕可靠区分的嵌套列表和代码块保留原样。
fn list_indent(line: &str) -> usize {
    if line.starts_with("• ") || line.starts_with("- ") {
        2
    } else if line
        .split_once(". ")
        .is_some_and(|(number, _)| !number.is_empty() && number.bytes().all(|b| b.is_ascii_digit()))
    {
        3
    } else {
        0
    }
}

/// 140 列终端扣除左栏、分隔符和右侧 4 列后通常还剩 120 列。屏幕不提供原始
/// Markdown，必须按上一条物理行的占用列数判断，不能拿已拼接的整段去比较。
fn render(rows: &[&str], gutter: usize, speaker: &str) -> (String, Vec<usize>) {
    let width = COLUMNS.saturating_sub(gutter + 2 + 4);
    let reply = speaker == "dot";
    let mut uncertain = Vec::new();
    let mut text = String::new();
    let mut previous: &str = "";
    let mut indent = 0;
    let mut mixed_link = false;
    for (index, &row) in rows.iter().enumerate() {
        let next = row.trim_start_matches(' ');
        // 独占一行的网址也可能是独立段落，只有链接与文本混排时才启用按词还原。
        let link =
            reply && next.contains(' ') && (next.contains("https://") || next.contains("http://"));
        // 只接受与当前列表标记完全对齐的续行。空行、下一项、额外缩进或独立
        // 代码行都重新开始判断，防止把段落和代码吸进前一条列表项。
        let candidate = !previous.is_empty()
            && !next.is_empty()
            && row.len() - next.len() == indent
            && (indent > 0 || !previous.starts_with(' '))
            && (!reply || list_indent(next) == 0);
        let remaining = width.saturating_sub(previous.width());
        let split_char = next
            .chars()
            .next()
            .is_some_and(|c| remaining < unicode_width::UnicodeWidthChar::width(c).unwrap_or(0));
        // 带链接的混排会把空格之间的一整段移到下一行，列表也可能按词折行。
        // 只有原位置放不下“空格 + 首词”才补回一个空格。本人消息参与发送回显
        // 核对，不能套用 Markdown 的推断规则，仍只拼接放不下一个字符的满行。
        let word_overflows = reply
            && candidate
            && next
                .split(' ')
                .next()
                .is_some_and(|word| word.width() + 1 > remaining);
        let split_word = (indent > 0 || mixed_link || link) && word_overflows;
        // 只为确实存在两种解释的断点请求第二次排版。普通短句、空行、缩进代码、
        // 明确的下一项和本人回显都不会触发。没有下行的满行也无需复核。
        if reply && candidate && (split_char || word_overflows) {
            // 记录续行行号。同一条消息可能既有长段落又有代码，不能顺手改写其他行。
            uncertain.push(index);
        }
        // 新段以网址开头时，不能因为整条网址很长就吞掉上一行的换行。
        // 这里和下面的拼接仅用于首屏及复核失败时的显示，断点仍交给宽屏核实。
        let link_paragraph =
            reply && indent == 0 && (next.starts_with("https://") || next.starts_with("http://"));
        if candidate && (split_char || split_word) && !link_paragraph {
            // 列表中恰好填满行尾的英文单词也需要分隔。网址本身则可能跨越
            // 多个物理行，要看已拼出的最后一词，不能只查上一行是否含协议头。
            let list_words = indent > 0
                && previous.ends_with(|c: char| c.is_ascii_alphanumeric())
                && next.starts_with(|c: char| c.is_ascii_alphanumeric());
            let in_url = mixed_link
                && text
                    .split_whitespace()
                    .next_back()
                    .is_some_and(|word| word.contains("https://") || word.contains("http://"));
            if !split_char || (!in_url && (mixed_link || list_words)) {
                text.push(' ');
            }
            text.push_str(next);
            mixed_link |= link;
        } else {
            if !text.is_empty() {
                text.push('\n');
            }
            text.push_str(row);
            indent = if reply { list_indent(row) } else { 0 };
            mixed_link = link;
        }
        previous = row;
    }
    text.truncate(text.trim_end().len());
    (text, uncertain)
}

/// 两种列宽共用完全相同的消息边界、回执过滤和身份校验。物理行只在本机内存中
/// 比较，宽屏多露出的旧消息不能进入快照，也不能用作发送成功的凭据。
#[derive(Clone, PartialEq, Eq)]
pub(super) struct Block {
    pub raw: Message,
    gutter: usize,
}

impl Block {
    /// 仅在常规宽度调用，先给出可立即展示的结果。宽屏直接保留其原始物理行。
    pub(super) fn display(&self) -> (Message, Vec<usize>) {
        let rows: Vec<_> = self.raw.text.split('\n').collect();
        let (text, uncertain) = render(&rows, self.gutter, &self.raw.speaker);
        (
            Message {
                text,
                speaker: self.raw.speaker.clone(),
                time: self.raw.time.clone(),
                mine: self.raw.mine,
            },
            uncertain,
        )
    }
}

pub(super) fn blocks(lines: &[String]) -> Vec<Block> {
    if !in_room(lines) {
        return Vec::new();
    }
    let mut output = Vec::new();
    let history = history(lines);
    let receipt = latest_receipt(history);
    let mut rows = history.iter().enumerate().peekable();
    while let Some((index, line)) = rows.next() {
        let Some((left, first)) = line.split_once('│') else {
            continue;
        };
        let Some((time, speaker)) = header(left) else {
            continue;
        };
        let gutter = left.width();
        let mut block = vec![content(first)];
        // 一旦不是与消息头对齐的空白栏就停止。屏幕顶部被截断的续行、日期、提示，
        // 以及其后未重新出现合法消息头的行，都不属于任何可返回的消息。
        while let Some(next) = rows.peek().and_then(|(_, line)| continuation(line, gutter)) {
            block.push(next);
            rows.next();
        }
        // 回执在本人消息末尾单独成行。原文恰好只有 “Read” 或 “Delivered” 时仍要保留。
        if receipt.is_some_and(|(owner, _)| owner == index) {
            block.pop();
        }
        let text = block.join("\n").trim_matches('\n').to_owned();
        if !text.is_empty() {
            output.push(Block {
                gutter,
                raw: Message {
                    time: time.to_owned(),
                    speaker: speaker.to_owned(),
                    text,
                    mine: speaker == "you",
                },
            });
        }
    }
    output
}

#[cfg(test)]
mod tests {
    use super::*;

    fn messages(lines: &[String]) -> Vec<Message> {
        blocks(lines)
            .iter()
            .map(|block| block.display().0)
            .collect()
    }

    fn body(rows: &[&str], gutter: usize, speaker: &str) -> String {
        render(rows, gutter, speaker).0
    }

    #[test]
    fn only_ambiguous_dot_boundaries_require_a_second_layout() {
        let full = "中".repeat(60);
        for rows in [
            vec!["短句", "下一段"],
            vec![&full, "", "下一段"],
            vec![&full, "2. 下一项"],
            vec![&full, "    缩进代码"],
            vec![&full],
        ] {
            assert!(render(&rows, 14, "dot").1.is_empty());
        }
        assert!(render(&[&full, "本人消息"], 14, "you").1.is_empty());
        assert_eq!(render(&[&full, "可能是手动分段"], 14, "dot").1, [1]);
        let numbered = format!("1. {} AI", "x".repeat(112));
        assert_eq!(render(&[&numbered, "   助手"], 14, "dot").1, [1]);
    }

    // 按 192 × 140 的默认布局模拟粘贴后的画面。输入框向上扩展，光标始终停在
    // 第 189 行。状态和导航用固定的虚构文案，测试不依赖本机账号、路径或终端。
    fn draft(input: &[&str]) -> Vec<String> {
        let mut lines = vec![String::new(); 192];
        for (target, row) in lines[189 - input.len()..189].iter_mut().zip(input) {
            *target = row.to_string();
        }
        lines[190] = "  ●  Dot".into();
        lines[191] = "  ⌃/ to switch · ⌃c to close".into();
        lines
    }

    #[test]
    #[cfg(windows)]
    fn windows_prompt_and_key_labels_require_an_exact_match() {
        // 启动、选中命令与提交文字是三次独立判断。不能将对话中间的符号当作提示。
        let mut lines = draft(&["» Ask Codex to do anything"]);
        lines[191] = "  ? for shortcuts  gpt-5".into();
        assert!(ready(&lines, (188, 2)));
        lines[188] = "» /dot".into();
        lines[191] = "  open your Dot conversation".into();
        assert!(dot_menu(&lines, (188, 6)));
        lines[188] = "» /dot test".into();
        assert!(!dot_menu(&lines, (188, 6)));
        lines[188] = "» 甲»乙".into();
        lines[191] = "  Dot · idle · ctrl+/ to switch · ctrl+c to close".into();
        assert!(matches_composer(&lines, (188, 7), "甲»乙"));
        lines[191] = "  Dot · idle · ctrl+/ to switch · ctrl+x to close".into();
        assert!(!matches_composer(&lines, (188, 7), "甲»乙"));
    }

    #[test]
    fn empty_composer_requires_the_default_placeholder_focus_and_idle_hints() {
        let mut lines = draft(&["› Ask Codex to do anything   "]);
        let cursor = (188, 2);
        assert!(!empty_composer(&lines, cursor));
        lines[191] =
            "  ⇧A for agents   ? for shortcuts    + react to latest · ⌃/ to switch · ⌃c to close"
                .into();
        assert!(empty_composer(&lines, cursor));
        assert!(!empty_composer(&lines, (187, 2)));
        assert!(!empty_composer(&lines, (188, 3)));
        for (index, foreign) in [
            (187, "  /dot   open your Dot conversation"),
            (188, "› Ask a question"),
            (188, "› Ask Codex to do anything else"),
            (189, "  press Enter to continue"),
            (190, "  ●  GPT-5"),
            (191, "  ? for shortcuts"),
        ] {
            let mut changed = lines.clone();
            changed[index] = foreign.into();
            assert!(!empty_composer(&changed, cursor));
        }
        assert!(!empty_composer(&[], (0, 2)));
    }

    #[test]
    fn numeric_draft_with_dot_activity_matches_without_accepting_popups() {
        let mut lines = draft(&["› 123"]);
        let cursor = (188, 5);
        assert!(matches_composer(&lines, cursor, "123"));
        for activity in ["idle", "working", "waiting on you", "failed"] {
            lines[191] = format!("  Dot · {activity} · ⌃/ to switch · ⌃c to close");
            assert!(matches_composer(&lines, cursor, "123"), "{activity}");
            assert!(!matches_composer(&lines, (188, 4), "123"));
            assert!(!matches_composer(&lines, cursor, "124"));
        }
        for hint in [
            "Confirm",
            "? for shortcuts",
            "Dot · select",
            "Dot · idle · menu",
        ] {
            lines[191] = format!("  {hint} · ⌃/ to switch · ⌃c to close");
            assert!(!matches_composer(&lines, cursor, "123"));
        }
    }

    #[test]
    fn verifies_each_pasted_prefix_and_rejects_menus_and_stale_frames() {
        let partial = draft(&["› 请确认"]);
        let complete = draft(&["› 请确认 OK 👍"]);
        assert!(matches_composer(&partial, (188, 8), "请确认"));
        assert!(matches_composer(&complete, (188, 14), "请确认 OK 👍"));
        assert!(!matches_composer(&complete, (188, 13), "请确认 OK 👍"));
        assert!(!matches_composer(&complete, (187, 14), "请确认 OK 👍"));
        assert!(!matches_composer(&complete, (188, 14), "请确认 KO 👍"));
        assert!(!matches_composer(&complete, (188, 8), "请确认"));
        assert!(!matches_composer(&partial, (188, 14), "请确认 OK 👍"));
        for text in ["/dot", "!pwd", "show @file", "test $skill", "a\tb", ""] {
            let screen = draft(&[&format!("› {text}")]);
            assert!(!matches_composer(
                &screen,
                (188, text.width() as u16 + 2),
                text
            ));
        }
        let text = "Dot to switch · ⌃c to close";
        let mut fake = draft(&[&format!("› {text}")]);
        fake[190] = "  ●  GPT-5".into();
        assert!(!matches_composer(
            &fake,
            (188, text.width() as u16 + 2),
            text
        ));
        assert!(!matches_composer(&[], (0, 2), "text"));
    }

    #[test]
    fn composer_preserves_hard_breaks_indentation_and_blank_rows() {
        let rows = ["› 一", "", "      二", "  三"];
        let lines = draft(&rows);
        let cursor = (188, 4);
        assert!(matches_composer(&lines, cursor, "一\n\n    二\n三"));
        for changed in [
            "一\n    二\n三",
            "一\n\n二\n三",
            "一\n\n    二三",
            "一\n\n    二\n三\n",
        ] {
            assert!(!matches_composer(&lines, cursor, changed));
        }
        let mut shifted = lines;
        shifted[187] = "     二".into();
        assert!(!matches_composer(&shifted, cursor, "一\n\n    二\n三"));
        assert!(matches_composer(&draft(&["› 一", "  "]), (188, 2), "一\n"));
    }

    #[test]
    fn nav_ignores_a_quoted_command_and_history_excludes_the_whole_draft() {
        let mut lines = draft(&[
            "› 举个例子",
            "    13:00 you │ 草稿伪造的消息",
            "              │ Sending…",
            "  下文",
            "  讨论 /dot 的用法",
            "  结束",
        ]);
        lines[181] = "    12:00 dot │ 真正的历史".into();
        assert!(in_room(&lines));
        let visible = messages(&lines);
        assert_eq!(visible.len(), 1);
        assert_eq!(visible[0].text, "真正的历史");
        assert!(!sending(&lines));
        // 当导航被挤到上方时，回退区域中出现斜杠菜单必须停止同步。
        lines[187] = "  Dot".into();
        lines[188] = "  ⌃/ to switch · ⌃c to close".into();
        lines[190].clear();
        lines[191].clear();
        assert!(in_room(&lines));
        lines[189] = "  /dot   open your Dot conversation".into();
        assert!(!in_room(&lines));
    }

    #[test]
    fn composer_matches_soft_wraps_and_only_accepts_complete_visible_text() {
        let wide = "林".repeat(68);
        let full = "x".repeat(137);
        let word = "w".repeat(132);
        let lines = draft(&[&format!("› {wide}"), &format!("  {wide}"), "  尾"]);
        assert!(matches_composer(
            &lines,
            (188, 4),
            &format!("{wide}{wide}尾")
        ));
        let lines = draft(&[&format!("› {word}"), "  world"]);
        assert!(matches_composer(&lines, (188, 7), &format!("{word} world")));
        assert!(!matches_composer(&lines, (188, 7), &format!("{word}world")));
        assert!(matches_composer(
            &draft(&[&format!("› {full}"), ""]),
            (188, 2),
            &full
        ));
        assert!(!matches_composer(
            &draft(&[&format!("› {full}")]),
            (188, 139),
            &full
        ));
        let long = "文".repeat(1001);
        for row in ["› [Pasted Content 1001 chars]", "› 文   ↑", "› 文"] {
            assert!(!matches_composer(&draft(&[row]), (188, 4), &long));
        }
    }

    // 只用虚构数据重建 TUI 的可见行。前端拿到的每个 Message 必须有可识别的首行，
    // 不允许使用屏幕标题、登录状态、菜单或前一个视图补齐残缺的历史。
    fn room(history: &[&str]) -> Vec<String> {
        let mut lines: Vec<_> = history.iter().map(|s| s.to_string()).collect();
        lines.extend(
            [
                "",
                "",
                "› Message Dot",
                "",
                "  Dot · tab to switch · esc to close",
                "",
            ]
            .map(str::to_owned),
        );
        lines
    }

    #[test]
    fn enter_requires_matching_composer_cursor_and_command_menu() {
        let mut lines = vec![String::new(); 192];
        lines[188] = "› Ask anything".into();
        lines[190] = "  ? for shortcuts · gpt-5".into();
        assert!(ready(&lines, (188, 2)));
        assert!(!ready(&lines, (188, 3)));
        assert!(!ready(&lines, (192, 2)));
        assert!(!ready(&[], (0, 2)));

        lines[188] = "› /dot   ".into();
        assert!(!dot_menu(&lines, (188, 6)));
        lines[190] = "  /dot   open your Dot conversation".into();
        assert!(dot_menu(&lines, (188, 6)));
        assert!(!dot_menu(&lines, (188, 5)));
        assert!(!ready(&lines, (188, 2)));
        assert!(!in_room(&lines));
        lines[188].push('x');
        assert!(!dot_menu(&lines, (188, 6)));
        assert!(!dot_menu(&[], (0, 6)));
    }

    #[test]
    fn selected_dot_above_the_composer_survives_a_prompt_change() {
        // macOS 0.180.0-alpha.5.1 在首帧用 ›，加载状态栏后切到 »。
        // 菜单本身仍以 › 标记选中项，不能要求箭头和输入提示符一致。
        let mut lines = vec![String::new(); 192];
        lines[188] = "› Ask Codex to do anything".into();
        lines[190] = "  GPT-5".into();
        lines[191] = "  ? for shortcuts".into();
        assert!(ready(&lines, (188, 2)));
        lines[188] = "» Ask Codex to do anything".into();
        assert!(ready(&lines, (188, 2)));
        lines[191].clear();
        lines[186] = "› /dot  open your Dot conversation".into();
        for prompt in ["›", "»"] {
            lines[188] = format!("{prompt} /dot   ");
            assert!(dot_menu(&lines, (188, 6)));
            assert!(!dot_menu(&lines, (188, 5)));
            assert!(!dot_menu(&lines, (186, 6)));
        }
        for (row, value) in [
            (186, "  /dot  open your Dot conversation"),
            (186, "› /dots  open your Dot conversation"),
            (186, "› /model  open your Dot conversation"),
            (186, "› /dot  open your Dot conversation now"),
            (186, "  09:40 dot │ › /dot  open your Dot conversation"),
            (187, "› /model  choose a model"),
            (188, "» /do"),
            (188, "» /dot test"),
            (188, "> /dot"),
            (189, "  continuation"),
            (190, "› /model  choose a model"),
        ] {
            let mut changed = lines.clone();
            changed[row] = value.into();
            assert!(!dot_menu(&changed, (188, 6)), "{value}");
        }
        // 旧菜单的说明即使仍在底部，也不能替其他选中项作证。
        lines[186] = "› /model  choose a model".into();
        lines[190] = "  open your Dot conversation".into();
        assert!(!dot_menu(&lines, (188, 6)));
    }

    #[test]
    fn double_angle_input_keeps_the_same_draft_and_cursor_checks() {
        let mut lines = draft(&["» Ask Codex to do anything"]);
        lines[191] = "  ? for shortcuts  ⌃/ to switch · ⌃c to close".into();
        assert!(empty_composer(&lines, (188, 2)));
        let lines = draft(&["» 甲»乙"]);
        assert!(matches_composer(&lines, (188, 7), "甲»乙"));
        assert!(!matches_composer(&lines, (188, 7), "甲›乙"));
        assert!(!matches_composer(&lines, (188, 6), "甲»乙"));
    }

    #[test]
    fn room_hint_must_be_outside_content_and_excludes_the_slash_menu() {
        let mut lines = room(&["    01:50 you │ 整段都不应返回"]);
        // 普通聊天里的模拟消息既不能提供导航提示，也不能通过残留菜单取得读取资格。
        lines[5] = "    01:51 dot │ tab to switch · esc to close".into();
        assert!(!in_room(&lines));
        assert!(messages(&lines).is_empty());
        lines[5] = "  /dot · tab to switch · esc to close".into();
        assert!(!in_room(&lines));
        assert!(messages(&lines).is_empty());
        assert!(!in_room(&[]));
        assert!(messages(&room(&[])).is_empty());
    }

    #[test]
    fn recognizes_both_speakers_reactions_and_trailing_receipts() {
        let lines = room(&[
            "              │ 被截断的上一条",
            "● 标题",
            "👍  00:00 you │ 先看看这段。     ",
            "              │ Read 00:01",
            "    00:01 dot │ 第一段 │ 表格中的分隔线",
            "              │ ",
            "              │     缩进",
            "              │ 00:02 you │ 这仍然是正文",
            "    23:59 you │ Delivered",
            "    23:59 you │ Delivered",
            "              │ Delivered",
            "    23:59 dot │ Read",
        ]);
        let result = messages(&lines);
        assert_eq!(result.len(), 5);
        assert_eq!(
            result[0],
            Message {
                time: "00:00".into(),
                speaker: "you".into(),
                text: "先看看这段。\nRead 00:01".into(),
                mine: true,
            }
        );
        assert_eq!(
            result[1],
            Message {
                time: "00:01".into(),
                speaker: "dot".into(),
                text: "第一段 │ 表格中的分隔线\n\n    缩进\n00:02 you │ 这仍然是正文".into(),
                mine: false,
            }
        );
        // 相同时间发相同文本仍然是两个可见块，不能用时间或内容作为唯一标识去重。
        assert_eq!(result[2], result[3]);
        assert_eq!(result[2].text, "Delivered");
        assert_eq!(result[4].text, "Read");
    }

    #[test]
    fn only_the_latest_outgoing_block_can_be_sending() {
        let mut lines = room(&[
            "    14:00 you │ 上一条",
            "              │ Sending…",
            "    14:01 you │ 新的一条",
            "              │ 第二行",
            "              │ Sending…",
            "    14:02 dot │ 回复",
            "              │ Sending…",
        ]);
        assert!(sending(&lines));
        let result = messages(&lines);
        assert_eq!(result[0].text, "上一条\nSending…");
        assert_eq!(result[1].text, "新的一条\n第二行");
        assert_eq!(result[2].text, "回复\nSending…");
        for row in [
            "              │ Delivered",
            "              │ Read 14:03",
            "              │ Sending...（正文）",
            "         │ Sending…",
            "    14:02 you │ Sending…",
            "",
        ] {
            lines[4] = row.into();
            assert!(!sending(&lines));
        }
        lines[4] = "              │ Sending…".into();
        lines[11].clear();
        assert!(!sending(&lines));
        assert!(!sending(&[]));
    }

    #[test]
    fn new_tail_remains_visible_until_the_prompt_and_never_includes_the_footer() {
        let mut lines = vec![String::new(); 192];
        // 第 187 和 188 行在末六行内，来自全屏渲染中新增的一条短回复。
        lines[186] = "    15:34 you │ 准备完毕".into();
        lines[187] = "              │ Read 15:35".into();
        lines[188] = "› Message Dot".into();
        lines[189] = "    15:35 dot │ 这行属于底栏，不能包含在历史内".into();
        lines[190] = "  Dot".into();
        lines[191] = "  ⌃/ to switch · ⌃c to close".into();
        let result = messages(&lines);
        assert_eq!(result.len(), 1);
        assert_eq!(result[0].text, "准备完毕");
        lines[187] = "    15:35 dot │ 收到".into();
        let result = messages(&lines);
        assert_eq!(result.len(), 2);
        assert_eq!(result[1].text, "收到");
        lines[188].clear();
        assert!(messages(&lines).is_empty());
    }

    #[test]
    fn ignores_bad_headers_and_never_appends_foreign_rows() {
        let lines = room(&[
            "    24:00 dot │ 不存在的小时",
            "    23:60 you │ 不存在的分钟",
            "    00:05 you │    ",
            "    00:06 dot │ 唯一可见的消息",
            "         │ 错列",
            "              │ 已经丢失首行",
            "    00:06 bot │ 未知的作者",
            "                │ 第三方提示",
            "登录错误",
            "    00:07 dot │ ",
        ]);
        let result = messages(&lines);
        assert_eq!(result.len(), 1);
        assert_eq!(result[0].text, "唯一可见的消息");
    }

    #[test]
    fn provisional_dot_text_preserves_word_spacing_url_and_link_paragraphs() {
        // 初次快照及宽屏不可用时也要避免截断网址或把相邻的英文单词粘在一起。
        // 同时仍须把存疑位置交给宽屏复核，不能把推测当作原文。
        let list = format!("1. {}end", "a ".repeat(57));
        let url = format!("看 https://example.org/{}", "a".repeat(97));
        let link = format!("https://example.org/{} 详情", "a".repeat(92));
        for (first, second, expected) in [
            (list.as_str(), "   next", format!("{list} next")),
            (url.as_str(), "b", format!("{url}b")),
            ("下载链接：", link.as_str(), format!("下载链接：\n{link}")),
        ] {
            let (text, uncertain) = render(&[first, second], 14, "dot");
            assert_eq!(text, expected);
            assert_eq!(uncertain, [1]);
        }
    }

    #[test]
    fn rejoins_wrapped_numbered_dot_word() {
        // 首行占 118 列，单个汉字刚好放得下，但放不下完整的“ 助手”。
        let first = format!("1. {} AI", "x".repeat(112));
        let rows = [first.as_str(), "   助手"];
        assert_eq!(body(&rows, 14, "dot"), format!("{first} 助手"));
        // 本人输入的相同文本不能发生改变，否则发送回显核对会失败。
        assert_eq!(body(&rows, 14, "you"), rows.join("\n"));
        // 恰好能容纳完整下一个词时，换行应当来自原文。
        let shorter = format!("1. {} AI", "x".repeat(109));
        let rows = [shorter.as_str(), "   助手"];
        assert_eq!(body(&rows, 14, "dot"), rows.join("\n"));
    }

    #[test]
    fn rejoins_wrapped_numbered_dot_replies() {
        // 用虚构链接复现首行占 95 和 91 列的两个例子，避免将实际聊天内容留在测试里。
        let first = format!("4. (https://example.org/{}) 帮助 AI", "a".repeat(62));
        let second = format!(
            "7. (https://example.org/{}) 为 Claude Code、Codex",
            "b".repeat(44)
        );
        assert_eq!((first.width(), second.width()), (95, 91));
        let lines = room(&[
            &format!("    12:03 dot │ {first}"),
            "              │    助手快速查找并整理最近发布的 30 条示例。",
            &format!("              │ {second}"),
            "              │    等工具提供示例数据，方便开发者在本地复现问题。",
        ]);
        let result = messages(&lines);
        assert_eq!(result.len(), 1);
        assert_eq!(
            result[0].text,
            format!("{first} 助手快速查找并整理最近发布的 30 条示例。\n{second} 等工具提供示例数据，方便开发者在本地复现问题。")
        );
    }

    #[test]
    fn reflows_each_physical_row_and_keeps_list_boundaries() {
        // 两位数序号的首行与续行前缀宽度不同，计算第三行时必须算入第二行的缩进。
        let first = format!("10. {} AI", "a".repeat(110));
        let second = format!("   {} 和", "b".repeat(111));
        let bullet = format!("• {} AI", "c".repeat(113));
        let rows = [
            first.as_str(),
            second.as_str(),
            "   Codex 一起",
            "   手动换行",
            "",
            bullet.as_str(),
            "  助手",
        ];
        assert_eq!(
            body(&rows, 14, "dot"),
            format!(
                "{first} {} Codex 一起\n   手动换行\n\n{bullet} 助手",
                second.trim_start()
            )
        );
    }

    #[test]
    fn preserves_code_nested_items_and_unrelated_lines_after_links() {
        let long = format!("1. https://example.org/{}", "a".repeat(97));
        assert_eq!(long.width(), 120);
        for next in [
            "2. 下一项",
            "   - 子项",
            "   1. 子项",
            "    代码",
            "无缩进的新段落",
        ] {
            assert_eq!(body(&[&long, next], 14, "dot"), format!("{long}\n{next}"));
        }
        let plain = format!("https://example.org/{} AI", "b".repeat(95));
        assert_eq!(
            body(&[&plain, "助手", "", "新段"], 14, "dot"),
            format!("{plain} 助手\n\n新段")
        );
        // 混排中的完整英文单词刚好落在行尾也要恢复分词空格。单独一行的链接
        // 则缺少混排证据，不能只因下一行比较长就吃掉它们之间的换行。
        let full = format!("1. https://example.org/{} AI", "a".repeat(94));
        assert_eq!(full.width(), 120);
        assert_eq!(body(&[&full, "   助手"], 14, "dot"), format!("{full} 助手"));
        let prefix = "中".repeat(60);
        assert_eq!(
            body(&[&prefix, &full, "助手"], 14, "you"),
            format!("{prefix}{full}助手")
        );
        let link = format!("https://example.org/{}", "a".repeat(96));
        let rows = [link.as_str(), "另一段正文"];
        assert_eq!(body(&rows, 14, "dot"), rows.join("\n"));
    }

    #[test]
    fn reflows_full_width_chinese_without_losing_hard_breaks_or_code() {
        let full = "林".repeat(60);
        let nearly_full = "x".repeat(119);
        let code = format!("    {}", "a".repeat(116));
        assert_eq!(
            body(&[&full, "续接", "新段"], 14, "dot"),
            format!("{full}续接\n新段")
        );
        assert_eq!(
            body(&[&nearly_full, "汉字"], 14, "dot"),
            format!("{nearly_full}汉字")
        );
        assert_eq!(body(&[&code, "尾行"], 14, "dot"), format!("{code}\n尾行"));
        assert_eq!(
            body(&[&full, "", "空行"], 14, "dot"),
            format!("{full}\n\n空行")
        );
    }
}
