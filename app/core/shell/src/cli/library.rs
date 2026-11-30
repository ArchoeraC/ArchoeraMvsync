// ArchoeraMvsync UI
// Copyright (C) 2026 Archoera && BetaStudio2
// SPDX-License-Identifier: AGPL-3.0-or-later

//! 库域命令：library / like / unlike / like-status / list-liked。

use super::args::{flag_int, join_query};
use super::{usage_error, Ctx};
use serde_json::json;

pub(super) fn cmd_library(ctx: &Ctx, args: &[String]) -> i32 {
    let limit = flag_int(args, &["-n", "--limit"], 50);
    let offset = flag_int(args, &["--offset"], 0);
    let query = join_query(args);
    let mut q: Vec<(String, String)> = Vec::new();
    if !query.is_empty() {
        q.push(("q".into(), query));
    }
    q.push(("limit".into(), limit.to_string()));
    q.push(("offset".into(), offset.to_string()));
    ctx.get("/api/library/search", &q)
}

pub(super) fn cmd_like(ctx: &Ctx, command: &str, args: &[String]) -> i32 {
    let Some(r) = args.first() else {
        return usage_error(ctx, command);
    };
    let tool = match command {
        "like" => "like_track",
        "unlike" => "unlike_track",
        _ => "get_like_status",
    };
    ctx.tool(tool, json!({ "ref": r }))
}

pub(super) fn cmd_list_liked(ctx: &Ctx, args: &[String]) -> i32 {
    let Some(source) = args.first() else {
        return usage_error(ctx, "list-liked");
    };
    let limit = flag_int(args, &["-n", "--limit"], 100);
    ctx.tool("list_liked", json!({ "source": source, "limit": limit }))
}
