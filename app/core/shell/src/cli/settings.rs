// ArchoeraMvsync UI
// Copyright (C) 2026 Archoera && BetaStudio2
// SPDX-License-Identifier: AGPL-3.0-or-later

//! 设置域命令：prefs / theme。

use super::args::strip_flags;
use super::{usage_error, Ctx};
use serde_json::json;

pub(super) fn cmd_prefs(ctx: &Ctx, args: &[String]) -> i32 {
    let keys = strip_flags(args);
    let mut q: Vec<(String, String)> = Vec::new();
    if !keys.is_empty() {
        q.push(("keys".into(), keys.join(",")));
    }
    ctx.get("/api/preferences", &q)
}

pub(super) fn cmd_theme(ctx: &Ctx, args: &[String]) -> i32 {
    const ALLOWED: [&str; 3] = ["light", "dark", "system"];
    match args.first().map(String::as_str) {
        Some(v) if ALLOWED.contains(&v) => ctx.tool("set_theme_mode", json!({ "mode": v })),
        _ => usage_error(ctx, "theme"),
    }
}
