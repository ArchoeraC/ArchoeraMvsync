// ArchoeraMvsync UI
// Copyright (C) 2026 Archoera && BetaStudio2
// SPDX-License-Identifier: AGPL-3.0-or-later

//! 终端按键解析：字节流 → [`Key`] 的状态机（CSI / SS3 / UTF-8）。

// ── 按键 ─────────────────────────────────────────────────────────

/// 一次按键（已从字节流解析）。
#[derive(Debug, PartialEq, Eq)]
pub enum Key {
    Char(char),
    Enter,
    Backspace,
    Delete,
    Left,
    Right,
    Home,
    End,
    Up,
    Down,
    KillToEnd,
    KillToStart,
    DeleteWord,
    ClearScreen,
    /// Ctrl-C：放弃当前行。
    Cancel,
    /// Ctrl-D：空行时为 EOF，否则删除光标处字符。
    CtrlD,
    Ignore,
}

#[derive(Default)]
enum ParseState {
    #[default]
    Ground,
    /// 刚读到 `ESC`。
    Escape,
    /// `ESC [` / `ESC O` 之后，累积参数字节。
    Csi(Vec<u8>),
    /// 多字节 UTF-8 字符累积中。
    Utf8(Vec<u8>),
}

/// 字节流 → [`Key`] 的状态机（每字节最多产出一个按键）。
#[derive(Default)]
pub struct KeyParser {
    state: ParseState,
}

impl KeyParser {
    pub fn new() -> Self {
        Self::default()
    }

    /// 喂入一个字节；若拼出一个完整按键则返回它，否则返回 `None`。
    pub fn feed(&mut self, byte: u8) -> Option<Key> {
        let state = std::mem::take(&mut self.state);
        let (next, key) = match state {
            ParseState::Ground => ground(byte),
            ParseState::Escape => escape(byte),
            ParseState::Csi(params) => csi_step(params, byte),
            ParseState::Utf8(buf) => utf8_step(buf, byte),
        };
        self.state = next;
        key
    }
}

fn ground(b: u8) -> (ParseState, Option<Key>) {
    let key = match b {
        0x1b => return (ParseState::Escape, None),
        0x0d | 0x0a => Key::Enter,
        0x7f | 0x08 => Key::Backspace,
        0x01 => Key::Home,
        0x02 => Key::Left,
        0x03 => Key::Cancel,
        0x04 => Key::CtrlD,
        0x05 => Key::End,
        0x06 => Key::Right,
        0x0b => Key::KillToEnd,
        0x0c => Key::ClearScreen,
        0x0e => Key::Down,
        0x10 => Key::Up,
        0x15 => Key::KillToStart,
        0x17 => Key::DeleteWord,
        0x00 | 0x09 | 0x1a => Key::Ignore,
        b if b >= 0x80 => return (ParseState::Utf8(vec![b]), None),
        0x20..=0x7e => Key::Char(b as char),
        _ => Key::Ignore,
    };
    (ParseState::Ground, Some(key))
}

fn escape(b: u8) -> (ParseState, Option<Key>) {
    match b {
        b'[' | b'O' => (ParseState::Csi(Vec::new()), None),
        // Alt+键 等：忽略整个组合。
        _ => (ParseState::Ground, Some(Key::Ignore)),
    }
}

fn csi_step(mut params: Vec<u8>, b: u8) -> (ParseState, Option<Key>) {
    if (0x40..=0x7e).contains(&b) {
        return (ParseState::Ground, Some(map_csi(&params, b)));
    }
    if params.len() >= 16 {
        // 异常长序列：丢弃，避免状态机被拖住。
        return (ParseState::Ground, Some(Key::Ignore));
    }
    params.push(b);
    (ParseState::Csi(params), None)
}

fn map_csi(params: &[u8], final_byte: u8) -> Key {
    match final_byte {
        b'A' => Key::Up,
        b'B' => Key::Down,
        b'C' => Key::Right,
        b'D' => Key::Left,
        b'H' => Key::Home,
        b'F' => Key::End,
        b'~' => match params {
            b"1" | b"7" => Key::Home,
            b"3" => Key::Delete,
            b"4" | b"8" => Key::End,
            _ => Key::Ignore,
        },
        _ => Key::Ignore,
    }
}

fn utf8_len(b: u8) -> usize {
    match b {
        0xc2..=0xdf => 2,
        0xe0..=0xef => 3,
        0xf0..=0xf4 => 4,
        _ => 0,
    }
}

fn utf8_step(mut buf: Vec<u8>, b: u8) -> (ParseState, Option<Key>) {
    buf.push(b);
    let need = utf8_len(buf[0]);
    if need == 0 || buf.len() > need {
        return (ParseState::Ground, Some(Key::Ignore));
    }
    if buf.len() < need {
        return (ParseState::Utf8(buf), None);
    }
    let key = std::str::from_utf8(&buf)
        .ok()
        .and_then(|s| s.chars().next())
        .map(Key::Char)
        .unwrap_or(Key::Ignore);
    (ParseState::Ground, Some(key))
}
