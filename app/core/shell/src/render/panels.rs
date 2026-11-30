// ArchoeraMvsync UI
// Copyright (C) 2026 Archoera && BetaStudio2
// SPDX-License-Identifier: AGPL-3.0-or-later

//! 信息面板与曲库统计面板。

use super::format::{format_bytes, format_duration, str_value};
use super::Renderer;
use crate::width::display_width;
use serde_json::Value;

impl Renderer {
    pub(super) fn styled_info(&mut self, map: &serde_json::Map<String, Value>) {
        const PAD: usize = 2;
        let name = map
            .get("name")
            .map(str_value)
            .unwrap_or_else(|| "ArchoeraMvsync".into());
        let labels = [
            self.lbl("mcpShellLblVersion"),
            self.lbl("mcpShellLblPlatform"),
            self.lbl("mcpShellLblPort"),
            self.lbl("mcpShellLblProtocol"),
            self.lbl("mcpShellLblEndpoints"),
            self.lbl("mcpShellLblCaps"),
        ];
        let label_w = labels.iter().map(|l| display_width(l)).max().unwrap_or(0);
        let target = std::cmp::max(28, std::cmp::min(self.columns.saturating_sub(2), 68)) - PAD * 2;

        let kv = |r: &Renderer, label: &str, value: &str| {
            format!(
                "{}  {value}",
                r.style.dim(&Renderer::fit_cell(label, label_w))
            )
        };

        let mut body: Vec<String> = Vec::new();
        if let Some(v) = map.get("version").filter(|v| !v.is_null()) {
            body.push(kv(self, &labels[0], &str_value(v)));
        }
        if let Some(v) = map.get("platform").filter(|v| !v.is_null()) {
            body.push(kv(self, &labels[1], &str_value(v)));
        }
        if let Some(service) = map.get("service").and_then(Value::as_object) {
            body.push(String::new());
            if let Some(port) = service.get("port").filter(|v| !v.is_null()) {
                let lan = service.get("lan").and_then(Value::as_bool).unwrap_or(false);
                let scope = if lan {
                    self.lbl("mcpShellLblLan")
                } else {
                    self.lbl("mcpShellLblLoopback")
                };
                let value = format!(
                    "{}  {}",
                    str_value(port),
                    self.style.dim(&format!("({scope})"))
                );
                body.push(kv(self, &labels[2], &value));
            }
            if let Some(p) = service.get("protocolVersion").filter(|v| !v.is_null()) {
                body.push(kv(self, &labels[3], &str_value(p)));
            }
            if let Some(endpoints) = service.get("endpoints").and_then(Value::as_object) {
                let parts: Vec<String> = endpoints
                    .iter()
                    .map(|(k, v)| {
                        format!(
                            "{} {}",
                            self.style.dim(&format!("{k} ")),
                            self.style.cyan(&str_value(v))
                        )
                    })
                    .collect();
                body.push(kv(self, &labels[4], &parts.join(&self.style.dim("  ·  "))));
            }
            if let Some(caps) = service.get("capabilities").and_then(Value::as_array) {
                if !caps.is_empty() {
                    let items: Vec<String> = caps.iter().map(str_value).collect();
                    body.extend(self.chip_lines(&labels[5], &items, label_w, target));
                }
            }
        }

        let title = format!("{} {}", self.style.cyan("♪"), self.style.bold(&name));
        self.panel(&title, &body, PAD, None);
    }

    pub(super) fn styled_library_stats(&mut self, map: &serde_json::Map<String, Value>) {
        const PAD: usize = 2;
        let labels = [
            self.lbl("mcpShellLblTracks"),
            self.lbl("mcpShellLblSize"),
            self.lbl("mcpShellLblDuration"),
        ];
        let label_w = labels.iter().map(|l| display_width(l)).max().unwrap_or(0);
        let kv = |r: &Renderer, label: &str, value: &str| {
            format!(
                "{}  {value}",
                r.style.dim(&Renderer::fit_cell(label, label_w))
            )
        };
        let mut body: Vec<String> = Vec::new();
        if let Some(v) = map.get("tracks") {
            body.push(kv(self, &labels[0], &self.style.bold(&str_value(v))));
        }
        if let Some(v) = map.get("totalSizeBytes").and_then(Value::as_i64) {
            body.push(kv(self, &labels[1], &format_bytes(v)));
        }
        if let Some(v) = map.get("totalDurationMs").and_then(Value::as_i64) {
            body.push(kv(self, &labels[2], &format_duration(v)));
        }
        if body.is_empty() {
            body.push(format!("· {}", self.lbl("mcpShellLblEmpty")));
        }
        let title = format!(
            "{} {}",
            self.style.cyan("♪"),
            self.style.bold(&self.lbl("mcpShellLblLibrary"))
        );
        self.panel(&title, &body, PAD, None);
    }
}
