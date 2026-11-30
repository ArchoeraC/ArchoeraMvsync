// ArchoeraMvsync UI
// Copyright (C) 2026 Archoera && BetaStudio2
// SPDX-License-Identifier: AGPL-3.0-or-later

//! `archoerashell` 输出渲染器子模块。

use crate::width::display_width;
use serde_json::Value;
use std::time::{SystemTime, UNIX_EPOCH};

// ── 辅助 ──────────────────────────────────────────────────────────

pub(super) enum StateColor {
    Green,
    Red,
    Cyan,
    Yellow,
    Dim,
}

pub(super) fn download_state(status: &str) -> (&'static str, StateColor) {
    let s = status.to_ascii_lowercase();
    if s.contains("fail") || s.contains("error") {
        ("✗", StateColor::Red)
    } else if s.contains("done") || s.contains("complet") || s.contains("success") {
        ("✓", StateColor::Green)
    } else if s.contains("download") || s.contains("active") || s.contains("running") {
        ("↓", StateColor::Cyan)
    } else if s.contains("pause")
        || s.contains("wait")
        || s.contains("queue")
        || s.contains("pending")
    {
        ("◌", StateColor::Yellow)
    } else if s.contains("cancel") {
        ("⊗", StateColor::Dim)
    } else {
        ("·", StateColor::Dim)
    }
}

pub(super) fn artists(item: &Value) -> String {
    if let Some(arr) = item.get("artists").and_then(Value::as_array) {
        return arr
            .iter()
            .filter(|v| !v.is_null())
            .map(str_value)
            .collect::<Vec<_>>()
            .join(" / ");
    }
    item.get("artist").map(str_value).unwrap_or_default()
}

pub(super) fn str_value(v: &Value) -> String {
    match v {
        Value::String(s) => s.clone(),
        _ => plain_value(v),
    }
}

pub(super) fn plain_value(v: &Value) -> String {
    match v {
        Value::Null => "null".to_string(),
        Value::String(s) => s.clone(),
        other => other.to_string(),
    }
}

pub(super) fn format_ms(v: Option<&Value>) -> String {
    let Some(ms) = v.and_then(Value::as_f64) else {
        return "--:--".to_string();
    };
    let total = ms as i64;
    let seconds = total / 1000;
    let h = seconds / 3600;
    let m = (seconds % 3600) / 60;
    let s = seconds % 60;
    if h > 0 {
        format!("{h}:{m:02}:{s:02}")
    } else {
        format!("{m:02}:{s:02}")
    }
}

pub(super) fn format_bytes(bytes: i64) -> String {
    if bytes < 1024 {
        return format!("{bytes} B");
    }
    const UNITS: [&str; 5] = ["KiB", "MiB", "GiB", "TiB", "PiB"];
    let mut value = bytes as f64 / 1024.0;
    let mut unit = 0usize;
    while value >= 1024.0 && unit < UNITS.len() - 1 {
        value /= 1024.0;
        unit += 1;
    }
    let decimals = if value >= 100.0 { 0 } else { 1 };
    format!("{value:.decimals$} {}", UNITS[unit])
}

pub(super) fn format_duration(ms: i64) -> String {
    let total = ms / 1000;
    let h = total / 3600;
    let m = (total % 3600) / 60;
    let s = total % 60;
    let mut parts: Vec<String> = Vec::new();
    if h > 0 {
        parts.push(format!("{h}h"));
    }
    if m > 0 {
        parts.push(format!("{m}m"));
    }
    if s > 0 || (h == 0 && m == 0) {
        parts.push(format!("{s}s"));
    }
    parts.join(" ")
}

pub(super) fn relative_time(v: &Value) -> String {
    let Some(ms) = v.as_i64() else {
        return String::new();
    };
    if ms <= 0 {
        return String::new();
    }
    let now = SystemTime::now()
        .duration_since(UNIX_EPOCH)
        .map(|d| d.as_millis() as i64)
        .unwrap_or(0);
    let diff = now - ms;
    if diff < 0 {
        return "now".to_string();
    }
    let seconds = diff / 1000;
    if seconds < 60 {
        return "just now".to_string();
    }
    let minutes = seconds / 60;
    if minutes < 60 {
        return format!("{minutes}m ago");
    }
    let hours = minutes / 60;
    if hours < 24 {
        return format!("{hours}h ago");
    }
    let days = hours / 24;
    if days < 30 {
        return format!("{days}d ago");
    }
    // 久远：显示日期（用 UTC 天数换算，避免引入 chrono）。
    let days_since_epoch = ms / 86_400_000;
    let (y, m, d) = civil_from_days(days_since_epoch);
    format!("{y}-{m:02}-{d:02}")
}

/// Howard Hinnant 的 `civil_from_days` 算法（UTC）。
pub(super) fn civil_from_days(z: i64) -> (i64, i64, i64) {
    let z = z + 719_468;
    let era = if z >= 0 { z } else { z - 146_096 } / 146_097;
    let doe = z - era * 146_097;
    let yoe = (doe - doe / 1460 + doe / 36_524 - doe / 146_096) / 365;
    let y = yoe + era * 400;
    let doy = doe - (365 * yoe + yoe / 4 - yoe / 100);
    let mp = (5 * doy + 2) / 153;
    let d = doy - (153 * mp + 2) / 5 + 1;
    let m = if mp < 10 { mp + 3 } else { mp - 9 };
    (if m <= 2 { y + 1 } else { y }, m, d)
}

pub(super) fn ratio(pos: Option<&Value>, dur: Option<&Value>) -> f64 {
    let (Some(p), Some(d)) = (pos.and_then(Value::as_f64), dur.and_then(Value::as_f64)) else {
        return 0.0;
    };
    if d <= 0.0 {
        return 0.0;
    }
    (p / d).clamp(0.0, 1.0)
}

pub(super) fn col_width<'a>(cells: impl Iterator<Item = &'a str>, cap: usize, min: usize) -> usize {
    let mut w = 0;
    for c in cells {
        w = std::cmp::max(w, display_width(c));
    }
    if w == 0 {
        0
    } else {
        std::cmp::min(std::cmp::max(w, min), cap)
    }
}

pub(super) fn pad_index_w(index: &str, width: usize) -> String {
    let w = display_width(index);
    if w >= width {
        return index.to_string();
    }
    format!("{}{}", " ".repeat(width - w), index)
}

pub(super) fn pad_index(line: &str, number: usize) -> String {
    // 把序号 part 左补空格到 3 位（Dart padLeft(3)）。
    let idx = number.to_string();
    let padded = format!("{:>3}", idx);
    // line 以 `{idx}  ` 开头，替换为 padded。
    if let Some(rest) = line.strip_prefix(&idx) {
        format!("{padded}{rest}")
    } else {
        line.to_string()
    }
}
