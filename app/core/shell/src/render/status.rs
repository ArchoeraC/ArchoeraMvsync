// ArchoeraMvsync UI
// Copyright (C) 2026 Archoera && BetaStudio2
// SPDX-License-Identifier: AGPL-3.0-or-later

//! 播放状态视图（纯文本与 TUI 面板）。

use super::format::{artists, format_ms, plain_value, ratio, str_value};
use super::Renderer;
use crate::width::display_width;
use serde_json::Value;

impl Renderer {
    pub(super) fn plain_status(&mut self, map: &serde_json::Map<String, Value>) {
        let playing = map.get("playing").and_then(Value::as_bool).unwrap_or(false);
        self.w(&if playing {
            self.lbl("mcpShellLblTagPlaying")
        } else {
            self.lbl("mcpShellLblTagPaused")
        });
        if let Some(track) = map.get("track").and_then(Value::as_object) {
            let title = track
                .get("title")
                .map(str_value)
                .unwrap_or_default();
            let artists = artists(&Value::Object(track.clone()));
            let line = format!("{title} — {artists}");
            self.w(&line);
            if let Some(r) = track.get("ref").filter(|v| !v.is_null()) {
                let line = format!("  {}: {}", self.lbl("mcpShellLblRef"), plain_value(r));
                self.w(&line);
            }
        }
        let (lbl_volume, lbl_repeat) = (
            self.lbl("mcpShellLblVolume"),
            self.lbl("mcpShellLblRepeat"),
        );
        let pos = format_ms(map.get("positionMs"));
        let dur = format_ms(map.get("durationMs"));
        let mut parts = vec![format!("{pos} / {dur}")];
        if let Some(v) = map.get("volume") {
            parts.push(format!("{lbl_volume}: {}", plain_value(v)));
        }
        if let Some(v) = map.get("repeatMode") {
            parts.push(format!("{lbl_repeat}: {}", plain_value(v)));
        }
        if map.get("shuffle").and_then(Value::as_bool).unwrap_or(false) {
            parts.push(self.lbl("mcpShellLblShuffleOn"));
        }
        let line = parts.join(" · ");
        self.w(&line);
    }

    pub(super) fn styled_status(&mut self, map: &serde_json::Map<String, Value>) {
        let playing = map.get("playing").and_then(Value::as_bool).unwrap_or(false);
        let buffering = map.get("buffering").and_then(Value::as_bool).unwrap_or(false);
        let track = map.get("track").and_then(Value::as_object);
        let title = track
            .and_then(|t| t.get("title"))
            .or_else(|| map.get("title"))
            .map(str_value)
            .unwrap_or_default();
        let artists = match track {
            Some(t) => artists(&Value::Object(t.clone())),
            None => artists(&Value::Object(map.clone())),
        };

        let state_word = if buffering {
            self.lbl("mcpShellLblBuffering")
        } else if playing {
            self.lbl("mcpShellLblPlaying")
        } else {
            self.lbl("mcpShellLblPaused")
        };
        let icon = if buffering {
            "◌"
        } else if playing {
            "▶"
        } else {
            "⏸"
        };
        let good = !buffering && playing;
        let accent = self.style.accent(good, icon);

        let mut meta: Vec<String> = Vec::new();
        if let Some(r) = track.and_then(|t| t.get("ref")).filter(|v| !v.is_null()) {
            meta.push(self.style.dim(&str_value(r)));
        }
        if let Some(v) = map.get("volume").and_then(Value::as_f64) {
            meta.push(self.style.dim(&format!(
                "{} {}%",
                self.lbl("mcpShellLblVolume"),
                (v * 100.0).round() as i64
            )));
        }
        if let Some(q) = map.get("quality").filter(|v| !v.is_null()) {
            meta.push(self.style.dim(&format!(
                "{} {}",
                self.lbl("mcpShellLblQuality"),
                str_value(q)
            )));
        }
        if let Some(r) = map.get("repeatMode").filter(|v| !v.is_null()) {
            meta.push(self.style.dim(&format!(
                "{} {}",
                self.lbl("mcpShellLblRepeat"),
                str_value(r)
            )));
        }
        if map.get("shuffle").and_then(Value::as_bool).unwrap_or(false) {
            meta.push(self.style.dim(&self.lbl("mcpShellLblShuffleOn")));
        }
        let meta_line = meta.join(&self.style.dim(" · "));

        let pos = format_ms(map.get("positionMs"));
        let dur = format_ms(map.get("durationMs"));
        let time = format!("{pos} / {dur}");

        let title_text = if title.is_empty() { "—" } else { &title };
        let mut head: Vec<String> = vec![format!(
            "{accent}  {}",
            self.style.bold(title_text)
        )];
        if !artists.is_empty() {
            head.push(format!("   {}", self.style.dim(&artists)));
        }

        const PAD: usize = 2;
        let time_w = display_width(&time);
        const MIN_BAR: usize = 10;
        let cap = std::cmp::max(8, std::cmp::min(self.columns.saturating_sub(2), 72));
        let mut need = head
            .iter()
            .map(|l| display_width(l))
            .chain(std::iter::once(display_width(&meta_line)))
            .chain(std::iter::once(time_w + 2 + MIN_BAR))
            .max()
            .unwrap_or(0)
            + PAD * 2;
        need = need.clamp(std::cmp::min(24, cap), cap);
        let content_w = need - PAD * 2;
        let bar = self.bar(
            ratio(map.get("positionMs"), map.get("durationMs")),
            content_w.saturating_sub(time_w + 2),
        );

        let mut body: Vec<String> = Vec::new();
        body.extend(head);
        body.push(String::new());
        if bar.is_empty() {
            body.push(self.style.dim(&time));
        } else {
            body.push(format!("{bar}  {}", self.style.dim(&time)));
        }
        if !meta_line.is_empty() {
            body.push(String::new());
            body.push(meta_line);
        }

        let title_line = format!(
            "{} {}",
            self.style.cyan("♪"),
            self.style.bold(&state_word)
        );
        self.panel(&title_line, &body, PAD, Some(need));
    }
}
