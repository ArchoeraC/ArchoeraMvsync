// ArchoeraMvsync UI
// Copyright (C) 2026 Archoera && BetaStudio2
// SPDX-License-Identifier: AGPL-3.0-or-later

//! 播放域命令：seek / volume / repeat / shuffle / quality / play-track。

use super::args::{first_int, parse_on_off};
use super::{usage_error, Ctx};
use serde_json::json;

pub(super) fn cmd_seek(ctx: &Ctx, args: &[String]) -> i32 {
    match first_int(args) {
        Some(ms) => ctx.send(
            "POST",
            "/api/player/seek",
            Some(&json!({ "positionMs": ms })),
        ),
        None => usage_error(ctx, "seek"),
    }
}

pub(super) fn cmd_volume(ctx: &Ctx, args: &[String]) -> i32 {
    match args.first().and_then(|v| v.parse::<f64>().ok()) {
        Some(v) if (0.0..=1.0).contains(&v) => {
            ctx.send("PUT", "/api/player/volume", Some(&json!({ "volume": v })))
        }
        _ => usage_error(ctx, "volume"),
    }
}

pub(super) fn cmd_repeat(ctx: &Ctx, args: &[String]) -> i32 {
    const ALLOWED: [&str; 3] = ["off", "list", "one"];
    match args.first().map(String::as_str) {
        Some(v) if ALLOWED.contains(&v) => {
            ctx.send("PUT", "/api/player/repeat", Some(&json!({ "mode": v })))
        }
        _ => usage_error(ctx, "repeat"),
    }
}

pub(super) fn cmd_shuffle(ctx: &Ctx, args: &[String]) -> i32 {
    match args.first().and_then(|v| parse_on_off(v)) {
        Some(enabled) => ctx.send(
            "PUT",
            "/api/player/shuffle",
            Some(&json!({ "enabled": enabled })),
        ),
        None => usage_error(ctx, "shuffle"),
    }
}

pub(super) fn cmd_quality(ctx: &Ctx, args: &[String]) -> i32 {
    const ALLOWED: [&str; 5] = ["lq", "sq", "hq", "lossless", "hi-res"];
    match args.first().map(String::as_str) {
        Some(v) if ALLOWED.contains(&v) => {
            ctx.send("PUT", "/api/player/quality", Some(&json!({ "quality": v })))
        }
        _ => usage_error(ctx, "quality"),
    }
}

pub(super) fn cmd_play_track(ctx: &Ctx, args: &[String]) -> i32 {
    match args.first() {
        Some(r) => ctx.send("POST", "/api/player/track", Some(&json!({ "ref": r }))),
        None => usage_error(ctx, "play-track"),
    }
}
