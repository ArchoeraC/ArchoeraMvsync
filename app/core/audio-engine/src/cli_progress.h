// ArchoeraMvsync Audio Framework
// Copyright (C) 2026 Archoera && BetaStudio2
// SPDX-License-Identifier: AGPL-3.0-or-later

/**
 * cli_progress.h — CLI 播放模式的终端动态进度（彩蛋，仅 TTY）。
 *
 * 只在 stderr 是终端时启用：用 '\r' + ANSI 清行原地重绘单行进度条，
 * 不影响 stdout 音频流，也不影响 control UDS/fd3 的 JSON 事件；重定向
 * 到文件/管道时完全静默。不写持久状态、不依赖音频设备。
 */
#ifndef ARCHOERA_CLI_PROGRESS_H
#define ARCHOERA_CLI_PROGRESS_H

#include <stddef.h>

#ifdef __cplusplus
extern "C" {
#endif

typedef struct {
    int enabled;        /* stderr 为 TTY 且未关闭进度显示 */
    int fd;             /* 输出 fd（stderr） */
    int unicode;        /* 1=使用 █/░/♪，0=ASCII 回退 */
    int color;          /* 1=ANSI 配色 */
    int drawn;          /* 已画过至少一帧（结束时需清行） */
    double last_draw_ms;/* 上次重绘时间（单调毫秒） */
    double last_pos_ms;
    int last_playing;
} CliProgress;

/** 纯格式化：把一帧进度写入 out，返回写入长度（负值=截断/错误）。
 *  cols 为终端列数（含光标列）；pos/duration 单位 ms；playing=0 显示 paused。
 *  color/unicode 供测试与窄终端回退控制。 */
int cli_progress_format(char *out, size_t out_cap,
                        double pos_ms, double duration_ms,
                        int playing, int cols, int color, int unicode);

/** 初始化：检测 fd 是否为 TTY、终端是否支持 ANSI/UTF-8。非 TTY 时 enabled=0。 */
void cli_progress_init(CliProgress *p, int fd);

/** 更新进度（节流约 100ms；位置/状态不变时跳过重绘）。 */
void cli_progress_update(CliProgress *p, double pos_ms, double duration_ms,
                         int playing, double now_ms);

/** 擦除当前进度行但保持启用（播放中打日志前调用，下帧自动重绘）。 */
void cli_progress_clear(CliProgress *p);

/** 结束：清除当前进度行并停用（不输出换行，后续日志从行首继续）。 */
void cli_progress_end(CliProgress *p);

#ifdef __cplusplus
}
#endif

#endif /* ARCHOERA_CLI_PROGRESS_H */
