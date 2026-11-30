// ArchoeraMvsync UI
// Copyright (C) 2026 Archoera && BetaStudio2
// SPDX-License-Identifier: AGPL-3.0-or-later

//! 列表类视图（曲目/搜索/下载/歌词/工具/来源/键值）。

use super::format::{
    artists, col_width, download_state, format_ms, pad_index, pad_index_w, plain_value,
    relative_time, str_value, StateColor,
};
use super::Renderer;
use crate::width::{display_width, pad_right};
use serde_json::Value;

impl Renderer {
    pub(super) fn plain_tracks(
        &mut self,
        list: &[Value],
        total: Option<&Value>,
        tag: Option<&str>,
    ) {
        if let Some(t) = total {
            let line = format!("# {}: {}", self.lbl("mcpShellLblTotal"), plain_value(t));
            self.w(&line);
        }
        for (i, item) in list.iter().enumerate() {
            let Some(m) = item.as_object() else { continue };
            let title = m.get("title").map(str_value).unwrap_or_default();
            let artists = artists(item);
            let reference = m.get("ref").map(str_value).unwrap_or_default();
            let suffix = match tag {
                None => String::new(),
                Some(t) => format!("  ({})", m.get(t).map(plain_value).unwrap_or_default()),
            };
            let line = format!(
                "{}  {}{}{}{}",
                (i + 1).to_string(),
                title,
                if artists.is_empty() {
                    String::new()
                } else {
                    format!(" — {artists}")
                },
                if reference.is_empty() {
                    String::new()
                } else {
                    format!("  [{reference}]")
                },
                suffix,
            );
            // padLeft(3) 作用在序号上
            let padded = pad_index(&line, i + 1);
            self.w(&padded);
        }
    }

    pub(super) fn plain_search_all(&mut self, map: &serde_json::Map<String, Value>) {
        if let Some(q) = map.get("query").filter(|v| !v.is_null()) {
            let line = format!("{}: {}", self.lbl("mcpShellLblQuery"), plain_value(q));
            self.w(&line);
        }
        let Some(results) = map.get("results").and_then(Value::as_array) else {
            return;
        };
        for item in results {
            let Some(m) = item.as_object() else { continue };
            let source = m.get("source").map(str_value).unwrap_or_else(|| "?".into());
            if let Some(err) = m.get("error").filter(|v| !v.is_null()) {
                let line = format!(
                    "── {source}: {} {}",
                    self.lbl("mcpShellLblError"),
                    plain_value(err)
                );
                self.w(&line);
                continue;
            }
            let total = m.get("total").map(plain_value).unwrap_or_default();
            let more = if m.get("hasMore").and_then(Value::as_bool).unwrap_or(false) {
                "+"
            } else {
                ""
            };
            let line = format!("── {source}（{total}{more}）");
            self.w(&line);
            if let Some(tracks) = m.get("tracks").and_then(Value::as_array) {
                self.plain_tracks(tracks, None, None);
            }
        }
    }

    pub(super) fn plain_download_tasks(&mut self, list: &[Value], total: Option<&Value>) {
        if let Some(t) = total {
            let line = format!("# {}: {}", self.lbl("mcpShellLblTotal"), plain_value(t));
            self.w(&line);
        }
        for item in list {
            let Some(m) = item.as_object() else { continue };
            let pct = match m.get("progress").and_then(Value::as_f64) {
                Some(p) => format!("{:.1}%", p * 100.0),
                None => "-".to_string(),
            };
            let line = format!(
                "{}  {}  {} — {}  [{}]",
                m.get("status").map(plain_value).unwrap_or_default(),
                pct,
                m.get("title").map(plain_value).unwrap_or_default(),
                m.get("artist").map(plain_value).unwrap_or_default(),
                m.get("taskId").map(plain_value).unwrap_or_default(),
            );
            self.w(&line);
        }
    }

    pub(super) fn plain_lyrics(&mut self, list: &[Value]) {
        for item in list {
            let Some(m) = item.as_object() else { continue };
            let time = format_ms(m.get("timeMs"));
            let text = m.get("text").map(str_value).unwrap_or_default();
            let translation = match m.get("translation").filter(|v| !v.is_null()) {
                Some(v) => format!("  //  {}", plain_value(v)),
                None => String::new(),
            };
            let line = format!("[{time}] {text}{translation}");
            self.w(&line);
        }
    }

    pub(super) fn plain_tools(&mut self, list: &[Value]) {
        for item in list {
            let Some(m) = item.as_object() else { continue };
            let name = m.get("name").map(plain_value).unwrap_or_default();
            let line = format!(
                "{} {}  {}",
                pad_right(&name, 20),
                m.get("capability").map(plain_value).unwrap_or_default(),
                m.get("title").map(plain_value).unwrap_or_default(),
            );
            self.w(&line);
        }
    }

    pub(super) fn plain_sources(&mut self, list: &[Value]) {
        for item in list {
            let Some(m) = item.as_object() else { continue };
            let logged = if m.get("loggedIn").and_then(Value::as_bool).unwrap_or(false) {
                self.lbl("mcpShellLblLoggedIn")
            } else {
                self.lbl("mcpShellLblLoggedOut")
            };
            let line = format!(
                "{}  {}  ({logged})",
                m.get("source").map(plain_value).unwrap_or_default(),
                m.get("label").map(plain_value).unwrap_or_default(),
            );
            self.w(&line);
        }
    }

    pub(super) fn styled_search_header(&mut self, map: &serde_json::Map<String, Value>) {
        let (lbl_page, lbl_total, lbl_search) = (
            self.lbl("mcpShellLblPage"),
            self.lbl("mcpShellLblTotal"),
            self.lbl("mcpShellLblSearch"),
        );
        let mut segs: Vec<String> = Vec::new();
        if let Some(s) = map.get("source").filter(|v| !v.is_null()) {
            segs.push(self.style.cyan(&self.style.bold(&str_value(s))));
        }
        if let Some(q) = map.get("query").filter(|v| !v.is_null()) {
            segs.push(format!("“{}”", self.style.bold(&str_value(q))));
        }
        if let Some(p) = map.get("page").filter(|v| !v.is_null()) {
            segs.push(self.style.dim(&format!("{lbl_page} {}", str_value(p))));
        }
        if let Some(t) = map.get("total").filter(|v| !v.is_null()) {
            segs.push(self.style.dim(&format!("{lbl_total} {}", str_value(t))));
        }
        let sep = self.style.dim("  ·  ");
        let line = format!("  {}  {}", self.style.dim(&lbl_search), segs.join(&sep));
        self.w(&line);
    }

    pub(super) fn styled_queue_header(&mut self, map: &serde_json::Map<String, Value>, len: usize) {
        let (lbl_index, lbl_repeat, lbl_queue, lbl_on, lbl_off) = (
            self.lbl("mcpShellLblIndex"),
            self.lbl("mcpShellLblRepeat"),
            self.lbl("mcpShellLblQueue"),
            self.lbl("mcpShellLblShuffleOn"),
            self.lbl("mcpShellLblShuffleOff"),
        );
        let mut segs: Vec<String> = Vec::new();
        if let Some(idx) = map.get("index").and_then(Value::as_i64) {
            if len > 0 {
                segs.push(self.style.dim(&format!("{lbl_index} {}/{}", idx + 1, len)));
            }
        }
        if let Some(r) = map.get("repeatMode").filter(|v| !v.is_null()) {
            segs.push(self.style.dim(&format!("{lbl_repeat} {}", str_value(r))));
        }
        let shuffle = map.get("shuffle").and_then(Value::as_bool).unwrap_or(false);
        segs.push(self.style.dim(if shuffle { &lbl_on } else { &lbl_off }));
        let sep = self.style.dim("  ·  ");
        let line = format!("  {}  {}", self.style.dim(&lbl_queue), segs.join(&sep));
        self.w(&line);
    }

    pub(super) fn styled_liked_header(&mut self, map: &serde_json::Map<String, Value>) {
        let (lbl_liked, lbl_total) = (self.lbl("mcpShellLblLiked"), self.lbl("mcpShellLblTotal"));
        let source = map.get("source").map(str_value).unwrap_or_default();
        let total = match map.get("total").filter(|v| !v.is_null()) {
            Some(t) => self
                .style
                .dim(&format!("  ·  {lbl_total} {}", str_value(t))),
            None => String::new(),
        };
        let line = format!(
            "  {}  {}{total}",
            self.style.dim(&lbl_liked),
            self.style.cyan(&self.style.bold(&source))
        );
        self.w(&line);
    }

    pub(super) fn styled_search_all(&mut self, map: &serde_json::Map<String, Value>) {
        if let Some(q) = map.get("query").filter(|v| !v.is_null()) {
            let line = format!(
                "  {}  {}",
                self.style.dim(&self.lbl("mcpShellLblQuery")),
                self.style.bold(&str_value(q))
            );
            self.w(&line);
        }
        let Some(results) = map.get("results").and_then(Value::as_array) else {
            return;
        };
        for item in results {
            let Some(m) = item.as_object() else { continue };
            let source = m.get("source").map(str_value).unwrap_or_else(|| "?".into());
            if let Some(err) = m.get("error").filter(|v| !v.is_null()) {
                let line = format!(
                    "  {} {}  {}",
                    self.style.dim("──"),
                    self.style.red(&self.style.bold(&source)),
                    self.style.red(&format!(
                        "{}: {}",
                        self.lbl("mcpShellLblError"),
                        str_value(err)
                    ))
                );
                self.w(&line);
                continue;
            }
            let badge = match m.get("total").filter(|v| !v.is_null()) {
                Some(t) => {
                    let more = if m.get("hasMore").and_then(Value::as_bool).unwrap_or(false) {
                        "+"
                    } else {
                        ""
                    };
                    format!("{}{more}", str_value(t))
                }
                None => String::new(),
            };
            self.section(&source, &badge);
            if let Some(tracks) = m.get("tracks").and_then(Value::as_array) {
                self.styled_tracks(tracks, None, None);
            }
        }
    }

    pub(super) fn styled_tracks(
        &mut self,
        list: &[Value],
        total: Option<&Value>,
        extra: Option<&str>,
    ) {
        struct Row {
            index: String,
            title: String,
            artist: String,
            reference: String,
            extra: Option<String>,
            current: bool,
        }
        let mut rows: Vec<Row> = Vec::new();
        for (i, item) in list.iter().enumerate() {
            let Some(m) = item.as_object() else { continue };
            let raw_extra = extra.and_then(|tag| m.get(tag));
            rows.push(Row {
                index: (i + 1).to_string(),
                title: m.get("title").map(str_value).unwrap_or_default(),
                artist: artists(item),
                reference: m.get("ref").map(str_value).unwrap_or_default(),
                extra: extra.map(|_| match raw_extra {
                    Some(v) => relative_time(v),
                    None => String::new(),
                }),
                current: m.get("isCurrent").and_then(Value::as_bool).unwrap_or(false),
            });
        }

        if let Some(t) = total {
            let line = format!(
                "  {}",
                self.style.dim(&format!(
                    "{} {}",
                    self.lbl("mcpShellLblTotal"),
                    str_value(t)
                ))
            );
            self.w(&line);
        }
        if rows.is_empty() {
            let line = format!("  · {}", self.lbl("mcpShellLblEmpty"));
            self.w(&line);
            return;
        }

        let idx_w = std::cmp::max(
            2,
            rows.iter()
                .map(|r| display_width(&r.index))
                .max()
                .unwrap_or(1),
        );
        let ref_w = col_width(rows.iter().map(|r| r.reference.as_str()), 1usize << 20, 3);
        let artist_w = col_width(rows.iter().map(|r| r.artist.as_str()), 26, 6);
        let extra_w = col_width(rows.iter().filter_map(|r| r.extra.as_deref()), 24, 0);
        let mut title_w = col_width(rows.iter().map(|r| r.title.as_str()), 48, 5);
        let mut shrunk_artist = artist_w;
        let mut shrunk_ref = ref_w;
        let mut shrunk_extra = extra_w;

        const MARGIN: usize = 2;
        const GAP: usize = 2;
        let available = std::cmp::max(1, self.columns.saturating_sub(MARGIN));
        let extent = |title_w: usize, artist: usize, refw: usize, extraw: usize| {
            MARGIN
                + idx_w
                + if title_w > 0 { GAP + title_w } else { 0 }
                + if artist > 0 { GAP + artist } else { 0 }
                + if refw > 0 { GAP + refw } else { 0 }
                + if extraw > 0 { GAP + extraw } else { 0 }
        };
        while extent(title_w, shrunk_artist, shrunk_ref, shrunk_extra) > available {
            if shrunk_extra > 0 {
                shrunk_extra = 0;
            } else if title_w > 8 {
                title_w -= 1;
            } else if shrunk_artist > 6 {
                shrunk_artist -= 1;
            } else if shrunk_artist > 0 {
                shrunk_artist = 0;
            } else if title_w > 1 {
                title_w -= 1;
            } else {
                break;
            }
        }
        while extent(title_w, shrunk_artist, shrunk_ref, shrunk_extra) > available && shrunk_ref > 4
        {
            shrunk_ref -= 1;
        }
        if extent(title_w, shrunk_artist, shrunk_ref, shrunk_extra) > available {
            shrunk_ref = 0;
        }

        let (col_title, col_artist, col_ref, col_when) = (
            self.lbl("mcpShellLblColTitle"),
            self.lbl("mcpShellLblColArtist"),
            self.lbl("mcpShellLblColRef"),
            self.lbl("mcpShellLblColWhen"),
        );
        let mut header = format!(
            "{}{}",
            " ".repeat(MARGIN),
            self.style.dim(&pad_index_w(&"#", idx_w))
        );
        if title_w > 0 {
            header.push_str(&format!(
                "{}{}",
                " ".repeat(GAP),
                self.style.dim(&Renderer::fit_cell(&col_title, title_w))
            ));
        }
        if shrunk_artist > 0 {
            header.push_str(&format!(
                "{}{}",
                " ".repeat(GAP),
                self.style
                    .dim(&Renderer::fit_cell(&col_artist, shrunk_artist))
            ));
        }
        if shrunk_ref > 0 {
            header.push_str(&format!(
                "{}{}",
                " ".repeat(GAP),
                self.style.dim(&Renderer::fit_cell(&col_ref, shrunk_ref))
            ));
        }
        if shrunk_extra > 0 {
            header.push_str(&format!(
                "{}{}",
                " ".repeat(GAP),
                self.style.dim(&Renderer::fit_cell(&col_when, shrunk_extra))
            ));
        }
        self.w(&header);

        for r in &rows {
            let mut buf = " ".repeat(MARGIN);
            if r.current {
                buf.push_str(&self.style.green("▶"));
                buf.push_str(&" ".repeat(idx_w.saturating_sub(1)));
            } else {
                buf.push_str(&self.style.dim(&pad_index_w(&r.index, idx_w)));
            }
            if title_w > 0 {
                buf.push_str(&" ".repeat(GAP));
                let cell = Renderer::fit_cell(&r.title, title_w);
                buf.push_str(&if r.current {
                    self.style.green(&cell)
                } else {
                    cell
                });
            }
            if shrunk_artist > 0 {
                buf.push_str(&" ".repeat(GAP));
                buf.push_str(
                    &self
                        .style
                        .dim(&Renderer::fit_cell(&r.artist, shrunk_artist)),
                );
            }
            if shrunk_ref > 0 {
                buf.push_str(&" ".repeat(GAP));
                buf.push_str(
                    &self
                        .style
                        .cyan(&Renderer::fit_cell(&r.reference, shrunk_ref)),
                );
            }
            if shrunk_extra > 0 {
                if let Some(x) = &r.extra {
                    buf.push_str(&" ".repeat(GAP));
                    buf.push_str(&self.style.dim(&Renderer::fit_cell(x, shrunk_extra)));
                }
            }
            self.w(&buf);
        }
    }

    pub(super) fn styled_download_tasks(&mut self, list: &[Value], total: Option<&Value>) {
        if let Some(t) = total {
            let line = format!(
                "  {}",
                self.style.dim(&format!(
                    "{} {}",
                    self.lbl("mcpShellLblTotal"),
                    str_value(t)
                ))
            );
            self.w(&line);
        }
        if list.is_empty() {
            let line = format!("  · {}", self.lbl("mcpShellLblEmpty"));
            self.w(&line);
            return;
        }
        for item in list {
            let Some(m) = item.as_object() else { continue };
            let status = m.get("status").map(str_value).unwrap_or_else(|| "-".into());
            let (icon, color) = download_state(&status);
            let ratio = m
                .get("progress")
                .and_then(Value::as_f64)
                .unwrap_or(0.0)
                .clamp(0.0, 1.0);
            let colored = |s: &str| match color {
                StateColor::Green => self.style.green(s),
                StateColor::Red => self.style.red(s),
                StateColor::Cyan => self.style.cyan(s),
                StateColor::Yellow => self.style.yellow(s),
                StateColor::Dim => self.style.dim(s),
            };
            let pct = match m.get("progress").and_then(Value::as_f64) {
                Some(p) => format!("{:.1}%", p * 100.0),
                None => "-".to_string(),
            };
            let artist = m.get("artist").map(str_value).unwrap_or_default();
            let task_id = m.get("taskId").map(str_value).unwrap_or_default();
            let mut line = format!(
                "  {}  {}  {}  {}  {}",
                colored(icon),
                colored(&pad_right(&status, 11)),
                self.bar(ratio, 16),
                self.style.dim(&pad_right(&pct, 6)),
                self.style
                    .bold(&m.get("title").map(str_value).unwrap_or_default()),
            );
            if !artist.is_empty() {
                line.push_str(&format!("  {}", self.style.dim(&artist)));
            }
            if !task_id.is_empty() {
                line.push_str(&format!("  {}", self.style.dim(&task_id)));
            }
            self.w(&line);
        }
    }

    pub(super) fn styled_lyrics(&mut self, list: &[Value]) {
        for item in list {
            let Some(m) = item.as_object() else { continue };
            let time = format_ms(m.get("timeMs"));
            let text = m.get("text").map(str_value).unwrap_or_default();
            let line = format!("  {}  {text}", self.style.dim(&time));
            self.w(&line);
            if let Some(t) = m.get("translation").filter(|v| !v.is_null()) {
                let line = format!(
                    "{}{}",
                    " ".repeat(9),
                    self.style.dim(&self.style.italic(&str_value(t)))
                );
                self.w(&line);
            }
        }
    }

    pub(super) fn styled_tools(&mut self, list: &[Value]) {
        let rows: Vec<(String, String, String)> = list
            .iter()
            .filter_map(Value::as_object)
            .map(|m| {
                (
                    m.get("name").map(str_value).unwrap_or_default(),
                    m.get("capability").map(str_value).unwrap_or_default(),
                    m.get("title").map(str_value).unwrap_or_default(),
                )
            })
            .collect();
        if rows.is_empty() {
            return;
        }
        let (lbl_name, lbl_cap, lbl_title) = (
            self.lbl("mcpShellLblToolName"),
            self.lbl("mcpShellLblToolCap"),
            self.lbl("mcpShellLblToolTitle"),
        );
        let name_w = std::cmp::min(
            28,
            std::cmp::max(
                display_width(&lbl_name),
                rows.iter().map(|r| display_width(&r.0)).max().unwrap_or(0),
            ),
        );
        let cap_w = std::cmp::min(
            14,
            std::cmp::max(
                display_width(&lbl_cap),
                rows.iter().map(|r| display_width(&r.1)).max().unwrap_or(0),
            ),
        );
        let hdr = format!(
            "  {}  {}  {}",
            self.style.dim(&pad_right(&lbl_name, name_w)),
            self.style.dim(&pad_right(&lbl_cap, cap_w)),
            self.style.dim(&lbl_title)
        );
        self.w(&hdr);
        for (name, capability, title) in &rows {
            let line = format!(
                "  {}  {}  {title}",
                self.style.cyan(&Renderer::fit_cell(name, name_w)),
                self.style.dim(&Renderer::fit_cell(capability, cap_w)),
            );
            self.w(&line);
        }
    }

    pub(super) fn styled_sources(&mut self, list: &[Value]) {
        let rows: Vec<(String, String, bool)> = list
            .iter()
            .filter_map(Value::as_object)
            .map(|m| {
                (
                    m.get("source").map(str_value).unwrap_or_default(),
                    m.get("label").map(str_value).unwrap_or_default(),
                    m.get("loggedIn").and_then(Value::as_bool).unwrap_or(false),
                )
            })
            .collect();
        if rows.is_empty() {
            return;
        }
        let label_w = std::cmp::min(
            20,
            rows.iter().map(|r| display_width(&r.1)).max().unwrap_or(5),
        );
        let source_w = std::cmp::min(
            16,
            rows.iter().map(|r| display_width(&r.0)).max().unwrap_or(6),
        );
        let (lbl_in, lbl_out) = (
            self.lbl("mcpShellLblLoggedIn"),
            self.lbl("mcpShellLblLoggedOut"),
        );
        for (source, label, logged) in &rows {
            let dot = if *logged {
                self.style.green("●")
            } else {
                self.style.dim("○")
            };
            let state = if *logged {
                self.style.dim(&lbl_in)
            } else {
                self.style.dim(&lbl_out)
            };
            let line = format!(
                "  {dot}  {}  {}  {state}",
                self.style.cyan(&Renderer::fit_cell(source, source_w)),
                Renderer::fit_cell(label, label_w),
            );
            self.w(&line);
        }
    }

    pub(super) fn styled_values(&mut self, map: &serde_json::Map<String, Value>) {
        if map.is_empty() {
            let line = format!("  · {}", self.lbl("mcpShellLblEmpty"));
            self.w(&line);
            return;
        }
        let key_w = map
            .keys()
            .map(|k| display_width(k))
            .max()
            .unwrap_or(0)
            .min(28);
        for (k, v) in map {
            let line = format!(
                "  {}  {}  {}",
                self.style.cyan(&Renderer::fit_cell(k, key_w)),
                self.style.dim("="),
                plain_value(v)
            );
            self.w(&line);
        }
    }
}
