//! 用同一个 Dot 终端的两次排版核对换行。没有稳定的消息 ID，只有两边的可见尾部
//! 对齐且非排版字符逐个相同时才采信宽屏。所有临时状态随本次查看关闭而释放。
use super::screen::{Block, Message};
use std::time::{Duration, Instant};

/// 单次快照可能有多处歧义，一次重排一起核对。等待输入稍微稳定，避免流式回复
/// 每增加几个字就切换尺寸。相同内容的光标闪烁不会不断推迟核对。
const SETTLE: Duration = Duration::from_millis(400);

#[derive(Default)]
pub(super) struct Review {
    checked: Vec<(Block, String)>,
    pending: Vec<Block>,
    due: Option<Instant>,
}

impl Review {
    pub fn due(&self, now: Instant) -> bool {
        self.due.is_some_and(|at| now >= at)
    }

    /// ConPTY 改变缓冲区时会先重放上个尺寸的内容，页脚和光标也可能完整。
    /// 对照调宽前的物理行，不能仅凭看到了 Dot 标题就认定 CLI 已完成重绘。
    #[cfg(windows)]
    pub fn wide_ready(&self, blocks: &[Block]) -> bool {
        self.pending != blocks && self.aligned_tail(blocks).is_some()
    }

    /// 原屏完整恢复或末尾新增回复时可以立即继续。若遇到流式更新、滚屏等，
    /// 给 CLI 留足时间重绘，且不能放行整份宽屏副本或其中独有的旧记录。
    #[cfg(windows)]
    pub fn restored(&self, blocks: &[Block], wide: &[Block], expired: bool) -> bool {
        if blocks.starts_with(&self.pending) {
            return true;
        }
        if !expired || blocks == wide {
            return false;
        }
        let extra = wide.len().saturating_sub(self.pending.len());
        !wide[..extra]
            .iter()
            .any(|item| !self.pending.contains(item) && blocks.contains(item))
    }

    /// 核对结果只作用于下发的正文。终端驱动核对发送回显时仍使用正常宽度下的
    /// 原始解析结果，绝不对本人消息做二次排版。
    pub fn present(
        &mut self,
        blocks: Vec<Block>,
        messages: &mut [Message],
        uncertain: &[usize],
        now: Instant,
    ) -> bool {
        self.checked.retain(|(key, _)| blocks.contains(key));
        let mut needed = false;
        for &i in uncertain {
            if let Some((_, text)) = self.checked.iter().find(|(key, _)| *key == blocks[i]) {
                messages[i].text.clone_from(text);
            } else {
                needed = true;
            }
        }
        if !needed {
            self.pending.clear();
            self.due = None;
            return false;
        }
        if self.pending != blocks {
            self.pending = blocks;
            self.due = Some(now + SETTLE);
        }
        self.due(now)
    }

    /// 宽屏会多露出若干较早的消息，只按尾部逐条核对。判断重绘完成与
    /// 最终采信宽屏时使用同一规则，避免把分批到达的残缺画面视作完整回复。
    fn aligned_tail<'a>(&self, wide: &'a [Block]) -> Option<&'a [Block]> {
        wide.len()
            .checked_sub(self.pending.len())
            .map(|start| &wide[start..])
            .filter(|tail| {
                self.pending.iter().zip(*tail).all(|(a, b)| {
                    a.raw.time == b.raw.time
                        && a.raw.speaker == b.raw.speaker
                        && a.raw
                            .text
                            .chars()
                            .filter(visible)
                            .eq(b.raw.text.chars().filter(visible))
                })
            })
    }

    /// 期间有新消息、内容变化、重复块无法区分或重绘超时，则沿用已经展示的
    /// 结果，不在同一批内容上反复重试。
    pub fn finish(&mut self, wide: &[Block]) {
        self.due = None;
        let tail = self.aligned_tail(wide);
        let normal = std::mem::take(&mut self.pending);
        for (i, item) in normal.iter().enumerate() {
            let (fallback, uncertain) = item.display();
            if uncertain.is_empty() || self.checked.iter().any(|(key, _)| key == item) {
                continue;
            }
            let text = match tail {
                Some(items) if normal.iter().filter(|b| *b == item).count() == 1 => {
                    reconcile(&item.raw.text, &items[i].raw.text, &uncertain)
                }
                _ => fallback.text,
            };
            self.checked.push((item.clone(), text));
        }
    }
}

fn visible(c: &char) -> bool {
    !matches!(c, ' ' | '\n')
}

/// 调用者已经核对非排版字符完全一致。只检查窄屏的换行位置：若宽屏仍在此处
/// 换行，就保留原来的分段和缩进；否则恢复宽屏中这两个字之间实际出现的空格。
/// 宽屏在其他位置新增的折行不参与输出，空白行也不会被压缩。
fn reconcile(mut normal: &str, mut wide: &str, uncertain: &[usize]) -> String {
    let mut text = String::with_capacity(normal.len());
    let mut row = 0;
    while !normal.is_empty() {
        let a = normal.trim_start_matches([' ', '\n']);
        let b = wide.trim_start_matches([' ', '\n']);
        let gap = &normal[..normal.len() - a.len()];
        let other = &wide[..wide.len() - b.len()];
        let breaks = gap.bytes().filter(|&b| b == b'\n').count();
        row += breaks;
        if breaks == 1 && uncertain.binary_search(&row).is_ok() && !other.contains('\n') {
            text.push_str(other);
        } else {
            text.push_str(gap);
        }
        let Some(ch) = a.chars().next() else { break };
        text.push(ch);
        normal = &a[ch.len_utf8()..];
        wide = &b[ch.len_utf8()..];
    }
    text
}

#[cfg(test)]
mod tests {
    use super::super::screen;
    use super::*;

    #[test]
    fn keep_shared_breaks_and_use_only_spaces_from_wider_rows() {
        assert_eq!(
            reconcile("这里刚好满行\n新段", "这里刚好满行\n新段", &[1]),
            "这里刚好满行\n新段"
        );
        assert_eq!(
            reconcile(
                "4. 使用 AI\n   助手\n\n下一段",
                "4. 使用 AI 助\n   手\n\n下一段",
                &[1]
            ),
            "4. 使用 AI 助手\n\n下一段"
        );
        assert_eq!(reconcile("文字\n继续", "文字继续", &[1]), "文字继续");
        assert_eq!(
            reconcile("说明\n    代码\n文字\n继续", "说明 代码 文字继续", &[3]),
            "说明\n    代码\n文字继续"
        );
    }

    fn sample(text: &str, second: &str) -> Vec<Block> {
        let mut lines = vec![
            format!("    10:25 dot │ {text}"),
            format!("              │ {second}"),
        ];
        lines.extend(
            [
                "",
                "› Message Dot",
                "",
                "  Dot · tab to switch · esc to close",
                "",
            ]
            .map(str::to_owned),
        );
        screen::blocks(&lines)
    }

    #[test]
    #[cfg(windows)]
    fn restoring_accepts_new_replies_but_never_a_wide_only_prefix() {
        // 两种尺寸的首条消息都很短，完全相同。新增回复不能让首条相等
        // 被误判成仍停在宽屏，也不能只看数量就把上一屏多露出的历史放行。
        let first = sample("共同首条", "短句");
        let mut normal = first.clone();
        normal.extend(sample(&"x".repeat(120), "段落"));
        let mut review = Review::default();
        let mut messages: Vec<_> = normal.iter().map(|block| block.display().0).collect();
        review.present(normal.clone(), &mut messages, &[1], Instant::now());
        let mut wide = first;
        wide.extend(sample(&"x".repeat(119), "x段落"));
        assert!(!review.wide_ready(&normal));
        assert!(!review.wide_ready(&wide[..1]));
        assert!(review.wide_ready(&wide));
        let mut appended = normal.clone();
        appended.extend(sample("新回复", "后续"));
        assert!(review.restored(&appended, &wide, false));
        assert!(!review.restored(&wide, &wide, false));
        let mut older = sample("仅宽屏可见的旧消息", "不能发布");
        older.extend(wide);
        assert!(!review.restored(&older, &older, true));
        assert!(review.restored(&normal, &older, false));
    }

    #[test]
    fn changed_wide_history_falls_back_and_does_not_loop() {
        let long = "x".repeat(120);
        let history = sample(&long, "新段");
        let mut messages = vec![history[0].display().0];
        let mut review = Review::default();
        let now = Instant::now();
        assert!(!review.present(history.clone(), &mut messages, &[0], now));
        assert!(review.present(history.clone(), &mut messages, &[0], now + SETTLE));
        review.finish(&sample(&long, "其他正文"));
        assert!(!review.present(history, &mut messages, &[0], now + SETTLE));
        assert!(!review.due(now + SETTLE));
        assert_eq!(messages[0].text, format!("{long}新段"));
    }
}
