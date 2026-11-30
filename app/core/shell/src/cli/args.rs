// ArchoeraMvsync UI
// Copyright (C) 2026 Archoera && BetaStudio2
// SPDX-License-Identifier: AGPL-3.0-or-later

//! CLI 词法与参数解析辅助：REPL 分词、选项取值、子命令 flag 读取。

// ── 词法 ──────────────────────────────────────────────────────────

/// 解析一行 REPL 输入为参数（支持单/双引号与反斜杠转义）。
pub(super) fn shell_split(line: &str) -> Vec<String> {
    let mut out = Vec::new();
    let mut cur = String::new();
    let mut quoted: Option<char> = None;
    let mut has = false;
    let mut chars = line.chars().peekable();
    while let Some(c) = chars.next() {
        match quoted {
            Some(q) => {
                if c == q {
                    quoted = None;
                } else if c == '\\' && q == '"' {
                    if let Some(&n) = chars.peek() {
                        cur.push(n);
                        chars.next();
                    }
                } else {
                    cur.push(c);
                }
            }
            None => match c {
                '\'' | '"' => {
                    quoted = Some(c);
                    has = true;
                }
                '\\' => {
                    if let Some(&n) = chars.peek() {
                        cur.push(n);
                        chars.next();
                        has = true;
                    }
                }
                c if c.is_whitespace() => {
                    if has || !cur.is_empty() {
                        out.push(std::mem::take(&mut cur));
                        has = false;
                    }
                }
                c => {
                    cur.push(c);
                    has = true;
                }
            },
        }
    }
    if has || !cur.is_empty() {
        out.push(cur);
    }
    out
}

/// 选项取值：支持 `--opt value` 与 `--opt=value`，返回 (值, 消耗 token 数)。
pub(super) fn option_value(
    tokens: &[String],
    index: usize,
    _name: &str,
) -> Option<(String, usize)> {
    let token = &tokens[index];
    if let Some(eq) = token.find('=') {
        return Some((token[eq + 1..].to_string(), 1));
    }
    tokens.get(index + 1).map(|v| (v.clone(), 2))
}

// ── 参数解析辅助 ─────────────────────────────────────────────────

pub(super) fn first_int(args: &[String]) -> Option<i64> {
    for a in args {
        if a.starts_with('-') {
            continue;
        }
        if let Ok(v) = a.parse::<i64>() {
            return Some(v);
        }
    }
    None
}

pub(super) fn flag_int(args: &[String], names: &[&str], fallback: i64) -> i64 {
    for (i, a) in args.iter().enumerate() {
        for name in names {
            if a == name {
                if let Some(v) = args.get(i + 1).and_then(|s| s.parse::<i64>().ok()) {
                    return v;
                }
            }
            if let Some(rest) = a.strip_prefix(&format!("{name}=")) {
                if let Ok(v) = rest.parse::<i64>() {
                    return v;
                }
            }
        }
    }
    fallback
}

pub(super) fn flag_value(args: &[String], names: &[&str]) -> Option<String> {
    for (i, a) in args.iter().enumerate() {
        for name in names {
            if a == name {
                if let Some(v) = args.get(i + 1) {
                    return Some(v.clone());
                }
            }
            if let Some(rest) = a.strip_prefix(&format!("{name}=")) {
                return Some(rest.to_string());
            }
        }
    }
    None
}

pub(super) fn limit_args(args: &[String], fallback: i64) -> i64 {
    flag_int(args, &["-n", "--limit"], fallback)
}

pub(super) fn strip_flags(args: &[String]) -> Vec<String> {
    let mut out = Vec::new();
    let mut i = 0;
    while i < args.len() {
        let a = &args[i];
        if a.starts_with("--") && a.contains('=') {
            i += 1;
            continue;
        }
        if a.starts_with('-') {
            if i + 1 < args.len() && !args[i + 1].starts_with('-') {
                i += 2;
            } else {
                i += 1;
            }
            continue;
        }
        out.push(a.clone());
        i += 1;
    }
    out
}

pub(super) fn join_query(args: &[String]) -> String {
    strip_flags(args).join(" ")
}

pub(super) fn parse_on_off(v: &str) -> Option<bool> {
    match v.to_ascii_lowercase().as_str() {
        "on" | "true" | "1" | "yes" => Some(true),
        "off" | "false" | "0" | "no" => Some(false),
        _ => None,
    }
}
