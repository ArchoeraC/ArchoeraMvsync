// ArchoeraMvsync UI
// Copyright (C) 2026 Archoera && BetaStudio2
// SPDX-License-Identifier: AGPL-3.0-or-later

//! 编辑器状态与事件循环：读取按键、更新缓冲/历史、驱动重绘。

use super::keys::{Key, KeyParser};
use super::{History, LineBuffer};
use crate::term::RawInput;
use crate::width::display_width;
use std::io::Write;

// ── 编辑器 ───────────────────────────────────────────────────────

/// `read_line` 的结果。
pub enum Outcome {
    Line(String),
    /// Ctrl-C：放弃当前输入，继续 REPL。
    Cancel,
    /// Ctrl-D（空行）或输入流结束。
    Eof,
}

/// 单行编辑器：维护输入缓冲与历史，负责重绘。
pub struct Editor {
    pub(super) prompt: String,
    pub(super) prompt_w: usize,
    pub(super) cols: usize,
    pub(super) buf: LineBuffer,
    history: History,
    /// 横向滚动：左侧已隐藏的显示列数（保证长行不换行、始终单行）。
    pub(super) scroll: usize,
}

impl Editor {
    /// `prompt` 可含 ANSI 样式；`cols` 为终端列数。
    pub fn new(prompt: String, cols: usize) -> Self {
        let prompt_w = display_width(&prompt);
        Editor {
            prompt,
            prompt_w,
            cols: cols.max(1),
            buf: LineBuffer::default(),
            history: History::default(),
            scroll: 0,
        }
    }

    pub fn remember(&mut self, line: &str) {
        self.history.add(line);
    }

    /// 读取一行（`raw` 须已进入原始模式）。
    pub fn read_line(&mut self, raw: &mut RawInput) -> Outcome {
        let mut next = || raw.read_byte();
        let mut write = |s: &str| {
            let mut out = std::io::stdout();
            let _ = out.write_all(s.as_bytes());
            let _ = out.flush();
        };
        self.read_with(&mut next, &mut write)
    }

    /// 事件循环。读字节与写输出以闭包注入，便于用脚本化输入做确定性单测。
    pub(super) fn read_with(
        &mut self,
        next: &mut dyn FnMut() -> Option<u8>,
        write: &mut dyn FnMut(&str),
    ) -> Outcome {
        self.buf.clear();
        self.history.reset();
        self.scroll = 0;
        let first = self.paint();
        write(&first);

        let mut parser = KeyParser::new();
        loop {
            let Some(byte) = next() else {
                write("\r\n");
                return Outcome::Eof;
            };
            let Some(key) = parser.feed(byte) else {
                continue;
            };
            let changed = match key {
                Key::Enter => {
                    self.move_to_end(write);
                    write("\r\n");
                    return Outcome::Line(self.buf.as_string());
                }
                Key::Cancel => {
                    self.move_to_end(write);
                    write("^C\r\n");
                    return Outcome::Cancel;
                }
                Key::CtrlD => {
                    if self.buf.is_empty() {
                        write("\r\n");
                        return Outcome::Eof;
                    }
                    self.buf.delete()
                }
                Key::Char(c) => {
                    self.buf.insert(c);
                    true
                }
                Key::Backspace => self.buf.backspace(),
                Key::Delete => self.buf.delete(),
                Key::Left => self.buf.left(),
                Key::Right => self.buf.right(),
                Key::Home => self.buf.home(),
                Key::End => self.buf.end(),
                Key::KillToEnd => self.buf.kill_to_end(),
                Key::KillToStart => self.buf.kill_to_start(),
                Key::DeleteWord => self.buf.delete_word(),
                Key::Up => {
                    if let Some(line) = self.history.prev(&self.buf.as_string()) {
                        self.buf.set(&line);
                        self.scroll = 0;
                        true
                    } else {
                        false
                    }
                }
                Key::Down => {
                    if let Some(line) = self.history.next() {
                        self.buf.set(&line);
                        self.scroll = 0;
                        true
                    } else {
                        false
                    }
                }
                Key::ClearScreen => {
                    write("\x1b[2J\x1b[H");
                    true
                }
                Key::Ignore => false,
            };
            if changed {
                let s = self.paint();
                write(&s);
            }
        }
    }
}
