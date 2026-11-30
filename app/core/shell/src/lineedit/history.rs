// ArchoeraMvsync UI
// Copyright (C) 2026 Archoera && BetaStudio2
// SPDX-License-Identifier: AGPL-3.0-or-later

//! 会话内命令历史（↑/↓ 导航与草稿还原）。

// ── 会话历史 ─────────────────────────────────────────────────────

/// 会话内命令历史（跨会话不持久化）。
#[derive(Default)]
pub struct History {
    items: Vec<String>,
    /// 当前定位：`len()` 表示"未在翻历史"。
    idx: usize,
    /// 进入历史前的当前行，供下翻回到底部时还原。
    stash: String,
}

impl History {
    pub fn add(&mut self, line: &str) {
        if line.trim().is_empty() {
            return;
        }
        if self.items.last().map(String::as_str) != Some(line) {
            self.items.push(line.to_string());
        }
        self.reset();
    }

    pub(super) fn reset(&mut self) {
        self.idx = self.items.len();
        self.stash.clear();
    }

    pub fn is_empty(&self) -> bool {
        self.items.is_empty()
    }

    /// 上翻一条；返回要替换的整行文本。已在最旧处返回 `None`。
    pub fn prev(&mut self, current: &str) -> Option<String> {
        if self.is_empty() || self.idx == 0 {
            return None;
        }
        if self.idx == self.items.len() {
            self.stash = current.to_string();
        }
        self.idx -= 1;
        Some(self.items[self.idx].clone())
    }

    /// 下翻一条；回到当前行时还原 `stash`。已在最新处返回 `None`。
    pub fn next(&mut self) -> Option<String> {
        if self.idx >= self.items.len() {
            return None;
        }
        self.idx += 1;
        if self.idx == self.items.len() {
            Some(std::mem::take(&mut self.stash))
        } else {
            Some(self.items[self.idx].clone())
        }
    }
}
