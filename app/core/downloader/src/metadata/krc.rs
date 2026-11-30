// ArchoeraMvsync
// Copyright (C) 2026 Archoera && BetaStudio2
// SPDX-License-Identifier: AGPL-3.0-or-later

// ============================================================
// KRC 歌词解密与解析（与 Dart apis/kugou/core/krc.dart 一致，输出主 LRC / 翻译 / 罗马音三份）
//
// 加密：base64(content) 去头 4 字节 → 与 16 字节定 key 循环 XOR → zlib inflate
// → UTF-8 文本。文本格式示例：[285,3800]<0,120,0>字<120,200,0>字...
//   - 行首 [start_ms, duration_ms]（时长不用，只取 start_ms 转 LRC 时间标签）
//   - 行内 <offset_ms, duration_ms, 0> 每字时间（逐字歌词，LRC 不保留）
//   - [id:$...]/[ar:]/[ti:] 等 10 种元数据行整体移除
//   - [language:base64(json)] 嵌入翻译(type=1)与罗马音(type=0)纯文本行，
//     按主歌词行索引对齐补时间头
// ============================================================

use std::io::Read;

pub(super) const KRC_KEY: [u8; 16] = [
    0x40, 0x47, 0x61, 0x77, 0x5e, 0x32, 0x74, 0x47, 0x51, 0x36, 0x31, 0x2d, 0xce, 0xd2, 0x6e, 0x69,
];

/// KRC 解析结果（均带 `MM:SS.xxx` 时间戳，行级 LRC）
pub(super) struct KrcLyrics {
    pub(super) lrc: String,
    pub(super) trans: String,
    /// 罗马音：当前不写入标签（主歌词+翻译已足够），保留解析输出供未来使用
    #[allow(dead_code)]
    pub(super) roma: String,
}

/// 解密一段 KRC base64 内容 → UTF-8 原始文本
pub(super) fn decrypt_krc(b64: &str) -> Option<String> {
    use base64::Engine;
    let mut buf = base64::engine::general_purpose::STANDARD.decode(b64).ok()?;
    if buf.len() <= 4 {
        return None;
    }
    // 跳过前 4 字节，余下与定 key 循环 XOR（对齐 krc.ts 逐字节 ^= KEY[i % 16]）
    for (i, b) in buf[4..].iter_mut().enumerate() {
        *b ^= KRC_KEY[i % 16];
    }
    let mut out = Vec::new();
    flate2::read::ZlibDecoder::new(&buf[4..])
        .read_to_end(&mut out)
        .ok()?;
    Some(String::from_utf8_lossy(&out).into_owned())
}

/// 毫秒 → `MM:SS.xxx` LRC 时间标签
pub(super) fn ms_to_time_tag(ms: i64) -> String {
    let m = ms / 60000;
    let s = (ms % 60000) / 1000;
    let x = ms % 1000;
    format!("{m:02}:{s:02}.{x:03}")
}

/// 解析解密后的 KRC 文本 → 主 LRC + 翻译 + 罗马音（对齐 Dart _parseKrc）
pub(super) fn parse_krc(raw: &str) -> KrcLyrics {
    // 主歌词行（start_ms, 文本）；翻译/罗马音为纯文本行（无时间戳）
    let mut main: Vec<(i64, String)> = Vec::new();
    let mut trans_lines: Vec<String> = Vec::new();
    let mut roma_lines: Vec<String> = Vec::new();

    for line in raw.replace('\r', "").lines() {
        let line = line.trim_end();
        if line.is_empty() || is_meta_line(line) {
            continue;
        }
        if let Some(b64) = parse_language_line(line) {
            if let Some((t, r)) = parse_language_b64(b64) {
                trans_lines = t;
                roma_lines = r;
            }
            continue;
        }
        if let Some((start_ms, body)) = parse_line_time(line) {
            main.push((start_ms, strip_word_tags(body)));
        }
        // 无时间标签的裸文本行：丢弃（krc 正文行均带时间标签）
    }

    let mut lrc = String::new();
    let mut trans = String::new();
    let mut roma = String::new();
    for (i, (start_ms, text)) in main.iter().enumerate() {
        let tag = ms_to_time_tag(*start_ms);
        lrc.push('[');
        lrc.push_str(&tag);
        lrc.push_str("]");
        lrc.push_str(text);
        lrc.push('\n');
        // 翻译/罗马音按主歌词行索引对齐补时间头（与 Dart _parseKrc 一致）
        if let Some(t) = trans_lines.get(i) {
            trans.push('[');
            trans.push_str(&tag);
            trans.push_str("]");
            trans.push_str(t);
            trans.push('\n');
        }
        if let Some(r) = roma_lines.get(i) {
            roma.push('[');
            roma.push_str(&tag);
            roma.push_str("]");
            roma.push_str(r);
            roma.push('\n');
        }
    }
    KrcLyrics { lrc, trans, roma }
}

/// KRC 元数据行前缀（[id:$...]/[ar:]/[ti:]/[al:]/[by:]/[hash:]/[sign:]/
/// [qq:]/[total:]/[offset:]）——非歌词正文，整体移除（对齐 Dart _metaLineReg）
fn is_meta_line(line: &str) -> bool {
    const PREFIXES: [&str; 10] = [
        "[id:$", "[ar:", "[ti:", "[al:", "[by:", "[hash:", "[sign:", "[qq:", "[total:", "[offset:",
    ];
    PREFIXES.iter().any(|p| line.starts_with(p))
}

/// 提取 `[language:base64]` 块 → base64 内容
fn parse_language_line(line: &str) -> Option<&str> {
    let rest = line.strip_prefix("[language:")?;
    let end = rest.find(']')?;
    Some(&rest[..end])
}

/// 解析 [language:] 的 base64(json) → (翻译行, 罗马音行)；失败返回 None
fn parse_language_b64(b64: &str) -> Option<(Vec<String>, Vec<String>)> {
    use base64::Engine;
    let json: serde_json::Value =
        serde_json::from_slice(&base64::engine::general_purpose::STANDARD.decode(b64).ok()?)
            .ok()?;
    let content = json.get("content")?.as_array()?;
    let mut trans = Vec::new();
    let mut roma = Vec::new();
    for item in content {
        let typ = item.get("type").and_then(|v| v.as_i64()).unwrap_or(-1);
        let Some(lines) = item.get("lyricContent").and_then(|v| v.as_array()) else {
            continue;
        };
        let texts: Vec<String> = lines
            .iter()
            .filter_map(|arr| arr.as_array())
            .map(|arr| arr.iter().filter_map(|s| s.as_str()).collect::<String>())
            .collect();
        match typ {
            0 => roma = texts,
            1 => trans = texts,
            _ => {}
        }
    }
    Some((trans, roma))
}

/// 提取行首 `[start_ms,dur_ms]` 时间标签 → (start_ms, 标签后剩余文本)
fn parse_line_time(line: &str) -> Option<(i64, &str)> {
    if !line.starts_with('[') {
        return None;
    }
    let close = line.find(']')?;
    let tag = &line[1..close];
    let start = tag.split_once(',')?.0.trim();
    let start_ms = start.parse::<i64>().ok()?;
    Some((start_ms, &line[close + 1..]))
}

/// 剥离逐字时间标签 `<offset_ms,dur_ms,0>` / `<offset_ms,dur_ms>`（仅保留文字）
pub(super) fn strip_word_tags(body: &str) -> String {
    let mut out = String::with_capacity(body.len());
    let mut depth = 0u32;
    for c in body.chars() {
        match c {
            '<' => depth += 1,
            '>' if depth > 0 => depth -= 1,
            c if depth == 0 => out.push(c),
            _ => {}
        }
    }
    out
}
