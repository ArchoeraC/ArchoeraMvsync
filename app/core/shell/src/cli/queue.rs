// ArchoeraMvsync UI
// Copyright (C) 2026 Archoera && BetaStudio2
// SPDX-License-Identifier: AGPL-3.0-or-later

//! 队列域命令：list / play / add / rm / move / clear。

use super::args::{first_int, flag_value, strip_flags};
use super::{usage_error, Ctx};
use serde_json::json;

pub(super) fn cmd_queue(ctx: &Ctx, args: &[String]) -> i32 {
    let sub = args.first().map(String::as_str).unwrap_or("list");
    let rest = if args.len() > 1 { &args[1..] } else { &[][..] };
    match sub {
        "list" => ctx.get("/api/queue", &[]),
        "play" => match first_int(rest) {
            Some(i) => ctx.send("POST", "/api/queue/play", Some(&json!({ "index": i }))),
            None => usage_error(ctx, "queue"),
        },
        "add" => {
            let refs = strip_flags(rest);
            if refs.is_empty() {
                return usage_error(ctx, "queue");
            }
            let position = flag_value(args, &["--position"]).unwrap_or_else(|| "next".to_string());
            ctx.send(
                "POST",
                "/api/queue/add",
                Some(&json!({ "tracks": refs, "position": position })),
            )
        }
        "rm" | "remove" => match first_int(rest) {
            Some(i) => ctx.send("DELETE", &format!("/api/queue/tracks/{i}"), None),
            None => usage_error(ctx, "queue"),
        },
        "move" => {
            if rest.len() < 2 {
                return usage_error(ctx, "queue");
            }
            match (rest[0].parse::<i64>(), rest[1].parse::<i64>()) {
                (Ok(from), Ok(to)) => ctx.send(
                    "PUT",
                    "/api/queue/tracks/move",
                    Some(&json!({ "from": from, "to": to })),
                ),
                _ => usage_error(ctx, "queue"),
            }
        }
        "clear" => ctx.send("DELETE", "/api/queue", None),
        _ => usage_error(ctx, "queue"),
    }
}
