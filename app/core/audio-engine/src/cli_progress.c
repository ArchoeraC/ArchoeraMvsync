// ArchoeraMvsync Audio Framework
// Copyright (C) 2026 Archoera && BetaStudio2
// SPDX-License-Identifier: AGPL-3.0-or-later

/**
 * cli_progress.c — CLI 播放模式终端动态进度实现（见 cli_progress.h）。
 */
/* 用默认特性宏（而非严格 POSIX）：macOS/glibc 都需暴露 TIOCGWINSZ/strcasecmp */
#define _DEFAULT_SOURCE 1
#include "cli_progress.h"

#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <strings.h>
#include <unistd.h>
#include <sys/ioctl.h>

/* 进度条格数上限/重绘节流（毫秒） */
#define CLI_PROGRESS_BAR_MAX 40
#define CLI_PROGRESS_INTERVAL_MS 100.0

/* 时间格式：<1h 用 mm:ss，>=1h 用 h:mm:ss；duration 未知（<=0）输出 --:-- */
static void progress_fmt_time(char *buf, size_t cap, double ms, int unknown)
{
    if (unknown || ms < 0) {
        snprintf(buf, cap, "--:--");
        return;
    }
    long total = (long)(ms / 1000.0);
    long h = total / 3600;
    long m = (total % 3600) / 60;
    long s = total % 60;
    if (h > 0) {
        snprintf(buf, cap, "%ld:%02ld:%02ld", h, m, s);
    } else {
        snprintf(buf, cap, "%02ld:%02ld", m, s);
    }
}

/* 追加到 out（返回值同 snprintf，便于累加） */
static int append_str(char *out, size_t cap, size_t *used, const char *s)
{
    if (*used >= cap) return -1;
    int n = snprintf(out + *used, cap - *used, "%s", s);
    if (n < 0 || (size_t)n >= cap - *used) return -1;
    *used += (size_t)n;
    return n;
}

int cli_progress_format(char *out, size_t out_cap,
                        double pos_ms, double duration_ms,
                        int playing, int cols, int color, int unicode)
{
    if (!out || out_cap == 0) return -1;
    out[0] = '\0';
    if (cols < 8) cols = 8;

    int unknown = (duration_ms <= 0.0);
    double ratio = 0.0;
    if (pos_ms < 0.0) pos_ms = 0.0;
    if (!unknown) {
        if (pos_ms > duration_ms) pos_ms = duration_ms;
        ratio = pos_ms / duration_ms;
    }
    if (ratio < 0.0) ratio = 0.0;
    if (ratio > 1.0) ratio = 1.0;
    int pct = (int)(ratio * 100.0 + 0.5);
    if (pct > 100) pct = 100;

    char t_pos[24], t_dur[24];
    progress_fmt_time(t_pos, sizeof(t_pos), pos_ms, 0);
    progress_fmt_time(t_dur, sizeof(t_dur), duration_ms, unknown);

    size_t used = 0;
    const char *note = unicode ? "\xe2\x99\xaa" : "~"; /* ♪ */
    const char *fill_ch = unicode ? "\xe2\x96\x88" : "#"; /* █ */
    const char *empty_ch = unicode ? "\xe2\x96\x91" : "-"; /* ░ */

    /* 常规布局固定部分：前缀+时间+"  ["+"]"+" "+"100%"+"  "+"playing" */
    int fixed = 2 + (int)strlen(t_pos) + 3 + (int)strlen(t_dur) +
                3 + 1 + 1 + 4 + 2 + 7;
    int limit = cols - 1; /* 留最后一列避免自动换行 */
    int bar = limit - fixed;
    if (bar > CLI_PROGRESS_BAR_MAX) bar = CLI_PROGRESS_BAR_MAX;
    if (bar < 0) bar = 0;

    /* 窄终端：退化为「♪ 时间 / 时间 百分比」，不画条 */
    int compact = (bar == 0 && limit < fixed);
    if (compact) color = 0;

    if (!compact) {
        if (color) append_str(out, out_cap, &used, "\033[36m");
        append_str(out, out_cap, &used, note);
        if (color) append_str(out, out_cap, &used, "\033[0m");
        append_str(out, out_cap, &used, " ");
        append_str(out, out_cap, &used, t_pos);
        append_str(out, out_cap, &used, " / ");
        append_str(out, out_cap, &used, t_dur);
        append_str(out, out_cap, &used, "  [");

        int filled = unknown ? 0 : (int)(ratio * (double)bar + 0.5);
        if (filled < 0) filled = 0;
        if (filled > bar) filled = bar;

        char seg[256];
        if (color) append_str(out, out_cap, &used, "\033[32m");
        for (int i = 0; i < filled; i++) {
            if (append_str(out, out_cap, &used, fill_ch) < 0) return -1;
        }
        if (color) append_str(out, out_cap, &used, "\033[0m\033[2m");
        for (int i = filled; i < bar; i++) {
            if (append_str(out, out_cap, &used, empty_ch) < 0) return -1;
        }
        if (color) append_str(out, out_cap, &used, "\033[0m");
        append_str(out, out_cap, &used, "] ");

        /* 百分比 */
        snprintf(seg, sizeof(seg), "%3d%%", pct);
        if (color) append_str(out, out_cap, &used, "\033[1m");
        append_str(out, out_cap, &used, seg);
        if (color) append_str(out, out_cap, &used, "\033[0m");

        append_str(out, out_cap, &used, "  ");
        if (color) append_str(out, out_cap, &used,
                              playing ? "\033[32m" : "\033[33m");
        append_str(out, out_cap, &used, playing ? "playing" : "paused ");
        if (color) append_str(out, out_cap, &used, "\033[0m");
    } else {
        char seg[64];
        int n = snprintf(seg, sizeof(seg), "%s %s / %s %3d%%",
                         note, t_pos, t_dur, pct);
        if (n > 0) append_str(out, out_cap, &used, seg);
    }

    return (int)used;
}

/* 环境变量是否明确关闭进度显示 */
static int progress_env_disabled(void)
{
    const char *v = getenv("ARCHOERA_CLI_PROGRESS");
    if (v && (strcmp(v, "0") == 0 || strcasecmp(v, "false") == 0 ||
              strcasecmp(v, "off") == 0)) {
        return 1;
    }
    return 0;
}

static int locale_is_utf8(void)
{
    static const char *vars[] = {"LC_ALL", "LC_CTYPE", "LANG", NULL};
    for (int i = 0; vars[i]; i++) {
        const char *v = getenv(vars[i]);
        if (!v || !*v || strcmp(v, "C") == 0 || strcmp(v, "POSIX") == 0) continue;
        if (strstr(v, "UTF-8") || strstr(v, "utf-8") ||
            strstr(v, "UTF8") || strstr(v, "utf8")) {
            return 1;
        }
        return 0;
    }
    return 0;
}

void cli_progress_init(CliProgress *p, int fd)
{
    if (!p) return;
    memset(p, 0, sizeof(*p));
    p->fd = fd;
    p->last_draw_ms = -1e18;
    p->enabled = 0;
    if (fd < 0 || !isatty(fd)) return;
    const char *term = getenv("TERM");
    if (term && strcmp(term, "dumb") == 0) return;
    if (progress_env_disabled()) return;

    p->enabled = 1;
    p->unicode = locale_is_utf8();
    p->color = (getenv("NO_COLOR") == NULL);
}

static int progress_term_cols(int fd)
{
    struct winsize ws;
    if (ioctl(fd, TIOCGWINSZ, &ws) == 0 && ws.ws_col > 0) {
        return (int)ws.ws_col;
    }
    return 80;
}

static void progress_write_all(int fd, const char *s, size_t len)
{
    size_t off = 0;
    while (off < len) {
        ssize_t n = write(fd, s + off, len - off);
        if (n <= 0) return;
        off += (size_t)n;
    }
}

void cli_progress_update(CliProgress *p, double pos_ms, double duration_ms,
                         int playing, double now_ms)
{
    if (!p || !p->enabled) return;
    /* 节流：至少 100ms 一帧；暂停/缓冲停顿（位置与状态不变）时放宽到 1s */
    if (p->drawn) {
        double since = now_ms - p->last_draw_ms;
        if (since < CLI_PROGRESS_INTERVAL_MS) return;
        if (pos_ms == p->last_pos_ms &&
            (playing ? 1 : 0) == p->last_playing && since < 1000.0) {
            return;
        }
    }

    int cols = progress_term_cols(p->fd);
    char line[512];
    if (cli_progress_format(line, sizeof(line), pos_ms, duration_ms,
                            playing ? 1 : 0, cols, p->color, p->unicode) <= 0) {
        return;
    }
    progress_write_all(p->fd, "\r\033[2K", 5);
    progress_write_all(p->fd, line, strlen(line));
    p->drawn = 1;
    p->last_draw_ms = now_ms;
    p->last_pos_ms = pos_ms;
    p->last_playing = playing ? 1 : 0;
}

void cli_progress_clear(CliProgress *p)
{
    if (!p || !p->enabled) return;
    if (p->drawn) {
        progress_write_all(p->fd, "\r\033[2K", 5);
        p->drawn = 0;
    }
}

void cli_progress_end(CliProgress *p)
{
    if (!p) return;
    cli_progress_clear(p);
    p->enabled = 0;
}
