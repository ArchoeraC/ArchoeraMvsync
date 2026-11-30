// ArchoeraMvsync UI
// Copyright (C) 2026 Archoera && BetaStudio2
// SPDX-License-Identifier: AGPL-3.0-or-later

//! 搜索域命令：search / search-all。

use super::args::{flag_int, join_query};
use super::{usage_error, Ctx};
use serde_json::json;

pub(super) fn cmd_search(ctx: &Ctx, args: &[String]) -> i32 {
    let Some(source) = args.first() else {
        return usage_error(ctx, "search");
    };
    let rest = &args[1..];
    let limit = flag_int(rest, &["-n", "--limit"], 20);
    let page = flag_int(rest, &["-p", "--page"], 1);
    let query = join_query(rest);
    if query.is_empty() {
        return usage_error(ctx, "search");
    }
    ctx.get(
        "/api/search",
        &[
            ("source".into(), source.clone()),
            ("q".into(), query),
            ("limit".into(), limit.to_string()),
            ("page".into(), page.to_string()),
        ],
    )
}

pub(super) fn cmd_search_all(ctx: &Ctx, args: &[String]) -> i32 {
    let limit = flag_int(args, &["-n", "--limit"], 10);
    let query = join_query(args);
    if query.is_empty() {
        return usage_error(ctx, "search-all");
    }
    ctx.tool(
        "search_all",
        json!({ "query": query, "limitPerSource": limit }),
    )
}
