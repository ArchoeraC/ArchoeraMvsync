// ArchoeraMvsync UI
// Copyright (C) 2026 Archoera && BetaStudio2
// SPDX-License-Identifier: AGPL-3.0-or-later

//! 操作确认与设置结果视图。

use super::format::str_value;
use super::Renderer;
use serde_json::Value;

impl Renderer {
    pub(super) fn styled_confirm(&mut self, map: &serde_json::Map<String, Value>) {
        let reference = map.get("ref").filter(|v| !v.is_null());
        if let Some(liked) = map.get("liked").and_then(Value::as_bool) {
            if map.get("ok").and_then(Value::as_bool) != Some(true) {
                let mark = if liked {
                    self.style.red("♥")
                } else {
                    self.style.dim("♡")
                };
                let state = if liked {
                    self.lbl("mcpShellLblLiked")
                } else {
                    self.lbl("mcpShellLblNotLiked")
                };
                let refpart = match reference {
                    Some(r) => format!("  {}", self.style.dim(&str_value(r))),
                    None => String::new(),
                };
                let line = format!("  {mark}  {state}{refpart}");
                self.w(&line);
                return;
            }
        }
        let lbl_sleep = self.lbl("mcpShellLblSleep");
        if map.get("mode").map(str_value).as_deref() == Some("endOfTrack") {
            let line = format!(
                "  {}  {}  {}",
                self.style.green("✓"),
                self.style.dim(&lbl_sleep),
                self.lbl("mcpShellLblEndOfTrack")
            );
            self.w(&line);
            return;
        }
        if map.get("mode").map(str_value).as_deref() == Some("duration") {
            if let Some(m) = map.get("minutes").and_then(Value::as_i64) {
                let line = format!(
                    "  {}  {}  {m}m",
                    self.style.green("✓"),
                    self.style.dim(&lbl_sleep)
                );
                self.w(&line);
                return;
            }
        }

        let lbl_volume = self.lbl("mcpShellLblVolume");
        let lbl_repeat = self.lbl("mcpShellLblRepeat");
        let lbl_on = self.lbl("mcpShellLblShuffleOn");
        let lbl_off = self.lbl("mcpShellLblShuffleOff");
        let lbl_quality = self.lbl("mcpShellLblQuality");
        let lbl_playing = self.lbl("mcpShellLblNowPlaying");
        let lbl_task = self.lbl("mcpShellLblTask");
        let lbl_liked = self.lbl("mcpShellLblLiked");
        let lbl_unliked = self.lbl("mcpShellLblUnliked");
        let lbl_queued = self.lbl("mcpShellLblQueued");
        let lbl_count = self.lbl("mcpShellLblCount");
        let lbl_theme = self.lbl("mcpShellLblTheme");
        let mut parts: Vec<String> = Vec::new();
        for (k, v) in map {
            if k == "ok" || k == "startIndex" || v.is_null() {
                continue;
            }
            match k.as_str() {
                "volume" => {
                    if let Some(n) = v.as_f64() {
                        parts.push(format!("{lbl_volume} {}%", (n * 100.0).round() as i64));
                    }
                }
                "repeatMode" => parts.push(format!("{lbl_repeat} {}", str_value(v))),
                "shuffle" => parts.push(if v.as_bool().unwrap_or(false) {
                    lbl_on.clone()
                } else {
                    lbl_off.clone()
                }),
                "quality" => parts.push(format!("{lbl_quality} {}", str_value(v))),
                "ref" => parts.push(format!("{lbl_playing} {}", str_value(v))),
                "taskId" => parts.push(format!("{lbl_task} {}", str_value(v))),
                "liked" => parts.push(if v.as_bool().unwrap_or(false) {
                    lbl_liked.clone()
                } else {
                    lbl_unliked.clone()
                }),
                "count" => {
                    if map.contains_key("position") {
                        parts.push(format!("{lbl_queued} {}", str_value(v)));
                    } else {
                        parts.push(format!("{lbl_count} {}", str_value(v)));
                    }
                }
                "position" => parts.push(format!("→ {}", str_value(v))),
                "mode" => parts.push(format!("{lbl_theme} {}", str_value(v))),
                _ => parts.push(format!("{k} {}", str_value(v))),
            }
        }
        let detail = if parts.is_empty() {
            self.lbl("mcpShellLblOk")
        } else {
            parts.join(&self.style.dim("  ·  "))
        };
        let line = format!("  {}  {detail}", self.style.green("✓"));
        self.w(&line);
    }
}
