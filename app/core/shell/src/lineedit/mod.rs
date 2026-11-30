// ArchoeraMvsync UI
// Copyright (C) 2026 Archoera && BetaStudio2
// SPDX-License-Identifier: AGPL-3.0-or-later

//! 交互式行编辑器：原始模式 + 转义序列解析 + 命令历史。
//!
//! REPL 用它替代裸 `lines()`：在规范（cooked）模式下 tty 行规程不提供历史与
//! 光标移动，方向键会被当成 `^[[A` 之类的转义字节塞进输入行（Windows 因宿主终端
//! 自带行编辑而"看起来能用"）。这里三端统一关闭行规程并自行解析按键，使
//! ←/→ 移动光标、↑/↓ 翻历史、Home/End、Ctrl-A/E/U/K/W/L 等在各平台一致。
//!
//! 纯逻辑（[`KeyParser`] / [`LineBuffer`] / [`Editor`] 的窗口计算与历史）与终端
//! IO 分离，便于确定性单测；实际读字节由 [`RawInput`] 承担。
//!
//! 实现按职责拆分：`keys`（按键解析）、`buffer`（编辑缓冲）、`history`
//! （会话历史）、`editor`（状态与事件循环）、`render`（单行渲染）。

mod buffer;
mod editor;
mod history;
mod keys;
mod render;

pub use buffer::LineBuffer;
pub use editor::{Editor, Outcome};
pub use history::History;
// 保留原 `lineedit::{Key, KeyParser}` 的 crate 内可见性（当前由单测使用）。
#[allow(unused_imports)]
pub use keys::{Key, KeyParser};

#[cfg(test)]
mod tests {
    use super::*;

    fn feed_all(parser: &mut KeyParser, bytes: &[u8]) -> Vec<Key> {
        bytes.iter().filter_map(|&b| parser.feed(b)).collect()
    }

    #[test]
    fn arrow_keys_from_csi() {
        let mut p = KeyParser::new();
        assert_eq!(feed_all(&mut p, b"\x1b[A"), vec![Key::Up]);
        assert_eq!(feed_all(&mut p, b"\x1b[B"), vec![Key::Down]);
        assert_eq!(feed_all(&mut p, b"\x1b[C"), vec![Key::Right]);
        assert_eq!(feed_all(&mut p, b"\x1b[D"), vec![Key::Left]);
    }

    #[test]
    fn application_cursor_keys_from_ss3() {
        let mut p = KeyParser::new();
        assert_eq!(feed_all(&mut p, b"\x1bOA"), vec![Key::Up]);
        assert_eq!(feed_all(&mut p, b"\x1bOD"), vec![Key::Left]);
    }

    #[test]
    fn tilde_sequences() {
        let mut p = KeyParser::new();
        assert_eq!(feed_all(&mut p, b"\x1b[H"), vec![Key::Home]);
        assert_eq!(feed_all(&mut p, b"\x1b[F"), vec![Key::End]);
        assert_eq!(feed_all(&mut p, b"\x1b[3~"), vec![Key::Delete]);
        assert_eq!(feed_all(&mut p, b"\x1b[1~"), vec![Key::Home]);
        assert_eq!(feed_all(&mut p, b"\x1b[4~"), vec![Key::End]);
        assert_eq!(feed_all(&mut p, b"\x1b[5~"), vec![Key::Ignore]);
    }

    #[test]
    fn control_and_printable_keys() {
        let mut p = KeyParser::new();
        assert_eq!(feed_all(&mut p, &[0x01]), vec![Key::Home]);
        assert_eq!(feed_all(&mut p, &[0x05]), vec![Key::End]);
        assert_eq!(feed_all(&mut p, &[0x15]), vec![Key::KillToStart]);
        assert_eq!(feed_all(&mut p, &[0x0b]), vec![Key::KillToEnd]);
        assert_eq!(feed_all(&mut p, &[0x17]), vec![Key::DeleteWord]);
        assert_eq!(feed_all(&mut p, &[0x03]), vec![Key::Cancel]);
        assert_eq!(feed_all(&mut p, &[0x04]), vec![Key::CtrlD]);
        assert_eq!(feed_all(&mut p, &[0x0d]), vec![Key::Enter]);
        assert_eq!(feed_all(&mut p, &[0x7f]), vec![Key::Backspace]);
        assert_eq!(feed_all(&mut p, b"a"), vec![Key::Char('a')]);
    }

    #[test]
    fn multibyte_char_assembles() {
        let mut p = KeyParser::new();
        let bytes = "我".as_bytes();
        assert_eq!(p.feed(bytes[0]), None);
        assert_eq!(p.feed(bytes[1]), None);
        assert_eq!(p.feed(bytes[2]), Some(Key::Char('我')));
    }

    #[test]
    fn line_buffer_edits() {
        let mut b = LineBuffer::default();
        for c in "abc".chars() {
            b.insert(c);
        }
        assert_eq!(b.as_string(), "abc");
        assert!(b.backspace());
        assert_eq!(b.as_string(), "ab");
        assert!(b.home());
        assert!(b.delete());
        assert_eq!(b.as_string(), "b");
        assert!(b.end());
        assert!(b.kill_to_start());
        assert_eq!(b.as_string(), "");
        assert!(!b.kill_to_start());

        b.set("foo bar baz");
        assert!(b.delete_word());
        assert_eq!(b.as_string(), "foo bar ");
        assert!(b.delete_word());
        assert_eq!(b.as_string(), "foo ");
    }

    #[test]
    fn line_buffer_cjk_width() {
        let mut b = LineBuffer::default();
        b.set("阿Yue");
        assert_eq!(b.width(), 2 + 3);
        assert!(b.home());
        assert!(b.right());
        assert_eq!(b.width_before_cursor(), 2);
    }

    #[test]
    fn history_prev_next_with_stash() {
        let mut h = History::default();
        h.add("one");
        h.add("two");
        h.add("one"); // 非连续重复，保留
        h.add("one"); // 连续重复，忽略

        assert_eq!(h.prev("draft").as_deref(), Some("one"));
        assert_eq!(h.prev("").as_deref(), Some("two"));
        assert_eq!(h.prev("").as_deref(), Some("one"));
        assert_eq!(h.prev(""), None);
        assert_eq!(h.next().as_deref(), Some("two"));
        assert_eq!(h.next().as_deref(), Some("one"));
        assert_eq!(h.next().as_deref(), Some("draft"));
        assert_eq!(h.next(), None);
    }

    #[test]
    fn history_ignores_blank() {
        let mut h = History::default();
        h.add("   ");
        h.add("");
        assert!(h.is_empty());
    }

    #[test]
    fn read_with_scripted_input_end_to_end() {
        let mut e = Editor::new("p> ".to_string(), 40);
        // 脚本：abc↵ | ↑（召回）←X↵ | Ctrl-C | Ctrl-D
        let mut input: Vec<u8> = Vec::new();
        input.extend_from_slice(b"abc\r");
        input.extend_from_slice(b"\x1b[A\x1b[DX\r");
        input.push(0x03);
        input.push(0x04);
        let mut idx = 0usize;
        let mut next = move || {
            let b = input.get(idx).copied();
            idx += 1;
            b
        };
        let mut sink = String::new();
        let mut write = |s: &str| sink.push_str(s);

        assert!(matches!(e.read_with(&mut next, &mut write), Outcome::Line(l) if l == "abc"));
        e.remember("abc");
        assert!(matches!(e.read_with(&mut next, &mut write), Outcome::Line(l) if l == "abXc"));
        assert!(matches!(
            e.read_with(&mut next, &mut write),
            Outcome::Cancel
        ));
        assert!(matches!(e.read_with(&mut next, &mut write), Outcome::Eof));
    }

    #[test]
    fn scroll_keeps_cursor_visible_and_single_row() {
        // prompt "abc> " 宽 5，列宽 20 → avail = 20 - (5+1) = 14。
        let mut e = Editor::new("abc> ".to_string(), 20);
        e.buf.set("abcdefghijklmnopqrstuvwxyz"); // 26 列 > 14
        let avail = e.adjust_scroll();
        assert_eq!(avail, 14);
        // 光标在行尾：窗口滚到尾部，且末列留给光标。
        assert!(e.scroll + avail >= e.buf.width());
        let (visible, w) = e.visible(avail);
        assert!(w <= avail);
        assert_eq!(visible, "nopqrstuvwxyz");
        assert_eq!(w, 13);

        // 光标移到开头：窗口回到最左，可见前 avail 列。
        e.buf.home();
        e.adjust_scroll();
        assert_eq!(e.scroll, 0);
        let (visible, w) = e.visible(e.avail());
        assert_eq!(visible, "abcdefghijklmn");
        assert_eq!(w, 14);
    }

    #[test]
    fn scroll_handles_wide_chars() {
        // prompt 宽 0（cols=6 → avail=5），中文字符宽 2。
        let mut e = Editor::new(String::new(), 6);
        e.buf.set("我恨明月不照我"); // 14 列
        e.adjust_scroll();
        let (visible, w) = e.visible(e.avail());
        assert!(w <= e.avail());
        // 末尾窗口切在整字符边界上，不产生错位。
        assert_eq!(visible, "照我");
        assert_eq!(w, 4);
    }
}
