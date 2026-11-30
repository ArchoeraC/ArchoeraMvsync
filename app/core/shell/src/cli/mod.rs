// ArchoeraMvsync UI
// Copyright (C) 2026 Archoera && BetaStudio2
// SPDX-License-Identifier: AGPL-3.0-or-later

//! `archoerashell` 原生 CLI：参数解析、命令分派、REST 调用与 REPL。
//!
//! 经本机 MCP 服务的 REST 接口通信（同一退出码约定），不加载 Flutter/Dart。
//!
//! 命令按域拆到子模块（`player` / `queue` / `search` / `library` / `download` /
//! `settings` / `system`），词法与 flag 辅助在 `args`，REPL 循环在 `repl`；
//! 共享类型（[`Ctx`] / [`Globals`]）与命令分派保留在本模块。

mod args;
mod download;
mod library;
mod player;
mod queue;
mod repl;
mod search;
mod settings;
mod system;

use crate::http::{request, RequestError, Target};
use crate::l10n::L10n;
use crate::prefs::{self, Prefs};
use crate::render::Renderer;
use crate::term;
use serde_json::{json, Value};

use args::{limit_args, option_value};
use download::cmd_download;
use library::{cmd_library, cmd_like, cmd_list_liked};
use player::{cmd_play_track, cmd_quality, cmd_repeat, cmd_seek, cmd_shuffle, cmd_volume};
use queue::cmd_queue;
use search::{cmd_search, cmd_search_all};
use settings::{cmd_prefs, cmd_theme};
use system::{cmd_awa, cmd_call, cmd_sleep};

const VERSION: &str = "archoerashell 1.0 · MCP 2025-11-25";

struct Ctx {
    target: Target,
    l10n: L10n,
    json: bool,
    quiet: bool,
    columns: usize,
    styled: bool,
}

impl Ctx {
    fn renderer(&self) -> Renderer {
        Renderer::new(self.columns, self.styled && !self.json, self.l10n.clone())
    }

    fn request(
        &self,
        method: &str,
        path: &str,
        query: &[(String, String)],
        body: Option<&Value>,
    ) -> Result<crate::http::Response, RequestError> {
        request(&self.target, method, path, query, body)
    }

    fn finish(&self, result: Result<crate::http::Response, RequestError>) -> i32 {
        match result {
            Err(RequestError::Timeout) => {
                eprintln!(
                    "{}",
                    self.l10n.fmt(
                        "mcpShellErrTimeout",
                        &[
                            ("host", self.target.host.clone()),
                            ("port", self.target.port.to_string()),
                        ]
                    )
                );
                1
            }
            Err(RequestError::Connect(reason)) | Err(RequestError::Io(reason)) => {
                eprintln!(
                    "{}",
                    self.l10n.fmt(
                        "mcpShellErrConnect",
                        &[
                            ("host", self.target.host.clone()),
                            ("port", self.target.port.to_string()),
                            ("reason", reason),
                        ]
                    )
                );
                eprintln!("{}", self.l10n.raw("mcpShellErrConnectHint"));
                1
            }
            Ok(resp) => {
                if !(200..300).contains(&resp.status) {
                    let text = error_text(&resp.body);
                    match text {
                        Some(t) => eprintln!("{}: {t}", self.l10n.raw("mcpShellErrorPrefix")),
                        None => eprintln!("HTTP {}", resp.status),
                    }
                    return 1;
                }
                if !self.quiet {
                    if self.json {
                        println!("{}", serde_json::to_string(&resp.body).unwrap_or_default());
                    } else {
                        let mut r = self.renderer();
                        r.render(&resp.body);
                        print!("{}", r.out);
                    }
                }
                0
            }
        }
    }

    fn get(&self, path: &str, query: &[(String, String)]) -> i32 {
        let r = self.request("GET", path, query, None);
        self.finish(r)
    }

    fn send(&self, method: &str, path: &str, body: Option<&Value>) -> i32 {
        let r = self.request(method, path, &[], body);
        self.finish(r)
    }

    fn tool(&self, name: &str, body: Value) -> i32 {
        self.send("POST", &format!("/api/tools/{name}"), Some(&body))
    }
}

fn error_text(body: &Value) -> Option<String> {
    let err = body.get("error")?;
    let code = err
        .get("code")
        .map(value_str)
        .unwrap_or_else(|| "error".into());
    let message = err.get("message").map(value_str).unwrap_or_default();
    if message.is_empty() {
        Some(code)
    } else {
        Some(format!("{code}: {message}"))
    }
}

fn value_str(v: &Value) -> String {
    match v {
        Value::String(s) => s.clone(),
        Value::Null => String::new(),
        other => other.to_string(),
    }
}

// ── 命令帮助 ─────────────────────────────────────────────────────

fn help_key(command: &str) -> Option<&'static str> {
    Some(match command {
        "status" => "mcpShellHelpStatus",
        "now-playing" => "mcpShellHelpNowPlaying",
        "play" => "mcpShellHelpPlay",
        "pause" => "mcpShellHelpPause",
        "toggle" => "mcpShellHelpToggle",
        "stop" => "mcpShellHelpStop",
        "next" => "mcpShellHelpNext",
        "prev" => "mcpShellHelpPrev",
        "previous" => "mcpShellHelpPrevious",
        "seek" => "mcpShellHelpSeek",
        "volume" => "mcpShellHelpVolume",
        "repeat" => "mcpShellHelpRepeat",
        "shuffle" => "mcpShellHelpShuffle",
        "quality" => "mcpShellHelpQuality",
        "play-track" => "mcpShellHelpPlayTrack",
        "search" => "mcpShellHelpSearch",
        "search-all" => "mcpShellHelpSearchAll",
        "queue" => "mcpShellHelpQueue",
        "library" => "mcpShellHelpLibrary",
        "library-random" => "mcpShellHelpLibraryRandom",
        "library-stats" => "mcpShellHelpLibraryStats",
        "prefs" => "mcpShellHelpPrefs",
        "theme" => "mcpShellHelpTheme",
        "like" => "mcpShellHelpLike",
        "unlike" => "mcpShellHelpUnlike",
        "like-status" => "mcpShellHelpLikeStatus",
        "list-liked" => "mcpShellHelpListLiked",
        "history" => "mcpShellHelpHistory",
        "history-clear" => "mcpShellHelpHistoryClear",
        "lyrics" => "mcpShellHelpLyrics",
        "download" => "mcpShellHelpDownload",
        "sleep" => "mcpShellHelpSleep",
        "sleep-cancel" => "mcpShellHelpSleepCancel",
        "info" => "mcpShellHelpInfo",
        "tools" => "mcpShellHelpTools",
        "call" => "mcpShellHelpCall",
        _ => return None,
    })
}

fn command_help(ctx: &Ctx, command: &str) -> Option<String> {
    help_key(command).map(|k| ctx.l10n.raw(k))
}

// ── 入口 ─────────────────────────────────────────────────────────

/// 全局可持久状态（REPL 中跨行保留用户覆盖）。
struct Globals {
    host: String,
    port: u16,
    key: String,
    json: bool,
    quiet: bool,
}

pub fn run(args: Vec<String>) -> i32 {
    let prefs: Prefs = prefs::load_prefs();
    let l10n = L10n::new(prefs.locale.clone());
    if !prefs.shell_enabled {
        eprintln!("{}", l10n.raw("mcpShellDisabled"));
        return 2;
    }

    let mut globals = Globals {
        host: "127.0.0.1".to_string(),
        port: prefs.port,
        key: prefs.key.clone(),
        json: false,
        quiet: false,
    };

    if args.is_empty() {
        return if term::stdin_is_tty() {
            repl::repl(&mut globals, &l10n)
        } else {
            repl::batch(&mut globals, &l10n)
        };
    }
    execute(&mut globals, &l10n, &args)
}

fn make_ctx(globals: &Globals, l10n: &L10n) -> Ctx {
    Ctx {
        target: Target {
            host: globals.host.clone(),
            port: globals.port,
            key: globals.key.clone(),
        },
        l10n: l10n.clone(),
        json: globals.json,
        quiet: globals.quiet,
        columns: term::columns(),
        styled: term::use_style(),
    }
}

/// 解析 + 执行一条命令。返回退出码。
fn execute(globals: &mut Globals, l10n: &L10n, argv: &[String]) -> i32 {
    let tokens: Vec<String> = argv.to_vec();
    let mut i = 0;
    while i < tokens.len() {
        let t = tokens[i].clone();
        if t == "--" {
            i += 1;
            break;
        }
        if t == "-h" || t == "--help" {
            let ctx = make_ctx(globals, l10n);
            println!("{}", ctx.l10n.raw("mcpShellUsage"));
            return 0;
        }
        if t == "-V" || t == "--version" {
            println!("{VERSION}");
            return 0;
        }
        if t == "-j" || t == "--json" {
            globals.json = true;
            i += 1;
            continue;
        }
        if t == "-q" || t == "--quiet" {
            globals.quiet = true;
            i += 1;
            continue;
        }
        if t == "--host" || t.starts_with("--host=") {
            match option_value(&tokens, i, "--host") {
                Some((v, used)) => {
                    globals.host = v;
                    i += used;
                    continue;
                }
                None => return option_error(l10n, "mcpShellErrNeedValue", &[("option", "--host")]),
            }
        }
        if t == "-p" || t == "--port" || t.starts_with("--port=") {
            let name = if t == "-p" { "--port" } else { t.as_str() };
            match option_value(&tokens, i, name) {
                Some((v, used)) => {
                    match v.parse::<i64>() {
                        Ok(n) if (1..=65535).contains(&n) => globals.port = n as u16,
                        _ => {
                            return option_error(
                                l10n,
                                "mcpShellErrBadPort",
                                &[("value", v.as_str())],
                            )
                        }
                    }
                    i += used;
                    continue;
                }
                None => return option_error(l10n, "mcpShellErrNeedValue", &[("option", "--port")]),
            }
        }
        if t == "-k" || t == "--key" || t.starts_with("--key=") {
            let name = if t == "-k" { "--key" } else { t.as_str() };
            match option_value(&tokens, i, name) {
                Some((v, used)) => {
                    globals.key = v;
                    i += used;
                    continue;
                }
                None => return option_error(l10n, "mcpShellErrNeedValue", &[("option", "--key")]),
            }
        }
        if t.starts_with('-') && t.len() > 1 {
            return option_error(l10n, "mcpShellErrUnknownOption", &[("option", t.as_str())]);
        }
        break;
    }

    let command = tokens.get(i).cloned().unwrap_or_default();
    let rest: Vec<String> = if i < tokens.len() {
        tokens[i + 1..].to_vec()
    } else {
        Vec::new()
    };
    if command.is_empty() {
        let ctx = make_ctx(globals, l10n);
        eprintln!("{}", ctx.l10n.raw("mcpShellUsage"));
        return 2;
    }
    let ctx = make_ctx(globals, l10n);
    if command == "help" {
        if let Some(first) = rest.first() {
            if let Some(help) = command_help(&ctx, first) {
                println!("{help}");
                return 0;
            }
        }
        println!("{}", ctx.l10n.raw("mcpShellUsage"));
        return 0;
    }
    if rest.iter().any(|a| a == "-h" || a == "--help") {
        if let Some(help) = command_help(&ctx, &command) {
            println!("{help}");
            return 0;
        }
    }

    dispatch(&ctx, &command, &rest)
}

fn option_error(l10n: &L10n, key: &str, args: &[(&str, &str)]) -> i32 {
    let owned: Vec<(&str, String)> = args.iter().map(|(k, v)| (*k, v.to_string())).collect();
    eprintln!("{}", l10n.fmt(key, &owned));
    2
}

// ── 分派 ─────────────────────────────────────────────────────────

fn dispatch(ctx: &Ctx, command: &str, args: &[String]) -> i32 {
    match command {
        "info" => ctx.get("/api/info", &[]),
        "status" => ctx.get("/api/status", &[]),
        "now-playing" => ctx.get("/api/now-playing", &[]),
        "tools" => ctx.get("/api/tools", &[]),
        "play" | "pause" | "toggle" | "stop" => {
            ctx.send("POST", &format!("/api/player/{command}"), None)
        }
        "next" => ctx.send("POST", "/api/player/next", None),
        "prev" | "previous" => ctx.send("POST", "/api/player/previous", None),
        "seek" => cmd_seek(ctx, args),
        "volume" => cmd_volume(ctx, args),
        "repeat" => cmd_repeat(ctx, args),
        "shuffle" => cmd_shuffle(ctx, args),
        "quality" => cmd_quality(ctx, args),
        "play-track" => cmd_play_track(ctx, args),
        "search" => cmd_search(ctx, args),
        "search-all" => cmd_search_all(ctx, args),
        "queue" => cmd_queue(ctx, args),
        "library" => cmd_library(ctx, args),
        "library-random" => ctx.tool("library_random", json!({ "limit": limit_args(args, 20) })),
        "library-stats" => ctx.send("POST", "/api/tools/library_stats", None),
        "prefs" => cmd_prefs(ctx, args),
        "theme" => cmd_theme(ctx, args),
        "like" | "unlike" | "like-status" => cmd_like(ctx, command, args),
        "list-liked" => cmd_list_liked(ctx, args),
        "history" => ctx.tool("history_list", json!({ "limit": limit_args(args, 50) })),
        "history-clear" => ctx.send("POST", "/api/tools/history_clear", None),
        "lyrics" => ctx.send("POST", "/api/tools/get_lyrics", None),
        "download" => cmd_download(ctx, args),
        "sleep" => cmd_sleep(ctx, args),
        "sleep-cancel" => ctx.send("POST", "/api/tools/cancel_sleep_timer", None),
        "call" => cmd_call(ctx, args),
        // 彩蛋：`awa` 显示字符表情（见 cmd_awa）。
        "awa" => cmd_awa(ctx),
        _ => {
            eprintln!(
                "{}",
                ctx.l10n.fmt(
                    "mcpShellErrUnknownCommand",
                    &[("command", command.to_string())]
                )
            );
            eprintln!("{}", ctx.l10n.raw("mcpShellHint"));
            2
        }
    }
}

fn usage_error(ctx: &Ctx, command: &str) -> i32 {
    eprintln!("{}", ctx.l10n.raw("mcpShellUsageError"));
    if let Some(help) = command_help(ctx, command) {
        eprintln!("{help}");
    }
    eprintln!("{}", ctx.l10n.raw("mcpShellHint"));
    2
}

#[cfg(test)]
mod tests {
    use super::args::{flag_int, flag_value, parse_on_off, shell_split, strip_flags};
    use super::system::{strip_sgr, AWA_ART};
    use super::*;

    #[test]
    fn split_handles_quotes_and_escapes() {
        assert_eq!(
            shell_split("search netease 周杰伦 晴天 -n 5"),
            vec!["search", "netease", "周杰伦", "晴天", "-n", "5"]
        );
        assert_eq!(
            shell_split("search netease \"Jay Chou\" -n 3"),
            vec!["search", "netease", "Jay Chou", "-n", "3"]
        );
        assert_eq!(shell_split("play-track 'a b'"), vec!["play-track", "a b"]);
        assert_eq!(shell_split("   "), Vec::<String>::new());
    }

    #[test]
    fn parses_on_off() {
        assert_eq!(parse_on_off("ON"), Some(true));
        assert_eq!(parse_on_off("off"), Some(false));
        assert_eq!(parse_on_off("maybe"), None);
    }

    #[test]
    fn strips_flags_with_values() {
        assert_eq!(
            strip_flags(&["x".into(), "-n".into(), "5".into(), "y".into()]),
            vec!["x", "y"]
        );
        assert_eq!(strip_flags(&["--offset=3".into(), "q".into()]), vec!["q"]);
    }

    #[test]
    fn flag_readers() {
        let args = vec![
            "-n".to_string(),
            "10".to_string(),
            "--position=end".to_string(),
        ];
        assert_eq!(flag_int(&args, &["-n", "--limit"], 20), 10);
        assert_eq!(flag_value(&args, &["--position"]).as_deref(), Some("end"));
    }

    #[test]
    fn help_key_covers_core_commands() {
        for cmd in ["status", "search", "queue", "download", "call", "info"] {
            assert!(help_key(cmd).is_some(), "缺少 {cmd} 的帮助键");
        }
        assert!(help_key("bogus").is_none());
    }

    #[test]
    fn strip_sgr_drops_literal_color_codes() {
        // 字面量 `\033[...m`（素材格式）应被整体剥除，只留字符。
        assert_eq!(strip_sgr("\\033[38;5;168m=+\\033[0m"), "=+");
        assert_eq!(strip_sgr("\\033[38;5;168m\\033[0m"), "");
        assert_eq!(strip_sgr("plain text"), "plain text");
        // 单独的反斜杠不是 SGR，保留原样（含换行）。
        assert_eq!(strip_sgr("a\\nb"), "a\\nb");
    }

    #[test]
    fn awa_art_is_embedded_with_color() {
        assert!(!AWA_ART.is_empty());
        // 素材应含字面量 SGR 颜色序列。
        assert!(AWA_ART.contains("\\033["));
        // 剥掉颜色后仍应是可打印的字符画。
        let mono = strip_sgr(AWA_ART);
        assert!(mono.contains('@'));
        assert!(!mono.contains("\\033["));
    }
}
