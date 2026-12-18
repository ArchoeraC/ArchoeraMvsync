// ArchoeraMvsync Audio Framework
// Copyright (C) 2026 Archoera && BetaStudio2
// SPDX-License-Identifier: AGPL-3.0-or-later

/**
 * reverb.h — 卷积混响 C 薄封装（docs/audio-convolution-reverb.md §4 / §5.2）
 *
 * 职责：内核 `zk_dsp_reverb_*` 路由、IR 预处理/内置预设/用户文件导入、
 * 进程级 IR 分区缓存（LRU，32 MiB 预算）；无内核构建时返回不可用对象并旁通。
 */
#ifndef REVERB_H
#define REVERB_H

#include "audio_engine.h"

#ifdef __cplusplus
extern "C" {
#endif

/** 混响实例（不透明） */
typedef struct Reverb Reverb;

/** 质量档位（运行时可选；与 kernel_bridge.h 的 ZK_REVERB_QUALITY_* 一致）。 */
#define REVERB_QUALITY_ECO          0
#define REVERB_QUALITY_BALANCED     1
#define REVERB_QUALITY_LOW_LATENCY  2

/** 创建混响（sample_rate>0，channels 1..64；默认 BALANCED）。
 *  无内核时仍返回对象但不可用。 */
Reverb *reverb_create(int sample_rate, int channels);

/** 销毁混响（NULL 空操作）。 */
void reverb_destroy(Reverb *rv);

/** 当前构建/实例是否支持混响（无内核或内核创建失败返回 false）。 */
bool reverb_available(const Reverb *rv);

/** 当前质量档位。 */
int reverb_get_quality(const Reverb *rv);

/** 切换质量档位（重建内核实例并丢弃当前 IR 绑定，调用方须重新绑定同档位 IR）。
 *  返回 0 成功、<0 不可用/参数非法/重建失败（失败保留原档位）。 */
int reverb_set_quality(Reverb *rv, int quality);

/** 启用/禁用（禁用 = 逐位旁通并重置状态）。 */
void reverb_set_enabled(Reverb *rv, bool enabled);

/** 湿比 [0,1]（非有限忽略；运行时线性斜坡）。 */
void reverb_set_wet(Reverb *rv, float wet);

/** 预延迟 [0,500] ms（非有限忽略；运行时线性斜坡）。 */
void reverb_set_predelay_ms(Reverb *rv, float predelay_ms);

/** 绑定预编译 IR（内部 retain；采样率/声道/档位不匹配或不可用返回 <0）。 */
int reverb_set_ir(Reverb *rv, const ReverbIr *ir);

/** 清空延迟线/状态（seek/切歌/格式变化）；IR 与参数保留。 */
void reverb_reset(Reverb *rv);

/** 就地处理交错 float32 PCM（samples = 每声道帧数）。 */
void reverb_process(Reverb *rv, float *pcm, int samples);

/** 排空尾音：写纯湿声到 out（最多 max_frames 帧/声道），返回写入帧数。 */
int reverb_flush(Reverb *rv, float *out, int max_frames);

/** 当前有效 IR 尾音总帧数（诊断/预算；旁通 0）。 */
int reverb_tail_frames(const Reverb *rv);

/* ── IR 管理（引用计数；调用方拿到返回指针须在使用后 release） ── */

/** 内置预设 |id|：room / hall / plate（默认 BALANCED 档位）。
 *  返回 retain 后的 IR（失败 NULL）。 */
ReverbIr *reverb_ir_get_preset(const char *preset_id, int sample_rate, int channels);

/** 按质量档位取内置预设（缓存键含档位与分区方案）。 */
ReverbIr *reverb_ir_get_preset_ex(const char *preset_id, int sample_rate,
                                  int channels, int quality);

/**
 * 用户 IR 文件导入（WAV/FLAC/OGG 等，由 FFmpeg 解码 + 重采样到目标
 * sample_rate/channels，单/双声道校验、8s 截断、尾音截断、能量归一化）。
 * 默认 BALANCED 档位；失败返回 NULL 并写 errbuf；不触碰当前播放状态。
 */
ReverbIr *reverb_ir_import_file(const char *path, int sample_rate, int channels,
                                char *errbuf, int errcap);

/** 按质量档位导入用户 IR 文件。 */
ReverbIr *reverb_ir_import_file_ex(const char *path, int sample_rate, int channels,
                                   int quality, char *errbuf, int errcap);

/** 引用计数 retain / release（NULL 空操作）。 */
void reverb_ir_retain(ReverbIr *ir);
void reverb_ir_release(ReverbIr *ir);

/** 有效 IR 帧数 / 声道数 / 采样率 / 档位（NULL 返回 0 或 -1）。 */
int reverb_ir_frames(const ReverbIr *ir);
int reverb_ir_channels(const ReverbIr *ir);
int reverb_ir_sample_rate(const ReverbIr *ir);
int reverb_ir_quality(const ReverbIr *ir);

/** 内置预设 id 判定（1 = room/hall/plate）。 */
int reverb_is_builtin_preset(const char *id);

/**
 * 便捷封装：获取预设/导入文件并绑定到混响（内部管理临时引用）。
 * 失败保留原 IR，返回 <0 并写 errbuf。
 */
int reverb_apply_preset(Reverb *rv, const char *preset_id,
                        char *errbuf, int errcap);
int reverb_apply_ir_file(Reverb *rv, const char *path,
                         char *errbuf, int errcap);

/** 进程级 IR 缓存当前占用字节（诊断/测试；无锁粗略读取）。 */
unsigned long long reverb_ir_cache_bytes(void);

#ifdef __cplusplus
}
#endif

#endif /* REVERB_H */
