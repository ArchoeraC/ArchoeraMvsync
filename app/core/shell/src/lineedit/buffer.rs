// ArchoeraMvsync UI
// Copyright (C) 2026 Archoera && BetaStudio2
// SPDX-License-Identifier: AGPL-3.0-or-later

//! 编辑缓冲：以字符为单位维护内容与光标（CJK 感知的显示宽度）。

use crate::width::char_width;

// ── 行缓冲 ───────────────────────────────────────────────────────

/// 以字符为单位维护的编辑缓冲（显示宽度经 [`char_width`] 计算，CJK 感知）。
#[derive(Default)]
pub struct LineBuffer {
    pub(super) chars: Vec<char>,
    cursor: usize,
}

impl LineBuffer {
    pub fn clear(&mut self) {
        self.chars.clear();
        self.cursor = 0;
    }

    /// 用整行文本替换缓冲，光标置于行尾（历史导航用）。
    pub fn set(&mut self, s: &str) {
        self.chars = s.chars().collect();
        self.cursor = self.chars.len();
    }

    pub fn as_string(&self) -> String {
        self.chars.iter().collect()
    }

    pub fn is_empty(&self) -> bool {
        self.chars.is_empty()
    }

    pub fn cursor(&self) -> usize {
        self.cursor
    }

    pub fn len(&self) -> usize {
        self.chars.len()
    }

    pub fn insert(&mut self, c: char) {
        self.chars.insert(self.cursor, c);
        self.cursor += 1;
    }

    pub fn backspace(&mut self) -> bool {
        if self.cursor == 0 {
            return false;
        }
        self.cursor -= 1;
        self.chars.remove(self.cursor);
        true
    }

    pub fn delete(&mut self) -> bool {
        if self.cursor >= self.chars.len() {
            return false;
        }
        self.chars.remove(self.cursor);
        true
    }

    pub fn left(&mut self) -> bool {
        if self.cursor == 0 {
            false
        } else {
            self.cursor -= 1;
            true
        }
    }

    pub fn right(&mut self) -> bool {
        if self.cursor >= self.chars.len() {
            false
        } else {
            self.cursor += 1;
            true
        }
    }

    pub fn home(&mut self) -> bool {
        if self.cursor == 0 {
            false
        } else {
            self.cursor = 0;
            true
        }
    }

    pub fn end(&mut self) -> bool {
        if self.cursor == self.chars.len() {
            false
        } else {
            self.cursor = self.chars.len();
            true
        }
    }

    pub fn kill_to_end(&mut self) -> bool {
        if self.cursor >= self.chars.len() {
            return false;
        }
        self.chars.truncate(self.cursor);
        true
    }

    pub fn kill_to_start(&mut self) -> bool {
        if self.cursor == 0 {
            return false;
        }
        self.chars.drain(..self.cursor);
        self.cursor = 0;
        true
    }

    pub fn delete_word(&mut self) -> bool {
        if self.cursor == 0 {
            return false;
        }
        let mut start = self.cursor;
        while start > 0 && self.chars[start - 1].is_whitespace() {
            start -= 1;
        }
        while start > 0 && !self.chars[start - 1].is_whitespace() {
            start -= 1;
        }
        if start == self.cursor {
            return false;
        }
        self.chars.drain(start..self.cursor);
        self.cursor = start;
        true
    }

    /// 整行显示宽度。
    pub fn width(&self) -> usize {
        self.chars.iter().map(|&c| char_width(c)).sum()
    }

    /// 光标之前的显示宽度。
    pub fn width_before_cursor(&self) -> usize {
        self.chars[..self.cursor]
            .iter()
            .map(|&c| char_width(c))
            .sum()
    }
}
