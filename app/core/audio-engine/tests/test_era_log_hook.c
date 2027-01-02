// ArchoeraMvsync Audio Framework
// Copyright (C) 2026 Archoera && BetaStudio2
// SPDX-License-Identifier: AGPL-3.0-or-later

/* era_log 预写钩子契约：日志写出前先调用预钩子（CLI 据此擦除进度行）。 */
#undef NDEBUG /* Release 也执行断言，避免测试变成空壳 */
#include <assert.h>
#include <stdio.h>
#include <string.h>
#include "era_log.h"

static int g_pre_calls = 0;
static int g_sink_calls = 0;
static int g_sink_saw_pre = 0;

static void pre_write(void *ud)
{
    assert(ud == (void *)0x1234);
    g_pre_calls++;
}

static void sink(int level, const char *tag, const char *msg)
{
    (void)level;
    (void)tag;
    assert(strcmp(msg, "hello") == 0);
    g_sink_calls++;
    g_sink_saw_pre = (g_pre_calls > 0);
}

int main(void)
{
    era_log_set_sink(sink, ERA_LOG_INFO);
    era_log_set_pre_write(pre_write, (void *)0x1234);
    era_log_emit(ERA_LOG_INFO, "test", "hello");
    assert(g_pre_calls == 1);
    assert(g_sink_calls == 1);
    assert(g_sink_saw_pre == 1);

    /* min_level 以下丢弃：既不调钩子也不调 sink */
    era_log_emit(ERA_LOG_DEBUG, "test", "hidden");
    assert(g_pre_calls == 1);
    assert(g_sink_calls == 1);

    /* 无 sink 兜底 stderr 也必须触发预钩子 */
    era_log_set_sink(NULL, ERA_LOG_INFO);
    if (!freopen("/dev/null", "w", stderr)) return 2;
    era_log_emit(ERA_LOG_INFO, "test-fallback", "fallback");
    assert(g_pre_calls == 2);

    era_log_set_pre_write(NULL, NULL);
    printf("ALL PASS\n");
    return 0;
}
