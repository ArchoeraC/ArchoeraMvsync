// ArchoeraMvsync Audio Framework
// Copyright (C) 2026 Archoera && BetaStudio2
// SPDX-License-Identifier: AGPL-3.0-or-later

/**
 * audio_output_pipewire.h — Linux 原生 PipeWire 输出后端（miniaudio custom backend）
 *
 * 设计：
 *   - 优先使用 PipeWire 原生流（pw_stream），不可用时由 miniaudio context 依次回退
 *     PulseAudio → ALSA（PulseAudio 兼容路径完整保留）。
 *   - 运行期经 dlopen 发现并加载 libpipewire 客户端库：不链接、不把用户名写成
 *     DT_NEEDED，也不硬编码单一 soname。库名/路径由 pkg-config 构建期目录、环境变量、
 *     标准库目录扫描 + 必需符号校验共同决定；缺失时静默回退 PulseAudio。
 *   - 仅 Linux 编译；头文件缺失时编为 no-op stub（构建仍可通过，运行回退 PulseAudio）。
 */
#ifndef ARCHOERA_AUDIO_OUTPUT_PIPEWIRE_H
#define ARCHOERA_AUDIO_OUTPUT_PIPEWIRE_H

#include "audio_output.h"

#include <string.h>

#ifdef __cplusplus
extern "C" {
#endif

/** 当前构建是否包含 PipeWire 后端实现（头文件可用且启用）。 */
int audio_output_pipewire_compiled(void);

/**
 * 动态库文件名是否符合候选模式（libpipewire-<abi>.so[.<version>]）。
 * 不绑定具体 soname；仅按前缀/后缀筛选，最终是否可用由符号校验决定。
 * 纯字符串判定，内联以便各平台单测（含未编译 PipeWire 的 Windows/BSD）复用。
 */
static inline int audio_output_pipewire_is_library_name(const char *name)
{
    const char *so;
    if (!name) return 0;
    if (strncmp(name, "libpipewire-", 12) != 0) return 0;
    if (strstr(name, "module") || strstr(name, "spa")) return 0;
    so = strstr(name, ".so");
    if (!so) return 0;
    /* 允许 libpipewire-X.so 与 libpipewire-X.so.<version...>，拒绝 .soX 怪名 */
    return so[3] == '\0' || so[3] == '.';
}

/**
 * 若编译了 PipeWire 后端，把 custom backend 回调填入 miniaudio context 配置。
 * @return 1 = 已填入；0 = 未编译/不可用（调用方按原后端顺序即可）。
 */
int audio_output_pipewire_prepare_config(ma_context_config *config);

/**
 * 用 PipeWire 节点属性对枚举条目做类别/flag/描述富化（与 PulseAudio 路径对等）。
 * 找不到该 id 的缓存元数据时返回 0（调用方回退名称启发式）。
 */
int audio_output_pipewire_classify(audio_output *io);

#ifdef __cplusplus
}
#endif

#endif /* ARCHOERA_AUDIO_OUTPUT_PIPEWIRE_H */
