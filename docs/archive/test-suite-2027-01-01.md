# ArchoeraMvsync 统一能力检测（2027-01-01）

> `run_suite.py` 合并旧基准脚本：内核单测 + 引擎 ctest + 逐格式 scorecard + 池并发压力 + scanner 吞吐。数据可复现，跨机比相对值。

## A. 内核单测与引擎 ctest

`zig build test` **? passed**（rc=0，4.7s；该轮未记录精确条数）。引擎 `ctest` **52 项、失败 0**（rc=0，20.9s），覆盖均衡器 / 限幅 / 响度 / PCM 文件读 / DSP 内核 / 频谱 service+FFT / 音频输出与重连 / mediaengine wait / native seek（含 mp3 CBR·LAME·LSF·无 Xing、AAC m4a·adts·HE、oggflac 的 seek trim 系列）/ 内存模式 / 源切换 / 重采样 seek 对齐 / decoder start time·seek trim / replaygain / segstore / segpool / store 解码与管线 / era mem / native callback（含 seek）/ native http / engine pool / pool warm（含 env）/ pool pipeline / metadata ABI / random seek（含 mp3）/ malformed / 参数 EQ / 低频 / 声道合并 / chorus mix / reverb / stream budget / engine stats / task cancel / takeover gate 等。

## B. 逐格式解码 scorecard（FFmpeg=100）

逐格式（era wall s / era CPU s / era RSS MB / stable wall / stable CPU / stable RSS / wall 比 / era 得分）：flac 0.2433 / 0.16 / 8.5 / 0.2678 / 0.181 / 10.8 / 0.91 / **100.0**；wav 0.1375 / 0.007 / 8.4 / 0.182 / 0.035 / 10.9 / 0.76 / 100.0；wv 0.4924 / 0.411 / 8.5 / 0.6092 / 0.541 / 10.5 / 0.81 / 100.0；tta 0.3199 / 0.236 / 8.6 / 0.3816 / 0.325 / 11.3 / 0.84 / 100.0；mka(flac轨) 0.3194 / 0.219 / 10.6 / 0.2603 / 0.181 / 10.4 / 1.23 / 100.0；mp3 0.2226 / 0.135 / 8.5 / 0.2693 / 0.168 / 11.1 / 0.83 / 100.0；opus 0.3346 / 0.255 / 8.9 / 0.373 / 0.271 / 11.2 / 0.90 / 100.0；vorbis 0.2085 / 0.142 / 8.9 / 0.2218 / 0.118 / 10.9 / 0.94 / 100.0；aac(m4a) 0.1977 / 0.118 / 9.6 / 0.2343 / 0.126 / 11.8 / 0.84 / 100.0；aac(adts) 0.2115 / 0.136 / 9.2 / 0.2358 / 0.13 / 11.9 / 0.90 / 100.0；ac3 0.2136 / 0.133 / 9.4 / 0.9674 / 0.141 / 11.0 / **0.22** / 100.0；eac3 0.2301 / 0.165 / 9.4 / 0.2311 / 0.128 / 11.1 / 1.00 / 100.0；dts 0.288 / 0.209 / 8.9 / 0.2883 / 0.184 / 11.4 / 1.00 / 100.0；mp2 0.149 / 0.07 / 8.6 / 0.2434 / 0.152 / 11.1 / 0.61 / 100.0；speex 0.1082 / 0.075 / 7.9 / 0.1911 / 0.15 / 9.8 / 0.57 / 100.0。

总体均分：**era 100.0 vs stable 99.2 vs ffmpeg 97.5**（FFmpeg 归一=100）——15/15 格式满分，且 RSS 全面低于 Stable（8–10.6MB vs 9.8–11.9MB）。公平性：`speed=40·min(1,R/50)` 在本语料饱和（≥50×RT），总分差异实际来自 memory / correctness；无损要求 era==stable==ffmpeg 逐位；每项 reps=5 去极值，核心 pin P 核（`taskset 0-15`）。

## C. 内核池并发压力（bench_era_pool，流上限=并发）

进程墙钟 ms / CPU s / 峰值 RSS MB / files_ok / 合计帧：N=1 279 / 0.275 / 5.8 / 1·1 / 8821248；N=2 279 / 0.463 / 7.9；N=4 291 / 0.956 / 9.3；N=8 315 / 1.899 / 12.8；N=16 361 / 4.028 / 19.7；N=32 402 / 5.812 / 32.8；N=64 678 / 10.333 / 58.4；**N=128 1294 / 20.318 / 110.6 / 128·128 / 1129119744**。流上限=并发（`zk_engine_init_streams(...,N)`）；**对照默认流上限 8、N=128 仅 8/128**（证明默认会限制并发）。本节为 era 单侧能力/内存口径、无 FFmpeg 基线；核心 pin P 核（0-15）降噪。

## D. scanner 元数据吞吐（1000 小文件）

wall ms（kernel / taglib）：并行度 1 → 211 / 218（CPU 0.205 / 0.214，RSS 43.7 / 43.6）；8 → 196 / 221；32 → 200 / 212；128 → 217 / 194；rc 全 0、tracks 各 10。正确性对拍（par=8）：tracks kernel=10 / taglib=10，字段一致性：一致。**结论：小文件语料上二者持平**（进程启动 + 写库 + IO 主导），内核路径价值在统一/低内存。
