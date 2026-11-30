// ArchoeraMvsync UI
// Copyright (C) 2026 Archoera && BetaStudio2
// SPDX-License-Identifier: AGPL-3.0-or-later

//! 系统域命令：sleep / call，以及彩蛋 `awa`。

use super::args::flag_value;
use super::{usage_error, Ctx};
use serde_json::{json, Value};

pub(super) fn cmd_sleep(ctx: &Ctx, args: &[String]) -> i32 {
    let Some(first) = args.first() else {
        return usage_error(ctx, "sleep");
    };
    if first == "--end" || first == "end" {
        return ctx.tool("set_sleep_timer", json!({ "endOfTrack": true }));
    }
    match first.parse::<i64>() {
        Ok(m) if m > 0 => ctx.tool("set_sleep_timer", json!({ "minutes": m })),
        _ => usage_error(ctx, "sleep"),
    }
}

pub(super) fn cmd_call(ctx: &Ctx, args: &[String]) -> i32 {
    let Some(name) = args.first() else {
        return usage_error(ctx, "call");
    };
    let rest = &args[1..];
    let raw = flag_value(rest, &["--json", "--body", "-d"]);
    let body = match raw {
        None => json!({}),
        Some(text) => match serde_json::from_str::<Value>(&text) {
            Ok(v) if v.is_object() => v,
            _ => return usage_error(ctx, "call"),
        },
    };
    ctx.tool(name, body)
}

// ── 彩蛋：awa ───────────────────────────────────────────────────

/// `awa` 字符表情素材（**编译进二进制**，随三端分发，无需外部文件）。
///
/// 素材用**字面量** `\033[38;5;Nm` 记录颜色（便于版本管理与 `printf '%b'`）。
pub(super) const AWA_ART: &str = include_str!("../../assets/emoji-2-256.ansi");

/// 彩蛋：`awa` —— 打印字符表情。
///
/// 支持 ANSI 的交互终端下解释字面量转义、保留颜色；否则（`NO_COLOR` /
/// `TERM=dumb` / 非 TTY）剥掉颜色只留字符——该画本身以字符密度成像，去掉颜色
/// 即得黑白版。
pub(super) fn cmd_awa(ctx: &Ctx) -> i32 {
    let rendered = if ctx.styled {
        AWA_ART.replace("\\033", "\x1b")
    } else {
        strip_sgr(AWA_ART)
    };
    print!("{rendered}");
    if !rendered.ends_with('\n') {
        println!();
    }
    0
}

/// 把字面量 `\033[`…`m`（SGR 序列）从字符串中剥除，保留其余字符与换行。
pub(super) fn strip_sgr(s: &str) -> String {
    let mut out = String::with_capacity(s.len());
    let mut chars = s.chars().peekable();
    while let Some(c) = chars.next() {
        if c == '\\' {
            let lookahead: String = chars.clone().take(4).collect();
            if lookahead.starts_with("033[") {
                for _ in 0..4 {
                    chars.next();
                }
                for d in chars.by_ref() {
                    if d == 'm' {
                        break;
                    }
                }
                continue;
            }
        }
        out.push(c);
    }
    out
}
