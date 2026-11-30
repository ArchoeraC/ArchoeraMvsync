// ArchoeraMvsync UI
// Copyright (C) 2026 Archoera && BetaStudio2
// SPDX-License-Identifier: AGPL-3.0-or-later

//! `archoerashell` 输出渲染器（TUI 版式：面板/表格/进度条）。
//!
//! 同一套代码在 `styled` 开关下产出 TUI（面板/表格/进度条）或纯文本；
//! 所有输出行都经 [`Renderer::w`] 按终端列数兜底截断，保证不撑破排版。

use crate::l10n::L10n;
use crate::style::Style;
use crate::width::{display_width, pad_right, truncate};
use serde_json::Value;

mod format;
mod lists;
mod panels;
mod settings;
mod status;

use self::format::plain_value;

pub struct Renderer {
    pub out: String,
    pub columns: usize,
    pub style: Style,
    pub l10n: L10n,
}

impl Renderer {
    pub fn new(columns: usize, styled: bool, l10n: L10n) -> Self {
        Renderer {
            out: String::new(),
            columns,
            style: Style::new(styled),
            l10n,
        }
    }

    /// 取本地化标签（`mcpShellLbl*`，与 Dart 端同一份 ARB 文案）。
    fn lbl(&self, key: &str) -> String {
        self.l10n.raw(key)
    }

    fn w(&mut self, line: &str) {
        let text = if self.columns > 0 && display_width(line) > self.columns {
            truncate(line, self.columns)
        } else {
            line.to_string()
        };
        self.out.push_str(&text);
        self.out.push('\n');
    }

    fn fit_cell(text: &str, width: usize) -> String {
        if width == 0 {
            return String::new();
        }
        let t = if display_width(text) > width {
            truncate(text, width)
        } else {
            text.to_string()
        };
        pad_right(&t, width)
    }

    // ── 分派 ──────────────────────────────────────────────────────

    pub fn render(&mut self, value: &Value) {
        if self.style.enabled {
            self.render_styled(value);
        } else {
            self.render_plain(value);
        }
    }

    // ── 纯文本 ────────────────────────────────────────────────────

    fn render_plain(&mut self, value: &Value) {
        match value {
            Value::Object(map) => self.plain_map(map),
            Value::Array(items) => {
                for item in items {
                    let line = format!("  {}", plain_value(item));
                    self.w(&line);
                }
            }
            other => {
                let line = plain_value(other);
                self.w(&line);
            }
        }
    }

    fn plain_map(&mut self, map: &serde_json::Map<String, Value>) {
        if map.get("results").map(Value::is_array).unwrap_or(false) {
            self.plain_search_all(map);
            return;
        }
        if map.get("tracks").map(Value::is_array).unwrap_or(false) {
            let list = map.get("tracks").and_then(Value::as_array).unwrap();
            self.plain_tracks(list, map.get("total"), None);
            return;
        }
        if map.get("entries").map(Value::is_array).unwrap_or(false) {
            let list = map.get("entries").and_then(Value::as_array).unwrap();
            self.plain_tracks(list, map.get("total"), Some("playedAt"));
            return;
        }
        if map.get("tasks").map(Value::is_array).unwrap_or(false) {
            let list = map.get("tasks").and_then(Value::as_array).unwrap();
            self.plain_download_tasks(list, map.get("total"));
            return;
        }
        if map.get("lines").map(Value::is_array).unwrap_or(false) {
            let list = map.get("lines").and_then(Value::as_array).unwrap();
            self.plain_lyrics(list);
            return;
        }
        if let Some(values) = map.get("values").and_then(Value::as_object) {
            for (k, v) in values {
                let line = format!("{k}={}", plain_value(v));
                self.w(&line);
            }
            return;
        }
        if map.get("tools").map(Value::is_array).unwrap_or(false) {
            let list = map.get("tools").and_then(Value::as_array).unwrap();
            self.plain_tools(list);
            return;
        }
        if map.get("sources").map(Value::is_array).unwrap_or(false) {
            let list = map.get("sources").and_then(Value::as_array).unwrap();
            self.plain_sources(list);
            return;
        }
        if map.contains_key("playing") {
            self.plain_status(map);
            return;
        }
        self.plain_indented(&Value::Object(map.clone()), "");
    }

    fn plain_indented(&mut self, value: &Value, indent: &str) {
        match value {
            Value::Object(map) => {
                for (k, v) in map {
                    if v.is_null() {
                        continue;
                    }
                    if v.is_object() || v.is_array() {
                        let line = format!("{indent}{k}:");
                        self.w(&line);
                        self.plain_indented(v, &format!("{indent}  "));
                    } else {
                        let line = format!("{indent}{k}: {}", plain_value(v));
                        self.w(&line);
                    }
                }
            }
            Value::Array(items) => {
                for item in items {
                    if item.is_object() || item.is_array() {
                        let line = format!("{indent}-");
                        self.w(&line);
                        self.plain_indented(item, &format!("{indent}  "));
                    } else {
                        let line = format!("{indent}- {}", plain_value(item));
                        self.w(&line);
                    }
                }
            }
            other => {
                let line = format!("{indent}{}", plain_value(other));
                self.w(&line);
            }
        }
    }

    // ── TUI ───────────────────────────────────────────────────────

    fn render_styled(&mut self, value: &Value) {
        match value {
            Value::Object(map) => self.styled_map(map),
            Value::Array(items) => {
                for item in items {
                    let line = format!("  {} {}", self.style.dim("•"), plain_value(item));
                    self.w(&line);
                }
            }
            other => {
                let line = plain_value(other);
                self.w(&line);
            }
        }
    }

    fn styled_map(&mut self, map: &serde_json::Map<String, Value>) {
        if map.get("results").map(Value::is_array).unwrap_or(false) {
            self.styled_search_all(map);
            return;
        }
        if map.get("entries").map(Value::is_array).unwrap_or(false) {
            let list = map.get("entries").and_then(Value::as_array).unwrap();
            self.styled_tracks(list, map.get("total"), Some("playedAt"));
            return;
        }
        if map.get("tasks").map(Value::is_array).unwrap_or(false) {
            let list = map.get("tasks").and_then(Value::as_array).unwrap();
            self.styled_download_tasks(list, map.get("total"));
            return;
        }
        if map.get("lines").map(Value::is_array).unwrap_or(false) {
            let list = map.get("lines").and_then(Value::as_array).unwrap();
            self.styled_lyrics(list);
            return;
        }
        if let Some(values) = map.get("values").and_then(Value::as_object) {
            self.styled_values(values);
            return;
        }
        if map.get("tools").map(Value::is_array).unwrap_or(false) {
            let list = map.get("tools").and_then(Value::as_array).unwrap();
            self.styled_tools(list);
            return;
        }
        if map.get("sources").map(Value::is_array).unwrap_or(false) {
            let list = map.get("sources").and_then(Value::as_array).unwrap();
            self.styled_sources(list);
            return;
        }
        if map.get("service").map(Value::is_object).unwrap_or(false) {
            self.styled_info(map);
            return;
        }
        if map.get("tracks").map(Value::is_number).unwrap_or(false)
            && map.contains_key("totalSizeBytes")
        {
            self.styled_library_stats(map);
            return;
        }
        if map.get("tracks").map(Value::is_array).unwrap_or(false) {
            let list = map.get("tracks").and_then(Value::as_array).unwrap();
            if map.contains_key("query") {
                self.styled_search_header(map);
                self.styled_tracks(list, None, None);
            } else if map.contains_key("repeatMode")
                || map.contains_key("shuffle")
                || map.contains_key("index")
            {
                self.styled_queue_header(map, list.len());
                self.styled_tracks(list, None, None);
            } else if map.contains_key("source") {
                self.styled_liked_header(map);
                self.styled_tracks(list, None, None);
            } else {
                self.styled_tracks(list, map.get("total"), None);
            }
            return;
        }
        if map.contains_key("playing") {
            self.styled_status(map);
            return;
        }
        if map.contains_key("ok") || map.contains_key("liked") {
            self.styled_confirm(map);
            return;
        }
        self.styled_indented(&Value::Object(map.clone()), "  ");
    }

    fn styled_indented(&mut self, value: &Value, indent: &str) {
        match value {
            Value::Object(map) => {
                for (k, v) in map {
                    if v.is_null() {
                        continue;
                    }
                    if v.is_object() || v.is_array() {
                        let line = format!("{indent}{}{}", self.style.cyan(k), self.style.dim(":"));
                        self.w(&line);
                        self.styled_indented(v, &format!("{indent}  "));
                    } else {
                        let line = format!(
                            "{indent}{}{} {}",
                            self.style.cyan(k),
                            self.style.dim(":"),
                            plain_value(v)
                        );
                        self.w(&line);
                    }
                }
            }
            Value::Array(items) => {
                for item in items {
                    if item.is_object() || item.is_array() {
                        let line = format!("{indent}{}", self.style.dim("·"));
                        self.w(&line);
                        self.styled_indented(item, &format!("{indent}  "));
                    } else {
                        let line = format!("{indent}{} {}", self.style.dim("·"), plain_value(item));
                        self.w(&line);
                    }
                }
            }
            other => {
                let line = format!("{indent}{}", plain_value(other));
                self.w(&line);
            }
        }
    }

    // ── 面板/进度条/组头 ─────────────────────────────────────────

    fn panel(&mut self, title: &str, body: &[String], pad: usize, inner: Option<usize>) {
        let cap = std::cmp::max(8, self.columns.saturating_sub(2));
        let mut t = title.to_string();
        let mut need = body
            .iter()
            .map(|l| display_width(l) + pad * 2)
            .max()
            .unwrap_or(0);
        need = std::cmp::max(need, display_width(&t) + 3);
        let box_inner = inner.unwrap_or(need).clamp(std::cmp::min(20, cap), cap);
        if display_width(&t) + 3 > box_inner {
            t = truncate(&t, std::cmp::max(1, box_inner - 3));
        }
        let content_w = box_inner - pad * 2;
        let dashes = box_inner.saturating_sub(display_width(&t) + 3);
        let top = format!(
            "{} {} {}",
            self.style.dim("╭─"),
            t,
            self.style.dim(&format!("{}╮", "─".repeat(dashes)))
        );
        self.w(&top);
        for line in body {
            let l = if display_width(line) > content_w {
                truncate(line, content_w)
            } else {
                line.clone()
            };
            let fill = content_w.saturating_sub(display_width(&l));
            let row = format!(
                "{}{}{}{}{}",
                self.style.dim("│"),
                " ".repeat(pad),
                l,
                " ".repeat(fill),
                format_args!("{}{}", " ".repeat(pad), self.style.dim("│"))
            );
            self.w(&row);
        }
        let bottom = self.style.dim(&format!("╰{}╯", "─".repeat(box_inner)));
        self.w(&bottom);
    }

    fn section(&mut self, title: &str, badge: &str) {
        let badge_part = if badge.is_empty() {
            String::new()
        } else {
            format!(" {}", self.style.dim(badge))
        };
        let used = 6
            + display_width(title)
            + if badge.is_empty() {
                0
            } else {
                1 + display_width(badge)
            };
        let fill = std::cmp::max(1, self.columns.saturating_sub(used));
        let line = format!(
            "  {} {} {}{badge_part}",
            self.style.dim("──"),
            self.style.cyan(&self.style.bold(title)),
            self.style.dim(&"─".repeat(fill))
        );
        self.w(&line);
    }

    fn chip_lines(
        &self,
        label: &str,
        items: &[String],
        label_w: usize,
        max_width: usize,
    ) -> Vec<String> {
        let prefix = format!("{}  ", self.style.dim(&Renderer::fit_cell(label, label_w)));
        let indent = " ".repeat(label_w + 2);
        let mut lines = Vec::new();
        let mut line = String::new();
        let mut line_w = 0usize;
        let mut line_prefix = prefix;
        for item in items {
            let chip_w = display_width(item);
            let needed = if line_w == 0 {
                chip_w
            } else {
                line_w + 2 + chip_w
            };
            if line_w > 0 && label_w + 2 + needed > max_width {
                lines.push(format!("{line_prefix}{line}"));
                line = String::new();
                line_w = 0;
                line_prefix = indent.clone();
            }
            if line_w > 0 {
                line.push_str("  ");
                line_w += 2;
            }
            line.push_str(&self.style.cyan(item));
            line_w += chip_w;
        }
        if !line.is_empty() {
            lines.push(format!("{line_prefix}{line}"));
        }
        lines
    }

    fn bar(&self, ratio: f64, width: usize) -> String {
        if width < 4 {
            return String::new();
        }
        let filled = (ratio * width as f64).round().clamp(0.0, width as f64) as usize;
        let mut parts: Vec<String> = Vec::new();
        if filled > 0 {
            parts.push(self.style.cyan(&"█".repeat(filled)));
        }
        if width - filled > 0 {
            parts.push(self.style.dim(&"░".repeat(width - filled)));
        }
        parts.join("")
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use serde_json::json;

    fn render_styled(v: Value, columns: usize) -> String {
        let mut r = Renderer::new(columns, true, L10n::english());
        r.render(&v);
        crate::width::strip_ansi(&r.out)
    }

    fn render_plain(v: Value) -> String {
        let mut r = Renderer::new(80, false, L10n::english());
        r.render(&v);
        r.out
    }

    #[test]
    fn status_panel_has_equal_borders() {
        let v = json!({
            "playing": true,
            "positionMs": 61000,
            "durationMs": 180000,
            "volume": 0.8,
            "repeatMode": "list",
            "track": {"title": "Song", "artists": ["A", "B"], "ref": "netease:1"}
        });
        let out = render_styled(v, 80);
        let lines: Vec<&str> = out.lines().collect();
        assert!(lines[0].starts_with("╭─"));
        assert!(out.contains("Playing"));
        assert!(out.contains("01:01 / 03:00"));
        assert!(out.contains("vol 80%"));
        let widths: std::collections::HashSet<usize> =
            lines.iter().map(|l| display_width(l)).collect();
        // 面板上下边框与内容行等宽。
        assert_eq!(widths.len(), 1, "面板各行宽度不一致: {out}");
    }

    #[test]
    fn plain_status_matches_dart() {
        let v = json!({
            "playing": false,
            "positionMs": 1000,
            "durationMs": 2000,
            "track": {"title": "T", "artists": ["A"]}
        });
        let out = render_plain(v);
        assert!(out.contains("[paused]"));
        assert!(out.contains("T — A"));
        assert!(out.contains("00:01 / 00:02"));
    }

    #[test]
    fn tracks_keep_ref_and_shrink_title() {
        let v = json!({
            "source": "netease", "query": "q", "total": 1,
            "tracks": [{
                "ref": "netease:1843699265",
                "title": "这是一个相当长的歌曲标题用来挤占列宽应该被截断",
                "artists": ["An artist name"]
            }]
        });
        let out = render_styled(v, 60);
        assert!(out.contains("netease:1843699265"));
        assert!(out.contains('…'));
    }

    #[test]
    fn confirm_renders_summary() {
        let out = render_styled(json!({"ok": true, "volume": 0.5}), 80);
        assert!(out.contains('✓'));
        assert!(out.contains("vol 50%"));
        let liked = render_styled(json!({"ref": "netease:1", "liked": true}), 80);
        assert!(liked.contains('♥'));
        assert!(liked.contains("liked"));
        let playing = render_styled(json!({"ok": true, "ref": "netease:1"}), 80);
        assert!(playing.contains("playing netease:1"));
    }

    #[test]
    fn info_panel_wraps_caps() {
        let out = render_styled(
            json!({
                "name": "ArchoeraMvsync",
                "version": "0.9.20+7",
                "platform": "linux",
                "service": {
                    "port": 14559,
                    "lan": false,
                    "protocolVersion": "2025-11-25",
                    "endpoints": {"mcp": "/mcp"},
                    "capabilities": ["read", "playback", "download"]
                }
            }),
            80,
        );
        assert!(out.contains("ArchoeraMvsync"));
        assert!(out.contains("loopback"));
        assert!(out.contains("caps"));
        assert!(out.contains("download"));
    }

    #[test]
    fn labels_follow_locale() {
        let v = json!({
            "playing": true, "positionMs": 1, "durationMs": 2,
            "track": {"title": "歌", "artists": ["手"], "ref": "n:1"}
        });
        let mut zh = Renderer::new(80, true, L10n::new(Some("zh".to_string())));
        zh.render(&v);
        let out = crate::width::strip_ansi(&zh.out);
        assert!(out.contains("播放中"), "zh 标签未生效: {out}");
    }

    #[test]
    fn narrow_never_overflows() {
        let v = json!({
            "playing": true, "positionMs": 1, "durationMs": 2,
            "track": {"title": "非常非常非常非常非常非常非常长", "artists": ["很长很长的歌手"], "ref": "netease:25880"}
        });
        let out = render_styled(v, 20);
        for line in out.lines() {
            assert!(display_width(line) <= 20, "越界: {line:?}");
        }
    }
}
