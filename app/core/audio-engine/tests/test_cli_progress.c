// ArchoeraMvsync Audio Framework
// Copyright (C) 2026 Archoera && BetaStudio2
// SPDX-License-Identifier: AGPL-3.0-or-later

/* CLI 播放模式进度条格式化的确定性单测（纯函数，无 TTY/设备依赖）。 */
#undef NDEBUG /* Release 也执行断言，避免测试变成空壳 */
#include <assert.h>
#include <stdio.h>
#include <string.h>
#include "cli_progress.h"

static int count_char(const char *s, char c)
{
    int n = 0;
    for (; *s; s++) {
        if (*s == c) n++;
    }
    return n;
}

static int bar_cells(const char *line)
{
    const char *lb = strchr(line, '[');
    const char *rb = lb ? strchr(lb, ']') : NULL;
    if (!lb || !rb) return -1;
    int n = 0;
    for (const char *p = lb + 1; p < rb; p++) {
        if (*p == '#' || *p == '-') n++;
    }
    return n;
}

int main(void)
{
    char buf[512];

    /* 起始帧：时间、0%、无填充 */
    int n = cli_progress_format(buf, sizeof(buf), 0.0, 249000.0, 1, 80, 0, 0);
    assert(n > 0 && (size_t)n == strlen(buf));
    assert(strstr(buf, "00:00 / 04:09") != NULL);
    assert(strstr(buf, "  0%") != NULL);
    assert(strstr(buf, "playing") != NULL);
    assert(count_char(buf, '#') == 0);
    assert(bar_cells(buf) > 0);
    assert(n <= 79);

    /* 中间帧：约 25%，填充与空余并存 */
    n = cli_progress_format(buf, sizeof(buf), 62100.0, 249000.0, 1, 80, 0, 0);
    assert(strstr(buf, "01:02 / 04:09") != NULL);
    assert(strstr(buf, " 25%") != NULL);
    assert(count_char(buf, '#') > 0);
    assert(count_char(buf, '-') > 0);
    assert(count_char(buf, '#') + count_char(buf, '-') == bar_cells(buf));
    assert(n <= 79);

    /* 越界位置钳制到 100%，全填充 */
    cli_progress_format(buf, sizeof(buf), 999000.0, 249000.0, 1, 80, 0, 0);
    assert(strstr(buf, "100%") != NULL);
    assert(count_char(buf, '-') == 0);

    /* 暂停状态 */
    cli_progress_format(buf, sizeof(buf), 1000.0, 5000.0, 0, 80, 0, 0);
    assert(strstr(buf, "paused") != NULL);
    assert(strstr(buf, "playing") == NULL);

    /* 时长未知 */
    cli_progress_format(buf, sizeof(buf), 1200.0, 0.0, 1, 80, 0, 0);
    assert(strstr(buf, "--:--") != NULL);
    assert(strstr(buf, "  0%") != NULL);

    /* 超过 1 小时用 h:mm:ss */
    cli_progress_format(buf, sizeof(buf), 3723000.0, 3723000.0, 1, 80, 0, 0);
    assert(strstr(buf, "1:02:03 / 1:02:03") != NULL);

    /* UTF-8 模式使用 █/░（无颜色时） */
    cli_progress_format(buf, sizeof(buf), 124500.0, 249000.0, 1, 80, 0, 1);
    assert(strstr(buf, "\xe2\x96\x88") != NULL);
    assert(strstr(buf, "\xe2\x96\x91") != NULL);
    assert(strchr(buf, '\x1b') == NULL);

    /* 颜色模式带 ANSI 转义 */
    cli_progress_format(buf, sizeof(buf), 124500.0, 249000.0, 1, 80, 1, 1);
    assert(strstr(buf, "\033[") != NULL);
    assert(strstr(buf, "\033[0m") != NULL);

    /* 窄终端退化为时间+百分比（不换行） */
    n = cli_progress_format(buf, sizeof(buf), 30000.0, 60000.0, 1, 30, 1, 0);
    assert(n > 0 && n <= 29);
    assert(strstr(buf, "00:30 / 01:00") != NULL);
    assert(strstr(buf, " 50%") != NULL);
    assert(strchr(buf, '[') == NULL);
    assert(strchr(buf, '\x1b') == NULL);

    printf("ALL PASS\n");
    return 0;
}
