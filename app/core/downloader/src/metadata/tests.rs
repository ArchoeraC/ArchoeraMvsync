// ArchoeraMvsync
// Copyright (C) 2026 Archoera && BetaStudio2
// SPDX-License-Identifier: AGPL-3.0-or-later

use base64::Engine;
use flate2::write::ZlibEncoder;
use flate2::Compression;
use std::io::Write;
use std::time::{Duration, Instant};

use crate::models::SourcePlatform;

use super::fallback::mb_throttle;
use super::krc::{decrypt_krc, ms_to_time_tag, parse_krc, strip_word_tags, KRC_KEY};
use super::lyrics::merge_lrc_translation;
use super::metadata_capability_for;

/// 反向构造 KRC 密文（明文 → zlib → 前置 4 字节明文头 → 仅头后内容 XOR → base64），
/// 验证 decrypt_krc 与KG 加密流程互逆。
fn build_krc_base64(plain: &str) -> String {
    let mut enc = ZlibEncoder::new(Vec::new(), Compression::default());
    enc.write_all(plain.as_bytes()).unwrap();
    let z = enc.finish().unwrap();
    let mut payload = vec![0u8; 4];
    payload.extend_from_slice(&z);
    // 头 4 字节不参与 XOR（对齐 decrypt_krc 的 buf[4..]）
    for (i, b) in payload[4..].iter_mut().enumerate() {
        *b ^= KRC_KEY[i % 16];
    }
    base64::engine::general_purpose::STANDARD.encode(payload)
}

#[test]
fn krc_decrypt_roundtrip() {
    let plain = "[id:$00000000]\n[language:eyJjb250ZW50IjpbXX0=]\n[1000,500]<0,120,0>你<120,200,0>好\n[2000,300]<0,100,0>世<100,200,0>界\n";
    let b64 = build_krc_base64(plain);
    assert_eq!(decrypt_krc(&b64).as_deref(), Some(plain));
}

#[test]
fn krc_to_lrc_parses_lines_and_strips_word_tags() {
    let raw = "[id:$00000000]\n\
               [ar:测试歌手]\n\
               [ti:测试歌曲]\n\
               [total:3]\n\
               [language:eyJjb250ZW50IjpbXX0=]\n\
               [1000,500]<0,120,0>你<120,200,0>好\n\
               [2000,300]<0,100,0>世<100,200,0>界\n";
    let parsed = parse_krc(raw);
    assert_eq!(parsed.lrc, "[00:01.000]你好\n[00:02.000]世界\n");
    assert_eq!(parsed.trans, "");
    assert_eq!(parsed.roma, "");
}

#[test]
fn parse_krc_extracts_trans_and_roma() {
    // [language:] base64(json)：type=1 翻译（Hello/World），type=0 罗马音（ni hao/shi jie）
    let raw = "[id:$00000000]\n\
               [language:eyJjb250ZW50IjpbeyJ0eXBlIjoxLCJseXJpY0NvbnRlbnQiOltbIkhlbGxvIl0sWyJXb3JsZCJdXX0seyJ0eXBlIjowLCJseXJpY0NvbnRlbnQiOltbIm5pIGhhbyJdLFsic2hpIGppZSJdXX1dfQ==]\n\
               [1000,500]<0,120,0>你<120,200,0>好\n\
               [2000,300]<0,100,0>世<100,200,0>界\n";
    let parsed = parse_krc(raw);
    assert_eq!(parsed.lrc, "[00:01.000]你好\n[00:02.000]世界\n");
    assert_eq!(parsed.trans, "[00:01.000]Hello\n[00:02.000]World\n");
    assert_eq!(parsed.roma, "[00:01.000]ni hao\n[00:02.000]shi jie\n");
}

#[test]
fn merge_lrc_translation_interleaves_lines() {
    let main = "[00:01.000]你好\n[00:02.000]世界\n";
    let trans = "[00:01.000]Hello\n[00:02.000]World\n";
    assert_eq!(
        merge_lrc_translation(main, trans),
        "[00:01.000]你好\n[00:01.000]Hello\n[00:02.000]世界\n[00:02.000]World\n"
    );
    // 无翻译时原样返回主歌词
    assert_eq!(merge_lrc_translation(main, ""), main);
    // 翻译行不足时仅合并前 N 行
    assert_eq!(
        merge_lrc_translation(main, "[00:01.000]Hello\n"),
        "[00:01.000]你好\n[00:01.000]Hello\n[00:02.000]世界\n"
    );
}

#[test]
fn ms_to_time_tag_formats() {
    assert_eq!(ms_to_time_tag(0), "00:00.000");
    assert_eq!(ms_to_time_tag(61_500), "01:01.500");
}

#[test]
fn strip_word_tags_keeps_bare_text() {
    assert_eq!(strip_word_tags("纯文本"), "纯文本");
    assert_eq!(strip_word_tags(""), "");
}

#[test]
fn mb_throttle_enforces_one_second_gap() {
    // 首次调用立即通过；第二次与首次间隔须 ≥1s（MB 限速）
    mb_throttle();
    let t0 = Instant::now();
    mb_throttle();
    assert!(t0.elapsed() >= Duration::from_millis(950));
}

#[test]
fn capability_registry_matches_platforms() {
    // Kugou / Netease 有平台实现，歌词可信。
    for src in [SourcePlatform::Kugou, SourcePlatform::Netease] {
        let cap = metadata_capability_for(src);
        assert!(cap.provider.is_some(), "{src:?} 应有平台元数据实现");
        assert!(cap.trusted_lyrics, "{src:?} 歌词应可信");
    }
    // QM / Streaming / Bilibili / 未知：无平台实现，歌词可信（沿用内嵌/平台默认）。
    for src in [
        SourcePlatform::Qqmusic,
        SourcePlatform::Streaming,
        SourcePlatform::Bilibili,
        SourcePlatform::Unknown,
    ] {
        let cap = metadata_capability_for(src);
        assert!(cap.provider.is_none(), "{src:?} 不应有平台实现");
        assert!(cap.trusted_lyrics, "{src:?} 歌词应可信");
    }
}
