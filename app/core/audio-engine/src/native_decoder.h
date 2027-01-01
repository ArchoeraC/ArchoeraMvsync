// ArchoeraMvsync Audio Framework
// Copyright (C) 2026 Archoera && BetaStudio2
// SPDX-License-Identifier: AGPL-3.0-or-later

/**
 * native_decoder.h — 自研 Zig 内核（archoera_kernel）解码器封装
 *
 * engine_mode == EraAudio 时 pipeline 优先尝试 native_decoder_open，
 * 失败（未接管 / 打开错误 / 内核未链接）由调用方回退 FFmpeg decoder_open。
 * 本模块仅封装 include/kernel_bridge.h 的 zk_* C ABI，对齐 decoder.h
 * 的最小公共接口（采样率/声道/时长/codec_name + 读帧），输出 float32 交错。
 */
#ifndef NATIVE_DECODER_H
#define NATIVE_DECODER_H

#include <stdbool.h>
#include <stddef.h>
#include <stdint.h>

#ifdef __cplusplus
extern "C" {
#endif

/* 导出标记：主库（archoera_mediaengine.so）以 -fvisibility=hidden 编译，池温存
 * 控制面须标 default 可见性，宿主/测试/基准才能从共享库查到；静态/CLI 链接
 * 不受影响。Windows 由导出表处理，不需要 dllexport。 */
#if defined(_WIN32)
#define NATIVE_DECODER_API
#elif defined(__GNUC__)
#define NATIVE_DECODER_API __attribute__((visibility("default")))
#else
#define NATIVE_DECODER_API
#endif

typedef struct NativeDecoder NativeDecoder;

/** 解码源信息（open 成功时填充；字符串生命周期与 NativeDecoder 一致，只读） */
typedef struct NativeInfo {
    int          sample_rate;
    int          channels;
    int          bits_per_sample;
    int64_t      duration_us;
    int          duration_known; /**< 0=exact 1=estimate 2=unknown */
    const char  *codec_name;     /**< 如 "pcm_s16le"（对齐 FFmpeg 命名） */
    const char  *format_name;    /**< 如 "wav" */
} NativeInfo;

/** 内核是否已在构建期链接可用（CMake HAS_ARCHOERA_KERNEL）。 */
bool native_decoder_available(void);

/**
 * 扩展名接管判定（方向③ F5 门控；内部走 zk_takeover_of_ext）。
 *
 * @param path 文件路径或 URL（取最后一个 '.' 后的扩展名；路径/查询串中的点忽略）
 * @return 1 = 该扩展名明确已接管（优先 native）；
 *         0 = 明确未接管（调用方可跳过无效 native open，直接 FFmpeg）；
 *        -1 = 未知扩展名/无扩展名/内核未链接（保留 try-then-fallback）。
 * 仅看扩展名，不读取文件内容；格式开关由内核编译期常量决定。
 */
int native_decoder_taken_over_by_ext(const char *path);

/**
 * 打开自研内核解码器。
 *
 * @param path          输入文件路径
 * @param info          成功时填充解码源信息（可传 NULL）
 * @param status_out    失败时输出稳定状态码（ZkStatus：1=unsupported→应回退
 *                      FFmpeg；2=open_failed 等），成功输出 0；可传 NULL
 * @param errbuf/errbuf_size 失败诊断缓冲（可传 NULL/0）
 * @return 成功返回解码器句柄；失败返回 NULL（未接管/打不开/内核未链接）
 */
NativeDecoder *native_decoder_open(const char *path, NativeInfo *info,
                                   int *status_out,
                                   char *errbuf, int errbuf_size);

/**
 * 方案 A：内部播放入口（本地路径、零偏移）——池启用且策略允许时把 open 与
 * 首读合并为一次 Worker 派发（zk_engine_open_prime）。`prime_frames` 为首读
 * 请求帧数（0 = 等价 [native_decoder_open]）。公开读写契约不变；
 * 未启用池 / 策略关闭 / 非播放路径时退回原 open+read。运行时开关
 * `ARCHOERA_ERA_PRIME=1` 显式开启（默认关，保留普通派发）。
 */
NativeDecoder *native_decoder_open_playback(const char *path, int prime_frames,
                                            NativeInfo *info, int *status_out,
                                            char *errbuf, int errbuf_size);

/**
 * 从内存字节切片打开自研内核解码器（纯内存源；docs/audio-memory-source.md §7）。
 * 契约同 [native_decoder_open]；`data` 所有权归调用方，须覆盖解码器生命周期。
 * 走直连 decoder 路径（非池）；未接管格式返回 NULL（调用方回退 FFmpeg-mem）。
 */
NativeDecoder *native_decoder_open_mem(const void *data, size_t len, NativeInfo *info,
                                       int *status_out,
                                       char *errbuf, int errbuf_size);

/** 方案 A：驻留内存源播放入口（open+prime 合并派发；契约同 [_playback]）。 */
NativeDecoder *native_decoder_open_mem_playback(const void *data, size_t len, int prime_frames,
                                                NativeInfo *info, int *status_out,
                                                char *errbuf, int errbuf_size);

/**
 * 从**宿主回调流**打开自研内核解码器（在线流式源；docs/audio-kernel-zig.md
 * §6.1/§7）。内核零网络栈——传输由 C 壳注入，本层只消费字节流。契约同
 * [native_decoder_open]；`ctx` 与两个回调生命周期归调用方，须覆盖解码器；
 * [native_decoder_close] 不释放 ctx。
 *
 * `on_read(ctx, buf, len)` 返回实际字节（0=EOF）；`on_seek(ctx, off, whence,
 * buffered)` 非 0 = 成功，whence 0=start/1=current/2=end，current 语义见
 * kernel_bridge.h。`size_hint` = 已知总字节（0=未知）。
 */
NativeDecoder *native_decoder_open_cb(void *ctx,
                                      size_t (*on_read)(void *, unsigned char *, size_t),
                                      int (*on_seek)(void *, long long, int, size_t),
                                      unsigned long long size_hint,
                                      NativeInfo *info, int *status_out,
                                      char *errbuf, int errbuf_size);

/**
 * 从 **EraAudio 原生 HTTP(S)** 打开自研内核解码器（在线直链；内核自研请求/
 * 响应解析，不依赖宿主 FFmpeg AVIO 传输，见 kernel/net.zig）。
 *
 * 契约同 [native_decoder_open]；`url` 仅在调用内被读取。失败（非 http(s) /
 * 连接 / TLS / 状态码 / 未接管格式 / 内核未链接）返回 NULL 且 status_out 写
 * 稳定状态码，调用方据此回退宿主 AVIO 路径或 FFmpeg 主后端。
 *
 * [headers]：额外请求头（`\n`/`\r\n` 分行；NULL = 无），如 `User-Agent`，
 * 供后端按客户端标识放行；仅本调用内读取。
 */
NativeDecoder *native_decoder_open_url(const char *url, const char *headers, NativeInfo *info,
                                       int *status_out,
                                       char *errbuf, int errbuf_size);

/**
 * 解码最多 max_frames 帧 float32 交错 PCM。
 * @return >=0：实际帧数（每声道）；0 = EOF（正常文件尾）；
 *         <0：错误——-1 参数错误，其余为负 ZkStatus 状态码
 *             （如 -3=损坏 / -4=解码失败 / -8=IO 错误），调用方应报错，
 *             不得把 <0 当 EOF 静默截断。
 *         out_channels 输出本帧实际声道数（任何返回值下均有效）。
 */
int native_decoder_read(NativeDecoder *d, float *out, int max_frames,
                        int *out_channels);

/**
 * 跳转到指定毫秒位置（最近可用帧边界）。
 * @return 0 成功，非 0 失败
 */
int native_decoder_seek_ms(NativeDecoder *d, int64_t ms);

/** 获取源音频流参数 */
int native_decoder_sample_rate(const NativeDecoder *d);
int native_decoder_channels(const NativeDecoder *d);
int64_t native_decoder_duration_us(const NativeDecoder *d);
const char *native_decoder_codec_name(const NativeDecoder *d);

/** 基准/诊断：是否走常驻池 stream seam（1 = 是）；非流式直连为 0。 */
int native_decoder_is_stream(const NativeDecoder *d);

/** 基准/诊断：本流式会话已提交的池任务数（open+prime 合并 = 1；直连路径 0）。 */
long long native_decoder_task_count(const NativeDecoder *d);

/** 基准/诊断：native_decoder_read 调用次数（管线拉块次数）。 */
long long native_decoder_read_count(const NativeDecoder *d);

/** 当前解码位置（毫秒，内核值；未做 seek 前导裁剪修正）。无内核/无效时返回 0。 */
int64_t native_decoder_position_ms(const NativeDecoder *d);

/**
 * 当前解码位置（**样本**，自文件开头计；seek 后为首个待输出样本号）。
 * 返回 -1 = 该格式未提供样本级位置。用于诊断/测试；normal read 路径已在
 * [native_decoder_seek_ms] 后自动裁剪前导样本，调用方通常无需自行处理。
 */
int64_t native_decoder_position_samples(NativeDecoder *d);

/** 关闭并释放（d 为 NULL 时为空操作） */
void native_decoder_close(NativeDecoder *d);

/**
 * 中断解码：仅对 [native_decoder_open_url] 打开的原生 HTTP(S) 源有效——置位
 * 中断标志并尽力 shutdown 底层连接以解除阻塞读（供 stop/SIGTERM 路径调用）；
 * 其它源为空操作。线程安全：可与解码线程并发调用。
 */
void native_decoder_abort(NativeDecoder *d);

/* ── 常驻内核池接入（S1，opt-in：mediaengine_lib 引擎线程在
 *   engine_mode==EraAudio 且 getenv("ARCHOERA_ERA_POOL") 时调用；池启用后
 *   native_decoder_open 改走 zk_engine_open 流式 seam，否则沿用 zk_decoder_*）── */

/**
 * 启动常驻内核池（zk_engine_init；幂等：已启用直接返回 0）。
 * @return 0 成功；-1 失败（调用方继续旧路径——g_pool 保持 NULL）。
 */
NATIVE_DECODER_API int native_decoder_pool_begin(int min_workers, int max_workers, int cap_tasks);

/** 停机并释放常驻内核池（zk_engine_shutdown + 置空；未启用时空操作）。
 *  兼容既有语义 = 不允许温存（等价 [native_decoder_pool_end_ex](0)）。
 *  调用方须保证池上已无打开会话（open 的流经 native_decoder_close 已关闭）。 */
NATIVE_DECODER_API void native_decoder_pool_end(void);

/**
 * M7 试验 A：释放一路业务引用（对应一次 pool_begin）。
 * 最后一路业务引用归还时：若 allow_warm!=0、温存超时>0、无临时借用且内核
 * [zk_engine_wait_idle_retainable] 等待尾部簿记收敛并确认池健康，则保留池并设置 idle deadline；
 * 否则沿用原行为立即停池（仍有临时借用时只标过期待借用归还后摘除）。
 * 失败/取消路径应传 allow_warm=0（不得延长驻留）。
 */
NATIVE_DECODER_API int native_decoder_pool_end_ex(int allow_warm);

/** 测试访问器：池句柄是否仍存在（g_pool 非 NULL；过期待收尾的借用期间仍为 1）。
 *  查询不建池、不续期、不触发池创建。 */
NATIVE_DECODER_API int native_decoder_pool_active(void);

/**
 * M7：运行时配置空闲温存超时（毫秒；<=0 禁用，默认 0 = 关闭，行为与既往一致）。
 * setter 优先并覆盖 ARCHOERA_ERA_WARM_MS（后者仅在首次 begin 读取一次）。
 * 若当前处于空闲温存（state==2）且 ms<=0：立即撤销资格，无临时借用则锁外停机。
 * @return 0 成功。
 */
NATIVE_DECODER_API int native_decoder_pool_set_warm_ms(int ms);

/**
 * M7：查询当前温存轮次（锁内快照）。
 * @param gen        当前池代际（无池时为 0）
 * @param epoch      温存轮次代际（每次武装/撤销/命中递增；无池时为 0）
 * @param deadline_ns 本轮 idle deadline（仅 state==2 时非零）
 * @param now_ns     同锁读取的 C 单调时钟（纳秒）
 * @param state      0=none 1=active（业务引用>0） 2=warm（空闲保留）
 *                   3=expired_pending（已过期待临时借用归还后停机）
 * @return 1 = 存在已武装的温存期限（state==2）；否则 0。查询不建池、不续期。
 */
NATIVE_DECODER_API int native_decoder_pool_warm_info(uint64_t *gen, uint64_t *epoch,
                                                     uint64_t *deadline_ns, uint64_t *now_ns,
                                                     int *state);

/**
 * M7：宿主定时器/测试/基准驱动的到期回收（不依赖下一次播放，也不新增常驻线程）。
 * 锁内复核池代际 gen、轮次 epoch、deadline 与当前时间；now>=deadline 视为过期。
 * now_ns==0 时用 C 单调时钟。
 * 身份不匹配（旧通知/已摘除/已取消/新一轮）→ 不改动并累计 stale，返回 0；
 * 未到期 → 返回 0 不计数；到期且有临时借用 → 标 state=3（不再开放），返回 0；
 * 到期且无借用 → 锁内摘除、锁外 zk_engine_shutdown，返回 1。
 */
NATIVE_DECODER_API int native_decoder_pool_reap_due(uint64_t gen, uint64_t epoch,
                                                    uint64_t deadline_ns, uint64_t now_ns);

/** M7 温存观测计数（仅累计次数/时长，不记录路径/音频）。 */
typedef struct NativeDecoderWarmStats {
    unsigned long long warm_hits;   /**< 截止前 begin 复用温存池的次数 */
    unsigned long long warm_misses; /**< 开启温存但未能复用（新建池）的次数 */
    unsigned long long reaps;       /**< 摘除并停机的次数（到期/禁用/借用归还） */
    unsigned long long stale;       /**< 迟到/不匹配的 reap_due 次数 */
    unsigned long long expired;     /**< 温存轮次到期或撤销的次数 */
    unsigned long long retained_ns; /**< 空闲保留累计时长（纳秒） */
} NativeDecoderWarmStats;

/** M7：读取温存观测计数（out 为空时空操作）。 */
NATIVE_DECODER_API void native_decoder_pool_warm_get_stats(NativeDecoderWarmStats *out);

/** 测试访问器：进程内累计走 stream seam 的 open 次数（池启用的 open 命中即 +1，
 *  一直累加不回落；供测试证明 gated 引擎路径确实执行、env 关闭时不增加）。 */
long long native_decoder_stream_opens(void);

/**
 * 接管命中/未命中统计（方向③ F5 监控；进程级单调递增）。
 * @param attempts    可空；native_decoder_open 的累计尝试次数
 * @param hits        可空；返回成功接管的次数（status == 0）
 * @param unsupported 可空；返回明确未接管的次数（status == ZK_UNSUPPORTED == 1）
 */
void native_decoder_stats(long long *attempts, long long *hits,
                          long long *unsupported);

#ifdef __cplusplus
}
#endif

#endif /* NATIVE_DECODER_H */
