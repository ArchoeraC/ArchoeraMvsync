// ArchoeraMvsync
// Copyright (C) 2026 Archoera && BetaStudio2
// SPDX-License-Identifier: AGPL-3.0-or-later

// ============================================================
// 路径 & 文件名（自 lib.rs 拆出）
//
// 戒律 13.2：全在 Rust，Dart 只传 title/artist/quality。
// ============================================================

use std::path::PathBuf;

use crate::models::EnqueueRequest;

/// 非法字符替换 + 路径穿越防护（对齐设计稿 §3.3，与 `local-library` 的 `orgSanitize` 一致）：
/// - `\ / : * ? " < > |` 与 ASCII 控制字符 → `_`；
/// - 去掉首尾空白与点号——`"."` / `".."` / 全点串归一为空串，避免由元数据派生的
///   `..` 段使 `destPath` 越出 `rootDir`（大小写不敏感文件系统亦受益）。
/// 调用方对空结果有各自回退（ByArtist 空歌手回退平铺；文件名空 → "untitled"）。
fn sanitize_filename(s: &str) -> String {
    let replaced: String = s
        .chars()
        .map(|c| match c {
            '\\' | '/' | ':' | '*' | '?' | '"' | '<' | '>' | '|' => '_',
            c if c.is_control() => '_',
            c => c,
        })
        .collect();
    replaced.trim().trim_matches('.').trim().to_string()
}

/// 渲染文件名模板（占位符 {artist}/{title}/{album}，未知占位符原样保留）。
fn render_template(template: &str, artist: &str, title: &str, album: &str) -> String {
    let mut out = String::with_capacity(template.len() + 16);
    let mut rest = template;
    while let Some(pos) = rest.find('{') {
        out.push_str(&rest[..pos]);
        let Some(end) = rest[pos..].find('}') else {
            out.push_str(&rest[pos..]);
            rest = "";
            break;
        };
        match &rest[pos + 1..pos + end] {
            "artist" => out.push_str(artist),
            "title" => out.push_str(title),
            "album" => out.push_str(album),
            _ => out.push_str(&rest[pos..pos + end + 1]), // 未知占位符原样保留
        }
        rest = &rest[pos + end + 1..];
    }
    out.push_str(rest);
    out
}

/// 计算基础路径（不做同名去重）：root[/Platform|/Artist]/`<模板渲染>.{ext}`
///
/// [template] 为文件名模板（含 {artist}/{title}/{album} 占位符）；
/// 渲染后经 [sanitize_filename] 清洗，空结果回退 "untitled"。
fn compute_base_path(
    root: &PathBuf,
    strategy: i32,
    template: &str,
    request: &EnqueueRequest,
) -> PathBuf {
    let mut dir = root.clone();
    match strategy {
        // 1 = bySource：root/Platform/
        1 => dir.push(request.source.as_str().to_uppercase()),
        // 2 = byArtist：root/<artist>/（歌手名为空时回退平铺）
        2 => {
            let artist = sanitize_filename(request.artist.trim());
            if !artist.is_empty() {
                dir.push(artist);
            }
        }
        _ => {}
    }
    let artist = sanitize_filename(request.artist.trim());
    let title = sanitize_filename(request.title.trim());
    let album = sanitize_filename(request.album.as_deref().unwrap_or("").trim());
    let stem = render_template(template, &artist, &title, &album);
    // 模板字面量也可能含非法字符 → 整体清洗（\ / : * ? " < > | → _）
    let stem = sanitize_filename(&stem);
    // 艺术家为空时去除模板首尾的分隔符（如 "{artist} - {title}" → "Title"）
    let stem = stem.trim().trim_matches('-').trim().to_string();
    let stem = if stem.is_empty() {
        "untitled".to_string()
    } else {
        stem
    };
    let ext = request.quality.guess_ext();
    dir.join(format!("{stem}.{ext}"))
}

/// 计算最终 dest / tmp 路径：
/// - 目录策略：0=flat（root 下平铺），1=bySource（root/Platform/）
/// - 已存在同路径 → 追加 " (1)"、" (2)" ...（同名不覆盖）
pub(crate) fn compute_paths(
    root: &PathBuf,
    strategy: i32,
    template: &str,
    request: &EnqueueRequest,
) -> (PathBuf, PathBuf) {
    let base = compute_base_path(root, strategy, template, request);
    let mut n = 0usize;
    let dest = loop {
        let candidate = if n == 0 {
            base.clone()
        } else {
            let stem = base
                .file_stem()
                .unwrap_or_default()
                .to_string_lossy()
                .into_owned();
            let ext = base
                .extension()
                .unwrap_or_default()
                .to_string_lossy()
                .into_owned();
            base.with_file_name(format!("{stem} ({n}).{ext}"))
        };
        if !candidate.exists() {
            break candidate;
        }
        n += 1;
    };
    let tmp = PathBuf::from(format!("{}.tmp", dest.to_string_lossy()));
    (dest, tmp)
}

/// 替换扩展名为 [ext] 并做同名去重（已存在则追加 " (1)"、" (2)"...）。
/// 下载 URL 解析完成后音质可能降级，用实际格式校正 dest 扩展名时调用。
pub(crate) fn compute_unique_dest(original: &PathBuf, ext: &str) -> PathBuf {
    let stem = original
        .file_stem()
        .unwrap_or_default()
        .to_string_lossy()
        .into_owned();
    let mut n = 0usize;
    loop {
        let candidate = if n == 0 {
            original.with_file_name(format!("{stem}.{ext}"))
        } else {
            original.with_file_name(format!("{stem} ({n}).{ext}"))
        };
        if !candidate.exists() {
            return candidate;
        }
        n += 1;
    }
}

#[cfg(test)]
mod template_tests {
    use super::render_template;
    use super::sanitize_filename;

    #[test]
    fn render_default() {
        assert_eq!(
            render_template("{artist} - {title}", "周杰伦", "晴天", ""),
            "周杰伦 - 晴天"
        );
    }

    #[test]
    fn render_album_and_missing() {
        // 空 artist → 模板渲染后由调用方 trim 分隔符，此处只验证渲染本身
        assert_eq!(render_template("{title}", "周杰伦", "晴天", ""), "晴天");
        assert_eq!(
            render_template("{album}/{title}", "周杰伦", "晴天", "叶惠美"),
            "叶惠美/晴天"
        );
    }

    #[test]
    fn render_unknown_placeholder_preserved() {
        assert_eq!(
            render_template("{artist} - {foo} {title}", "周杰伦", "晴天", ""),
            "周杰伦 - {foo} 晴天"
        );
    }

    #[test]
    fn sanitize_illegal_chars() {
        assert_eq!(
            sanitize_filename("a/b\\c:d*e?f\"g<h>i|j"),
            "a_b_c_d_e_f_g_h_i_j"
        );
    }

    #[test]
    fn sanitize_strips_dot_traversal() {
        // SEC-11：由元数据派生的 `..` 段必须归一，避免 destPath 越出 rootDir
        assert_eq!(sanitize_filename(".."), "");
        assert_eq!(sanitize_filename("."), "");
        assert_eq!(sanitize_filename("..."), "");
        // 首尾点被去除；路径分隔符已替换为 `_`，故不存在 `..` 路径段
        assert_eq!(sanitize_filename("../etc"), "_etc");
        assert_eq!(sanitize_filename("a/../../b"), "a_.._.._b");
        assert_eq!(sanitize_filename("..\\..\\windows"), "_.._windows");
        // 控制字符（含 NUL / 换行）归一为 `_`
        assert_eq!(sanitize_filename("a\u{0000}b\nc"), "a_b_c");
        // 首尾空白一并去除
        assert_eq!(sanitize_filename("  ..  "), "");
    }

    #[test]
    fn sanitize_absolute_and_drive_not_traversal() {
        // 绝对路径的前导分隔符被替换为 `_`，join 后仍落在 root 之下
        assert_eq!(sanitize_filename("/etc/passwd"), "_etc_passwd");
        assert_eq!(sanitize_filename("C:\\Windows"), "C__Windows");
    }

    /// destPath 必须始终落在 rootDir 之内（组合校验，覆盖 artist 目录 + 模板两条派生路径）。
    #[test]
    fn compute_base_path_stays_within_root() {
        use super::compute_base_path;
        use crate::models::{EnqueueRequest, SourcePlatform};
        use std::path::PathBuf;
        let root = PathBuf::from("/downloads");
        let strategies = [0, 1, 2];
        let templates = [
            "{artist} - {title}",
            "{artist}/{title}",
            "{album}/{artist}/{title}",
        ];
        let evil = ["..", "../..", "/etc", "..\\..", "a/b", "...."];

        for strategy in strategies {
            for template in templates {
                for artist in evil {
                    for title in evil {
                        let req = EnqueueRequest {
                            source: SourcePlatform::Kugou,
                            title: title.into(),
                            artist: artist.into(),
                            album: Some(artist.into()),
                            ..Default::default()
                        };
                        let p = compute_base_path(&root, strategy, template, &req);
                        assert!(
                            p.starts_with(&root),
                            "out of bounds: strategy={strategy} tmpl={template} artist={artist:?} title={title:?} -> {}",
                            p.display()
                        );
                        // 不得出现 `..` 路径段（starts_with 无法识别的中间穿越）
                        assert!(
                            !p.components()
                                .any(|c| matches!(c, std::path::Component::ParentDir)),
                            "contains ParentDir segment: {}",
                            p.display()
                        );
                    }
                }
            }
        }
    }
}
