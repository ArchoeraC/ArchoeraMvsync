// ArchoeraMvsync UI
// Copyright (C) 2026 Archoera && BetaStudio2
// SPDX-License-Identifier: AGPL-3.0-or-later

//! 下载域命令：list / add / cancel / remove。

use super::args::{flag_value, limit_args, strip_flags};
use super::{usage_error, Ctx};
use serde_json::json;

pub(super) fn cmd_download(ctx: &Ctx, args: &[String]) -> i32 {
    let sub = args.first().map(String::as_str).unwrap_or("list");
    let rest = if args.len() > 1 { &args[1..] } else { &[][..] };
    match sub {
        "list" => ctx.tool("download_list", json!({ "limit": limit_args(rest, 50) })),
        "add" => {
            let refs = strip_flags(rest);
            if refs.is_empty() {
                return usage_error(ctx, "download");
            }
            let quality = flag_value(rest, &["--quality"]);
            let mut code = 0;
            for r in refs {
                let body = match &quality {
                    Some(q) => json!({ "ref": r, "quality": q }),
                    None => json!({ "ref": r }),
                };
                let c = ctx.tool("download_add", body);
                if c != 0 {
                    code = c;
                }
            }
            code
        }
        "cancel" => match rest.first() {
            Some(id) => ctx.tool("download_cancel", json!({ "taskId": id })),
            None => usage_error(ctx, "download"),
        },
        "remove" => match rest.first() {
            Some(id) => ctx.tool("download_remove", json!({ "taskId": id })),
            None => usage_error(ctx, "download"),
        },
        _ => usage_error(ctx, "download"),
    }
}
