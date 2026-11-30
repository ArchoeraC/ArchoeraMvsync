// ArchoeraMvsync UI
// Copyright (C) 2026 Archoera && BetaStudio2
// SPDX-License-Identifier: AGPL-3.0-or-later

//! 单行渲染：横向滚动窗口计算与 ANSI 重绘（绝不触发终端换行）。

use super::Editor;
use crate::width::char_width;

impl Editor {
    /// 编辑器固定单行：为光标预留最右侧一列，避免触发终端自动换行。
    pub(super) fn avail(&self) -> usize {
        self.cols.saturating_sub(self.prompt_w + 1).max(1)
    }

    pub(super) fn move_to_end(&mut self, write: &mut dyn FnMut(&str)) {
        if self.buf.cursor() != self.buf.len() {
            self.buf.end();
            let s = self.paint();
            write(&s);
        }
    }

    /// 调整横向滚动，使光标可见（单行渲染，绝不触发换行）。
    pub(super) fn adjust_scroll(&mut self) -> usize {
        let avail = self.avail();
        let total = self.buf.width();
        let cw = self.buf.width_before_cursor();
        if total <= avail {
            self.scroll = 0;
        } else {
            if cw < self.scroll {
                self.scroll = cw;
            } else if cw >= self.scroll + avail {
                self.scroll = cw + 1 - avail;
            }
            if self.scroll > total {
                self.scroll = total;
            }
        }
        avail
    }

    /// 返回恰好放得下的可见文本，以及其显示宽度。
    pub(super) fn visible(&self, avail: usize) -> (String, usize) {
        let mut col = 0usize;
        let mut out = String::new();
        let mut out_w = 0usize;
        for &c in &self.buf.chars {
            let w = char_width(c);
            let start = col;
            col += w;
            if start + w <= self.scroll {
                continue;
            }
            if start < self.scroll {
                // 宽字符跨越左边界：隐藏部分以空格占位，避免错位。
                let shown = start + w - self.scroll;
                out.extend(std::iter::repeat(' ').take(shown));
                out_w += shown;
                continue;
            }
            if out_w + w > avail {
                break;
            }
            out.push(c);
            out_w += w;
        }
        (out, out_w)
    }

    pub(super) fn paint(&mut self) -> String {
        let avail = self.adjust_scroll();
        let (visible, vis_w) = self.visible(avail);
        let cw = self.buf.width_before_cursor();
        let end_col = self.prompt_w + vis_w;
        let cur_col = self.prompt_w + cw.saturating_sub(self.scroll).min(vis_w);
        let back = end_col.saturating_sub(cur_col);

        let mut s = String::with_capacity(self.prompt.len() + visible.len() + 24);
        s.push('\r');
        s.push_str(&self.prompt);
        s.push_str(&visible);
        s.push_str("\x1b[K");
        if back > 0 {
            s.push_str(&format!("\x1b[{back}D"));
        }
        s
    }
}
