// ArchoeraMvsync
// Copyright (C) 2026 Archoera && BetaStudio2
// SPDX-License-Identifier: AGPL-3.0-or-later

/// 主歌词与翻译交错合并（逐行：主行后紧跟同时间戳翻译行）。
/// 翻译行数不足时仅合并前 N 行；翻译为空时原样返回主歌词。
pub(super) fn merge_lrc_translation(main: &str, trans: &str) -> String {
    if trans.is_empty() {
        return main.to_string();
    }
    let m: Vec<&str> = main.lines().collect();
    let t: Vec<&str> = trans.lines().collect();
    let mut out = String::with_capacity(main.len() + trans.len() + 16);
    for (i, ml) in m.iter().enumerate() {
        out.push_str(ml);
        out.push('\n');
        if let Some(tl) = t.get(i) {
            out.push_str(tl);
            out.push('\n');
        }
    }
    out
}
