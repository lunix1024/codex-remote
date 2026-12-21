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

    /// 宽屏会多露出若干较早的消息，只按尾部逐条核对。期间有新消息、内容变化、
    /// 重复块无法区分或重绘超时，则沿用已经展示的结果，不在同一批内容上反复重试。
    pub fn finish(&mut self, wide: &[Block]) {
        self.due = None;
        let normal = std::mem::take(&mut self.pending);
        let tail = wide
            .len()
            .checked_sub(normal.len())
            .map(|start| &wide[start..])
            .filter(|tail| {
                normal.iter().zip(*tail).all(|(a, b)| {
                    a.raw.time == b.raw.time
                        && a.raw.speaker == b.raw.speaker
                        && a.raw
                            .text
                            .chars()
                            .filter(visible)
                            .eq(b.raw.text.chars().filter(visible))
                })
            });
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
