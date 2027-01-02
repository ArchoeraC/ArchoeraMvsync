# ArchoeraMvsync 架构规划
> **核心原则：Flutter 承载 UI 与业务层，后端与原生工具链整体自行编写。** 现状 = Flutter UI + **纯 Dart 业务层（平台 API 纯 Dart 直连）+ 多语言原生
> 工具链 FFI 直连**（C 引擎 / C# 扫描 / C++ 刮削 / Go Songloft 客户端均进程内 FFI），子进程仅余 `archoera-vault` 凭据保险库，**无 Node 进程、无本地监听端口**（Node 侧车方案 2026-09-06 整体砍掉，仅存档于 git 历史）。
>
> **引擎路线与播放输出（2026-08-16 / 2026-09-08）**：音频主引擎 = **FFmpeg 默认主 + Zig 内核逐格式渐进替换 + C 壳保留
> （FFI/CLI）**（`docs/audio-kernel-zig.md`），Dart/FFI 契约不变、行为零回归；桌面默认 **内存播放（不落盘）模式**，独立于
> Stable/EraAudio 与 SongCache——PCM 驻留进程内块列表，频谱由引擎线程直读并 50ms 事件推送。本文 §5/§9/§10.1 的「PCM 落盘
> `stream.wav` + miniaudio 自播」仅描述**文件模式**（设置关 / env `ARCHOERA_ENGINE_FILE_MODE=1`）。
>
> **代码归属（2026-08-09）**：所引用的原生代码均由本仓库作者自行编写，不在任何上游主仓库内。**平台能力（2026-09-08）**：防休眠 / 媒体会话与蓝牙耳机控制 / 窗口等能力走**能力接口 + 每平台实现**（现行 `apl_*` 桥接见 `docs/platform-native-bridge.md`）。

## 1. 项目定位
| 项 | 说明 |
|---|---|
| 名称 | ArchoeraMvsync |
| 形态 | Flutter 桌面音乐播放器（Windows / macOS / Linux），**桌面为主** |
| 架构 | Flutter UI + **纯 Dart 业务层（平台 API 纯 Dart 直连）** + 多语言原生工具链（**FFI 直连**）；原 Node 侧车方案已废弃（§4） |
| 代码归属 | 全部自行编写（含所引用的服务端代码），不在任何上游主仓库内 |
| 开源 | `AGPL-3.0-or-later`（含后续版本弹性条款），仓库根 LICENSE |
| 第三方依赖 | KuGouMusicApi（MIT）、NeteaseCloudMusicApi 相关实现（MIT）、TagLibSharp、FFmpeg 等——保留第三方声明 |

**「让不同架构发挥最大效能」的分工**

| 架构 | 承担 |
|---|---|
| Flutter / Dart | UI、动画、歌词渲染、状态管理、窗口；**媒体渲染驱动**（FFI 直连引擎库，50ms 轮询 pollEvent；渲染由引擎内 miniaudio 承担）；平台 API / 数据层 / 配置（纯 Dart） |
| C | **统一音频引擎（主引擎）**：解码 + EQ/响度/限幅/FFT/变速变调 + PCM 输出 + miniaudio 自播（`archoera-audio-engine`） |
| C# | 音乐库扫描（TagLibSharp，`archoera-scanner`）；**C++** 元数据刮削（多源并发，`archoera-scraper`） |
| Rust | `tempo-rs`（变速变调静态库，C 引擎内置）、媒体控制/任务栏歌词（napi，Phase 3）；**Go** Songloft 客户端协议层（c-shared FFI） |

> 桌面端与 Web 端共用**同一条 C 引擎管线**（`archoera-audio-engine`），DSP 全在引擎内完成；桌面端 FFI 直连 `libarchoera_mediaengine`；Rust `native/audio-engine`（napi 直出）**不引入**本仓库。

**核心处理逻辑技术选型原则**：原生优先（平台协议/数据层纯 Dart，重型处理 FFI 直连）；CPU 密集（加密、格式转换、批量处理）、大缓冲流式转发、
常驻大对象缓存经 **FFI** 下沉，且须 `profile（内存基线 / CPU 热点）→ 命中阈值 → 只下沉该模块 → 回归对比`。候选点：歌词/字幕解析标准化、CUE 分轨、
weapi/eapi 加解密、tag 编辑、loudness 分析（scanner 侧已有）。

## 2. 链路落地形态
| 链路 | 落地形态 |
|---|---|
| 在线平台 API / 歌词 | **纯 Dart 移植**（`app/lib/core/apis/`：netease / kugou / qqmusic / lyric，纯 Dart 直连） |
| 音乐库 / 扫描 / 刮削 | **原生模块 FFI 直连进程内**（C# / C++），直写 SQLite（§8） |
| 播放 | **C 引擎 FFI 直连**（§5） |
| 配置 / 会话 / 队列 / 缓存 | **Dart 本地**（`config/settings.json` 原子写 + vault 保险库（crypto / slots m1·m2a·m2b，m2b 本机级·较弱）+ drift/Hive） |
| Songloft 客户端 | **Go c-shared FFI 直连**（仅客户端协议；Subsonic/Jellyfin 客户端为纯 Dart） |

## 3. 进程模型
```
Flutter App（单进程）
  · UI 层（Dart）：主窗口 / 播放器歌词（动态岛·任务栏）
  · 业务层（Dart，Riverpod）：播放控制·歌词同步·队列/历史·主题
  · 桥接层（FFI 直连，库内）：libarchoera_mediaengine（C 引擎：转码 + miniaudio 自播）、archoera-scanner / scraper（原生模块）、
                              libarchoera_songloft（Go c-shared，Songloft 客户端）
子进程：仅 archoera-vault（凭据保险库，安全边界，§8）。原则：桌面端零 TCP 端口、无 Node 运行时。
```

## 4. Node 侧车方案（历史）
曾规划 fork `server/` 为 `sidecar/`（stdio JSON-RPC 复用 Hono 路由 + spawn 原生 CLI + Web 兼容 OGG 流），2026-09-06 因桥接与
Node 运行时（~30-60MB/平台）成本不划算整体砍掉，改为**纯 Dart 直连 + 原生 FFI**（§2/§3/§6）；设计仅存档于 git 历史。

## 5. 音频播放链路
> **决策：以 C 引擎 `archoera-audio-engine` 为统一主引擎**，EQ/响度/限幅/FFT/变速变调全在引擎内完成；桌面端 Flutter **FFI 直连**引擎库
> （`libarchoera_mediaengine`，库内线程转码 + miniaudio 自播，§5.1）。**频谱与引擎选择无关**：`EraSpectrumService` 挂在 MediaEngine 层，读
> `on_pcm_out` 产物（内存块 / `stream.pcm`）按**播放位置**取窗，不用 `libavfilter/showspectrum` 或 `av_fft`（`spectrum-analyzer.md` §3.1）。

### 5.1 链路总览（桌面端 FFI 直连引擎，2026-08-07 落地）
```
歌曲源（在线 URL / 本地文件 / 音乐库 trackId）
  → Dart `AudioEngineProcess` FFI 加载 libarchoera_mediaengine（EngineBindings，效果配置继承播放器状态）
  → 库内引擎线程：decode → resample → eq → loudness → limiter → tempo → fft（player 模式 skip_encoder=true，不做 Opus 编码）
  → PCM 落盘 stream.wav（会话目录，全速完整转码；内存模式除外）→ miniaudio 自播（src/player.c；EnginePlaying）
  → 事件：事件 FIFO（ready/status/done/playing/position/ended/error）→ Dart 50ms pollEvent 轮询 → EngineEvent
     （position 只留最新；set_event_interval 降频协商）
  → seek：miniaudio 即时 seek（不重启引擎、不重转码）
  → FFT：引擎 `EraSpectrumService` 按播放位置取窗 → VQT + AGC/γ/倾斜/峰值 → 50ms `fft` 事件（§10.1）
  → 停止：archoera_mediaengine_destroy（join 引擎线程 + 清会话目录）
```

### 5.2 媒体渲染端选择（Flutter 侧）
**首选 miniaudio 自播（`src/player.c`）**：引擎库内自播本地完整 WAV，seek/音量原生支持，无额外进程、无 libmpv 依赖（省三平台 20~50MB 体积）。已弃用备选：media_kit（libmpv，OGG/Opus/HTTP 流解码成熟但需带 20~50MB 运行库）；纯 Dart 解码（需自建音量/变速/同步）。

### 5.3 关键控制流（桌面端直连）
**Seek**：完整转码落盘后由 **miniaudio 即时 seek**——不重启引擎、不重转码、无毛刺
**EQ/音量/变速变调实时调整**：命令 FIFO（`archoera_mediaengine_command`，JSON 命令），`AudioEngineProcess.sendCommand` 直连
**FFT**：引擎侧 `EraSpectrumService` 按播放位置取窗 → VQT + 显示增强 → 50ms `fft` 事件 → UI 纯接收（§10.1）
**进度/状态**：事件 FIFO `pollEvent`（50ms 轮询，position 合并只留最新；`set_event_interval` 降频协商）
**切歌**：`archoera_mediaengine_destroy`（join 引擎线程）+ 新建引擎实例（库内，无进程切换）；预加载为 Phase 3 项

### 5.4 音质与带宽策略
| 场景 | 输出 | 说明 |
|---|---|---|
| 在线音源 | **raw PCM（float）落盘 stream.wav**，miniaudio 自播 | 跳过 Opus 编码（`skip_encoder=true`）；管线 DSP 完整保留，无有损重编码 |
| 本地文件 | 同上（同一条管线） | 与在线共用管线；无损直通播放 |

- **播放无损**：桌面端不重编码（PCM 直出 + miniaudio），无 Opus 二次有损；**曲库磁盘文件始终无损原样**（转码只作用于播放路径），
  FLAC 直通输出模式为可选（bit-perfect 场景），player 模式本身即 raw PCM 直通。**管线顺序**
  `decode → resample → eq → loudness → limiter → tempo → **fft** → encode（可选）`：FFT 在编码**之前**，与输出格式无关。
- **带宽**：外网带宽只消耗在**源下载**，转码输出即本地文件（零网络开销）；Opus 192kbps ≈ 24KB/s，音源 FLAC ~1Mbps 也仅占一半；
  播放与网络解耦，源下载抖动只影响转码完成时间。

### 5.5 播放控制语义（桌面端 FFI 直连）
```
load(track) → Dart FFI 创建引擎实例（EngineBindings.create，player 模式）→ 库内线程完整转码 → done（stream.wav 就绪）→ miniaudio 加载播放（EnginePlaying）
play / pause / stop / seek(sec)          （seek 走 miniaudio 即时 seek；pause 走 miniaudio）
setVolume / setFadeDuration              （miniaudio 侧音量；引擎 preamp 管余量）
setEqualizerEnabled / setEqualizerBands / setPreampGain   → 命令 FIFO set_eq
setNormalizationEnabled / setFftEnabled / getFftData(128)  → 命令 FIFO set_* + 本地 FFT（§10.1）
setSpeed / setPitch / setPitchSync       → 命令 FIFO set_tempo_*（重启生效）
事件：事件 FIFO pollEvent（50ms 轮询，position 只留最新；set_event_interval 降频协商）→ stateChanged / ended / sourceError / position / fftData / outputStalled
```
> 高频推送遵循「隐藏即静默」：频谱不可见时不推 FFT；歌词窗口隐藏时不推位置。

### 5.6 C 引擎 CLI 参数与设置映射（可执行清单）
**spawn 参数（`archoera-audio-engine` CLI，与 `--help` 一致；桌面端 FFI 直连改用 `EngineConfig`（`engine_bindings.dart`），本表对应 CLI 模式）**

| 参数 | 默认 | 说明 |
|---|---|---|
| `<source>` | — | 位置参数：在线 URL / 本地文件路径 |
| `-b --bitrate` / `-f --frame-size` / `-r --sample-rate` / `-c --channels` | 128000 / 20ms / 48000 / 2 | Opus 比特率（按 QualityLevel 映射）/ 帧时长 / 输出采样率（Opus 固定 48k）/ 声道数（5.1 源由 swr 下混；设 6 可输出 5.1） |
| `-o --offset` / `--keep-alive-ms <n>` | 0 / 0 | 跳过开头 ms（CUE/seek 用）/ 转码完成（EOF）后保持进程存活 n ms 等待迟到消费者 |
| `--eq <10,gains>` / `--preamp <dB>` / `--no-limiter` / `--limiter-threshold` | 关 / 0 / -1.0dB | 10 段 EQ 增益（dB，逗号分隔）/ 前级增益 / 限幅器开关 / 阈值 |
| `--normalization` / `--normalization-gain <dB>` | 关 / 0 | 响度归一化 / 预计算响度增益（可复用 scanner 分析值） |
| `--tempo` / `--tempo-speed` / `--tempo-pitch` / `--tempo-pitch-sync` | [0.5-2.0] / [-12..12] | 变速变调 |
| `--interactive` + `--control-fd 3` | 关 | 交互模式：fd3 写控制命令；控制事件经 `--control-uds`（或 fd3）输出 |
| `--stream-uds` / `--pcm-uds` / `--control-uds <path>` | — | OGG/Opus 流（引擎等消费者连上 15s 后才转码）/ float PCM 块 `[pos_ms\|samples\|channels] + float`（小端，4096 samples/帧；v2 频谱不走该路径）/ 控制事件 JSON 行（`control_send_line()` 优先 UDS，否则 fd3） |
| `--player-file <path>` | — | 播放模式：转码 PCM 落盘为 WAV 并由 miniaudio 自播（桌面 FFI 会话必用）；CLI 且 stderr 为 TTY 时自动显示动态进度条（`ARCHOERA_CLI_PROGRESS=0` 关闭，重定向/管道静默） |
| `--engine-mode <0\|1>` / stdout / stderr | 0 | 0=Stable（FFmpeg 默认）/ 1=EraAudio（自研内核优先，失败回退 FFmpeg）；无 UDS 时 OGG/Opus 走 stdout，stderr 日志 |

**QualityLevel → bitrate**：`hi-res` 256 / `lossless` 192 / `hq` 128 / `sq` 96 / `lq` 64 kbps。

**设置项 ↔ 引擎参数**：`PlaybackNotifier` 持有播放器状态、引擎 spawn/重启时继承——音质 songLevel→`--bitrate`；EQ 10 段 + 前级→`--eq`/`--preamp`
（运行时 `set_eq`）；音量→`set_volume`（主音量在 miniaudio 侧，preamp 管余量）；响度归一化→`--normalization` / `set_normalization`；限幅器→
`--limiter-threshold`（默认启用）/ `set_limiter`；频谱→`set_fft {enabled, peak_hold, agc, gamma, tilt}`（引擎侧频谱线程，CLI 无开关）；变速变调→
`--tempo --tempo-speed --tempo-pitch` / `set_tempo_speed` + `set_tempo_pitch`；seek→`-o --offset`（CLI）/ 桌面端 miniaudio 即时 seek（§5.3）。

## 6. 原生工具链（复用清单；现状：全部 FFI 直连进程内，无侧车 spawn）
| 二进制 | 语言 | 调用方 | 协议 |
|---|---|---|---|
| `archoera-scanner` | C#（TagLibSharp） | **Dart FFI 直连（进程内）** | FFI 结果/进度直返；SQLite 直写（§8） |
| `archoera-scraper` | C++（TagLib；AES/RSA/MD5/SHA1 与 HTTP 均走内嵌 Rust staticlib，不依赖系统 OpenSSL/libcurl） | **Dart FFI 直连（进程内）** | FFI 进度回调 + 结果直返 |
| `archoera-audio-engine` | C（FFmpeg + miniaudio） | **主引擎**（Dart FFI 库内加载） | FFI：`archoera_mediaengine_*`（库内线程转码 + miniaudio 自播 + pollEvent FIFO）；CLI 模式保留 stdout OGG + fd3/fd4 |
| `tempo-rs` | Rust（signalsmith-stretch） | 静态链接进 C 引擎 | C FFI（`HAS_TEMPO` 条件编译） |
| Go `songloft` | Go | **Dart FFI 直连（Go c-shared）** | Songloft 客户端协议与会话状态（仅标准库） |

**SQLite 写入规范**：见 §8——WAL + busy_timeout 并发访问（scanner 直写媒体库、Dart 本地层直写用户数据），以 WAL 读写隔离避免 `SQLITE_BUSY`。

## 7. 平台 API 接入
### 7.1 Netease（首期，已全量 Dart 移植，`app/lib/core/apis/netease/`）
- `core/`：weapi/eapi/linuxapi 加解密、request（国内 IP 池）、xeapi、device、cookie、option、ncbl、config、cache
- `modules/`：**全量 ~80 个**——登录（cellphone/QR/token/refresh/logout/status）、歌单（detail/tracks/create/delete/subscribe/update）、云盘（upload/check/nos/pub/import/lyric）、评论（hot/music）、FM、搜索（suggest/hot/multimatch/match）、歌词（lyric/lyric_new）、专辑/歌手、榜单、每日推荐、用户（account/detail/level/record/playlist/follows）等
- 会话 `callNetease(name, params)` 等价能力 + 会话缓存 + 登录态本地持久化（vault，§7.4/§8）；登录二维码 `login_qr_create/key/check` 轮询

### 7.2 KuGou（首期）
1. **接口基线**：以 KG 平台公开接口的实际行为为准；设备身份与稳定性经验见 [`docs/kugou-risk-control.md`](kugou-risk-control.md)。
2. **实现形态**：纯 Dart（`app/lib/services/kugou/` + `app/lib/apis/kugou/`），按需补齐搜索 / 歌词 / 登录 / 取流 / 榜单 / 歌单。
3. **参数版本**：完整版与 lite 概念版 token 不通用，在模块内封装隔离；KRC 歌词解析复用 `core/krc.ts` 语义（KRC → 标准时间轴）。

### 7.3 QM Music（后期）
- 纯 Dart 移植（`app/lib/core/apis/qqmusic/`，已落地）：TripleDES + RC4 + qrc 加密、match/search/lyric/leaderboard/hot_search/song_info/song_list

### 7.4 登录与会话管理
- **会话持久化**：登录成功后 cookie 由 Dart 本地层 + vault 持久化，重启不丢；**二维码登录（netease）**：`login_qr_create` → `login_qr_key` →
  `login_qr_check` 轮询 → 成功后 `login_status` 确认 + 会话回写。**多账号**：自用单账号起步，多平台切换在 Dart 本地层预留（KuGou / QM 对齐 netease）
- **登录态检测**：启动/播放前调 `login_status`，失效 → 播放 403/401 → `player:sourceError` → 提示重新登录；**登出** `logout` 清平台 cookie
  （Dart 本地层会话记录 + vault 内密文），**不涉及 `sessions` 表**（已废弃，§8）

### 7.5 Subsonic 认证与传输（SEC-32）
- **认证模式**：对自建 Subsonic 服务端**仅用 token 认证**——每次请求带 12 字符 hex 随机盐 `s` 与 `t = md5(密码 + 盐)`（`subsonic_client.dart :: _buildAuth`），
  **不发送明文密码**（`p=` 明文 / `enc:hex:` 仅为协议兼容，本客户端不用）。
- **传输**：地址由 `useHttps` 决定 `https://` / `http://`（`streaming_types.dart :: resolvedServerBaseUrl`）。填 `http://` 时令牌 / 搜索词 / 播放内容可被同网段
  嗅探，隐私政策（`privacy.md` §5.2）已披露；为兼容内网自建不强制拒绝，但文档/设置中警示。

## 8. 数据存储
双 SQLite 库（均 WAL + busy_timeout，多进程并发读写互不阻塞）：

| 数据 | 存储 | 归属 / 访问方 |
|---|---|---|
| 曲库 tracks（元数据 / 路径 / 时长 / 歌词 / 封面） | SQLite `database/library.db`（WAL） | C# scanner 直写；Dart（TracksDb）只读 |
| 平台会话 cookie | Dart 本地层（drift/Hive + vault） | 登录态本地持久化（侧车 `sessions` 表方案已废弃） |
| 配置 | `config/settings.json`（原子写 + 迁移） | Dart |
| 队列 / 播放历史 / UI 偏好 | Dart 本地（drift 或 Hive） | Flutter |
| 日志 | `logs/archoera.log`（单文件，硬上限 4 MiB，超限原地截断） | 全层统一（Dart/桥接/引擎/Rust/Zig）经 `app/native/log` 写穿；设置页可关落盘；格式与分级见 `docs/unified-logging.md` |

**拆分原则**：媒体库（高频读写、多进程共享、无敏感数据）与用户数据（低频、含用户社交数据）物理隔离——内置 Subsonic 服务端与
`database/user.db` 已于 2027-01 整体移除；`secret.key` 仍**保留**（vault 的 `file` 后端以同一文件名存放主密钥）；媒体库收敛为 scanner 直写、Dart 只读。

## 9. 通信协议（桌面端零 TCP 端口）
**原则**：桌面端**不暴露任何 TCP 端口**——引擎控制走 Dart↔引擎 FFI 符号面（命令/事件 FIFO，库内），媒体面为库内线程转码（内存块 / `stream.wav`）+ miniaudio 自播；业务 API 为纯 Dart 直连。

| 通道 | 内容 | 端口占用 |
|---|---|---|
| **业务 API** | 平台 API / 歌词 / 曲库 / 配置——纯 Dart 直连（§2） | **无** |
| **引擎控制：FFI 命令/事件 FIFO** | `archoera_mediaengine_command`（JSON 命令）+ `archoera_mediaengine_poll_event`（50ms 轮询事件 FIFO）——Dart FFI 直连（§5.1） | **无（库内）** |
| **引擎媒体：库内 PCM** | 库内线程转码 → 内存块 / 会话目录 `stream.wav` → miniaudio 自播 / FFT 按需读帧（§10.1） | **无（库内）** |
| 子进程 stdio | `archoera-vault` 凭据保险库（serve/init，安全边界） | 无 |

**安全**：会话目录置于临时私有目录（0700），库内 FIFO/文件不可从外部访问；转码与播放都在库内，无进程间媒体通道、无 EOF 问题。

> **MCP 控制服务（2026-10-07，可选，本节的显式例外）**：设置 →「MCP 接入」可显式开启**默认仅绑定回环 `127.0.0.1`** 的本地控制服务（MCP / REST /
> WebSocket，默认关闭、要求访问密钥；`dart:io` 事件循环驱动、无轮询），可手动开启「允许局域网访问」（绑 `0.0.0.0`，默认关、需确认且仍要密钥）。
> 不参与播放链路；详见 [mcp.md](mcp.md)。

## 10. Flutter 层设计
- **窗口**：Phase 1 单主窗口；动态岛/任务栏歌词走系统能力（**桌面歌词独立置顶窗已放弃**，不做多窗口）。**状态管理**：Riverpod；**路由**：go_router
- **i18n**：`flutter_localizations` + `intl`/`gen_l10n`（ARB 管道），首期 zh-CN / en-US；**主题**：亮/暗 + 封面动态取色
- **事件总线**：`EventBus`（StreamController 多路复用）承载引擎事件（`pollEvent` 转译的 `player:*`/扫描进度）与本地事件；UI 只依赖总线
- **核心页面**：搜索、歌单/榜单、播放页（滚动歌词 + 频谱）、队列、设置、登录（二维码）、音乐库（Phase 3）
- **歌词渲染**：自绘文本行，沿原项目时间轴插值/锚点算法；格式解析（LRC/YRC/KRC/QRC/TTML）在 Dart 侧完成
- **播放控制**：`PlaybackController`（Dart）封装 §5.2 语义；**桌面集成（Phase 3+）**：媒体键、托盘、全局快捷键、任务栏缩略图——经 `apl_*` 桥接

### 10.1 音频频谱（FFT 可视化）
> **v2（2026-11-04，破坏性更新，已落地）**：频率 40–16kHz、VQT 可变 Q、引擎侧 50ms 事件推送、前端纯接收。旧拉模式与 v1 分析器
> （`libfft.so` / `fft_bindings.dart` / `pcm_analyzer.dart` / CLI `--fft`）已**全部删除**，不留兼容层；纯 FFmpeg 构建改由 libavutil/tx
> 提供 FFT 后端（`ARCHOERA_SPECTRUM_ANALYZER=auto|zig|fft`）。算法细节、ABI 契约与验收见 [`spectrum-analyzer.md`](spectrum-analyzer.md)。

```
解码 / 播放位置
  ├─ 流式模式：最近 PCM 环形缓冲（App 默认）    ├─ 文件模式：stream.pcm（独立 FILE* + 增量索引）
  └─ 内存模式：进程内 PCM 块列表
        → EraSpectrumService（引擎独立线程，50ms）→ VQT（128 带复解调）+ AGC/γ/倾斜 + dB/软膝 + 峰值 + 频谱通量
        → {"type":"fft", ldata, rdata, lpeak, rpeak, beat, seq, ...}（8-bit 量化）
        → Dart PlaybackNotifier（只解析事件 → state.fft）→ SpectrumView（只做帧间插值/显示平滑/绘制）
```

- **生产者是引擎**：UI 不再拉 PCM、不调 FFI、不做 FFT；**取播放位置而非解码位置**（解码可快于实时）。**事件可丢**：消费端慢时丢旧帧，
  绝不反压音频线程；懒初始化、表跨曲目复用、独立频谱线程、零每帧分配。
- **v2.1 算法**：40Hz–16kHz、128 个对数带（约 14.5 band/oct）；VQT 每带独立复解调（最长窗 12288 样本，Q 上限 20.9）；窗口以播放位置
  为中心（`pos + max_window/2`）消除群延迟；Blackman 周期窗 + 窗和归一化，显示量程 `|X|/N × 0.28`（0dBFS 正弦约 0.82）；-60..0dB +
  底部软膝；AGC / `norm^γ` / 高频倾斜 / 峰值保持线由内核算（默认关闭）；节拍用对数谱通量 + 自适应中位阈值 + 100ms 冷却；立体声独立，
  多声道下混沿用 ITU-R BS.775。
- **前端显示**：帧间插值 `t = min((now - lastUpdate)/intervalMs, 1)`（`intervalMs` 由 `FftFrame.intervalMs` 50/300/1000ms 播种并按实测平滑），attack `0.4` /
  decay `0.88` 按帧时长归一化（60fps 基准）；绘制 128 带、mirror/split 双声道、bar ±1 邻居平滑、`spectrumBarWidth`（默认 4px）；配置映射 `enableSpectrum` /
  `spectrumBarWidth` / `spectrumDisplayMode`。
- **ABI 清理（2026-11-05，不留 A/B 回退）**：公开 `pcm_window` / `pcm_epoch` C ABI 已删除，引擎频谱线程与白盒测试走 `src/mediaengine_internal.h`
  （不导出、不承诺 ABI）；后端由 `src/spectrum_dsp.c` 编译期选择（有 Zig 内核 → VQT；纯 FFmpeg → `src/spectrum_fft.c` 的 libavutil/tx FFT）。

### 10.2 歌词流水线（获取 → 匹配 → 标准化 → 渲染）
**获取（纯 Dart 直连）**：`app/lib/core/apis/` 全量移植：netease（73 模块 + xeapi/ncbl）、qqmusic（含 QRC 3DES 解密）、kugou（含 KRC 解密）、
`lyric/` 匹配层（fingerprint/pickBestCandidate/ttml）。**多源回退由前端编排**：按 `lyricSourceOrder` + `lyricFormatOrder` + `smartPreferOnline`
逐源尝试，命中 `lyricMatchCache`（track 指纹）；缓存三层 `lyricMatchCache` / `lyricCache`（原始歌词）/ `lyricTtmlCache`（TTML overlay）。
**标准化（Dart 侧）**：解析全在 Dart，输出统一行数组 `{ time, text, translation, emphasis, interlude }`，**Flutter 零解析负担**。

**渲染（Flutter）**：原项目 `Lyrics/engine/`（AMLL：line-builder / word-builder / spring / line-animations / emphasize / interlude /
scroll-preroll / split-words）**Dart 全量移植** → Apple Music 风格逐字/逐词高亮、弹簧曲线、间奏处理。已实现时钟 vsync 插值、羽化渐变扫亮、
非激活行失焦/缩放景深、逐词上浮、长音强调辉光、间奏识别、背景人声行（[lyrics-amll-alignment.md](lyrics-amll-alignment.md)，AMLL 间奏三点
等待动画按产品要求移除）；平衡换行（2026-12-02，`lyrics_shared/lyrics_balance.dart`）与多声部对唱分栏（2026-12-20，Apple TTML 多 agent
模型 + SPlayer-Next 视觉规则：`ttm:agent` → `agentId`/`agentType`/`vocalSide` → 左右分栏 + group/齐唱居中 + 15%/8% 对侧缩进，
`lyrics_shared/lyrics_duet.dart`）已落地；**仍未移植：ruby**。翻译行双行模式可开关；无歌词回退显示「纯音乐 / 无歌词」。**歌词窗口
（Phase 3）**：独立窗口经引擎 position 事件（50ms `pollEvent`）同步（「隐藏即静默」）。

### 10.3 播放队列与播放模式
- **归属**：队列 / 播放历史 / UI 偏好 / 业务数据统一存 **Dart 本地**（drift 或 Hive，§8）；模型 `nextQueue` + `prevHistory` + 当前索引，`PlaybackController` 管理
- **播放模式**：`off` 顺序播放（播到队列末尾**自动暂停**并 toast「已播完」，不回绕）/ `list` 列表循环 / `one` 单曲循环，与独立随机开关 `shuffle` 正交；
  三态由循环按钮轮换（`repeatModeCycle`）。随机开启时**队列位置不变**，索引由 `ShuffleBag` 在整队列中随机跳转（一轮内不重复，播完再开新一轮）。
- **切歌流程**：next/prev → `load(track)` → 重建引擎实例（`archoera_mediaengine_destroy` 旧 + create 新，继承播放器状态，库内无进程切换）→ 完整转码 → miniaudio 播放
- **播放统计**：每曲播放完成写 Dart 本地统计；Last.fm scrobble 可选（Phase 3，复用 `apis/lastfm` 思路）

### 10.4 播放容错与降级
| 场景 | 检测 | 处置 |
|---|---|---|
| 源失效（404/403/超时） | 引擎错误 → 事件 FIFO `EngineError` | 可选**自动换源**：以该曲目在另一平台的搜索匹配结果重取 URL 重载（自用增强，可关） |
| VIP/受限音质 | 音源返回受限码/低 bitrate | 正常播放 + UI 显示「受限音质（如 128k）」来源标记，不自动跳转 |
| 网络抖动/断流 | miniaudio `outputStalled` + 引擎暂停输出 | 带宽降级（§5.4）；重试失败 → 暂停 + 提示 |
| 登录态过期 | 播放 403/401 | 提示重新登录（二维码），恢复后继续 |
| 歌词源缺失 | 多源全 miss | 显示「无歌词」，不影响播放 |

- 统一驱动：所有异常走 Dart 事件总线 `player:*`，Flutter 单一状态机消费

### 10.5 桥接层细节（Dart）
- **audio_engine_process**（引擎 FFI 直连）：Dart 加载 `libarchoera_mediaengine`（`EngineBindings.create`，player 模式）→ 库内线程转码；事件经线程安全 FIFO，
  Dart 50ms `pollEvent` 轮询 → `EngineEvent`（ready/status/done/playing/position/ended/error）；`done` Completer（转码完成）；`stop()` = 后台 isolate 内
  `archoera_mediaengine_destroy`（join 引擎线程）+ 删会话目录。
- **PCM 落盘**（媒体面，文件模式）：`skip_encoder=true`，管线 PCM 直写会话目录 `stream.wav`（`wavFilePath` = 会话目录）；**miniaudio 自播**
  （player.c，库内）：`EnginePlaying` / `EnginePosition`（50ms）/ `EnginePlayerEnded`（EOF），状态机 `idle → loading → playing → paused → ended/error`。
- **进程生命周期**：引擎线程在库内（无子进程）；App 退出 → `archoera_mediaengine_destroy`（join）；崩溃检测 → 提示 + 自动重启

### 10.6 桌面配置清单（Dart 本地 `config/settings.json`）
| 分组 | 配置项（示例） |
|---|---|
| 播放器 | 音量、淡入淡出、音质 songLevel（QualityLevel）、EQ 10 段 + preamp、响度归一化、限幅器、变速/变调默认 |
| 歌词 / 频谱 | 字号、对齐、翻译开关、滚动锚点；enableSpectrum、spectrumBarWidth、spectrumDisplayMode(mirror/split) |
| 界面 / 窗口 | 主题（亮/暗/跟随系统）、封面动态取色、语言；窗口大小/位置记忆、最小化到托盘、启动恢复播放 |
| 平台 | 各平台登录态、首选音质 |

Flutter 经 Dart 配置层直读写；schema 变更走本地迁移。

### 10.7 UI 适配（Web/Vue → Flutter）
> **设计基准已变更（2026-11-21）**：本节是 2026-08 的历史迁移记录，仅用于追溯实现沿革与行为映射。**本仓库内部新页面 / 改版的视觉规格
> 一律以 [ArchoeraMusic-UI skill](https://github.com/ArchoeraC/ArchoeraMusic-UI) 为准**（[ui-design-baseline.md](ui-design-baseline.md)），
> 内部设计不以本仓库现有 UI 源码、截图或历史 Web 版本反推；该内部流程约定不限制第三方依 AGPL-3.0-or-later 使用、复制、修改或分发本仓库现有 UI。

**结论**：信息架构与交互模型保留，组件全部用 Flutter 原生重写（S* 组件 → Material / 自绘 + `showDialog` + SnackBar 队列）；首期按自用子集
裁剪（Home / Search / 歌单 / FullPlayer / 队列），Phase 3 补 History / Daily / Cloud / Library / Artist；Onboarding（并入设置页）、Admin、
插件市场不做，Streaming 走 Dart 侧客户端。壳层 `ui/app_shell.dart` = Row[`SideBar` ｜ Column[`NavHeader`, 页面区]] + 底部 `PlayerBar`；
`SideBar` 240↔64 可折叠、对应 6 个 StatefulShellBranch；`NavHeader` = 返回 + 全局搜索（回车跳 `/search?q=`）+ 用户占位 + 主题循环
（light→dark→system）；`PlayerBar` 进度样式 `track`（顶部压缩条）或 `fill`（整条填充，高度少 22px）；`/player` 为顶层 GoRoute（盖住整个壳），
标题栏窗口控件 → 自研桥接 `apl_window_*`。视觉样式（背景/封面切换/频谱/页面转场/侧栏/主题来源/外观/布局）走「契约 + 注册表 + 独立模块」
（[style-registries.md](style-registries.md)）；渲染约束：`RepaintBoundary` 局部重绘 + `TextPainter` 绘制文本行，CSS transitions / ripple →
`AnimationController`，主题 → `ThemeData` + `ColorScheme.fromSeed`。

- **播放页开关 = 事件驱动状态机（2026-11-17）**：`app/player_route_controller.dart` 的 `PlayerRouteController`（进程级单例）是「开没开」的唯一
  来源；入口只发 `open/close/toggle`，`PlayerPage` 回报 `routeAttached/routeOpened/routeDismissed/routeDetached`，阶段
  `closed → opening → open → closing → closed`。**渲染/动效侧不变**：`PlayerPage` 仍在帧末把路由动画写入 `playerRouteAnimationProvider`
  （壳层 `ShellExpandTransition` / `OffstageWhenComplete`、顶栏搜索下拉消费）——该链路为**渲染专用**，合并进状态机会「整窗黑一帧」。
  push/pop 后做**有限次帧末核对**（非定时器）收敛并告警，封死「快捷键连按 → 卡在 closing → 再也打不开」；快捷键开关/导航类动作不响应系统
  自动重复（`ShortcutAction.repeats`）；debug 下阶段迁移打印 `[player-route] a → b（原因）`。
- **播放条让出相位（2026-11-19）**：`/player` 转场总时长 **470ms** = 播放条 120ms + 页面滑动 350ms；前段用 `Interval(kPlayerBarPhase, 1)` 把播放页
  钉在 `Offset(0, 1)`，只让播放条滑出（`app/player_bar_exit_transition.dart`），收起时反向读同一 Interval；底部让位由 `PlayerBarDockInset` 按真实
  可见性逐帧给出，高度由 `playerBarContentHeight` 按进度样式给出（细条 82px / 整条填充 60px）。

## 11. 目录结构
```
ArchoeraMvsync/
├── app/                        # Flutter 应用；lib/：main.dart、core/services/playback/（audio_engine_process、engine_bindings、fft_frame、
│                               #   playback_notifier、playback_state、playback_session）、core/state/（providers）、services/（PlaybackController /
│                               #   LyricSync / ApiService / Session / Storage）、features/（search / playlist / player / settings / login /
│                               #   library / lyric-window）、ui/（页面、组件、主题、i18n）；linux/ windows/ macos/ 平台壳；pubspec.yaml
├── audio-engine/               # C 音频引擎（src/ include/ CMakeLists.txt；产物 archoera-audio-engine、libarchoera_mediaengine.so）
├── native/                     # Rust：media-ctrl / taskbar-lyric（napi，Phase 3+）；tempo-rs 随 C 引擎仓库
├── tools/                      # 原生二进制三平台构建脚本、同步脚本
├── KuGouMusicApi/              # 上游克隆（保留第三方声明）
├── THIRD-PARTY-NOTICES.md      # 三方依赖声明（MIT/AGPL 合规）
└── docs/
```

## 12. 实施路线
| 阶段 | 内容 | 出口标准 |
|---|---|---|
| **Phase 0** 骨架 ✅ | Flutter 三端骨架 + C 引擎构建打通（2026-08-05） | App 可启动、引擎可用 |
| **Phase 1** Netease + 播放 ✅ | **桌面 FFI 直连引擎播放**（PCM 落盘 + miniaudio 自播 + 即时 seek + FFT，2026-08-07）；平台 API 纯 Dart 直连；搜索页、播放页（歌词 + 频谱）、二维码登录、队列 | 可登录、搜索、播放，歌词/频谱同步，任意 seek |
| **Phase 2** KuGou | kugou 模块（song_url/榜单/歌单）纯 Dart（`app/lib/core/apis/kugou/`）；Flutter 接入 KG 搜索播放 | 可搜索播放 KG 歌曲 |
| **Phase 3** 补全 | QM 接入；本地曲库（scanner + 音乐库页 + watcher）；本地播放走统一管线；媒体键/托盘（`apl_*` 桥接）（**桌面歌词独立窗已放弃**） | 核心功能达成规划子集 |
| **Phase 4** 优化 | 引擎进程内 seek、预加载/无缝切换；性能/内存基线；缓存与并发策略 | 播放体验优化，桌面集成完备 |

### 12.0 历史落地记录（简记）
- Phase 0/1（2026-08-05）：三端骨架 + C 引擎构建打通；曾以「spawn 侧车 + `/api/health`」、stdio JSON-RPC、chunked OGG 流 + libmpv/media_kit 验证与播放（均已废弃，
  经验：libmpv 需 `setlocale(LC_NUMERIC,"C")`）；2026-08-06 经「spawn + 三路 UDS + libmpv 播本地文件」过渡，2026-08-07 迁移为 **FFI 直连库内播放**（§5.1/§10.5）。

### 12.1 构建、打包与分发（自用）
- **原生二进制**：各模块 CMake / cargo / dotnet / go 构建（[user-build-from-source.md](user-build-from-source.md)；Windows 一站式 `app/core/build_windows.bat`）；
  **Flutter**：`flutter build linux/windows/macos`。**产物结构** `ArchoeraMvsync + resources/{bin/*, lib/*}`（原生依赖按平台裁剪；无 Node 运行时）；**分发**见 [packaging.md](packaging.md)。

### 12.2 测试策略
- **引擎**：`app/core/audio-engine/tests/`（test_fft 等）三平台构建冒烟；**Dart**：单元（api 客户端 / 队列模型 / 状态机）+ Widget（页面与歌词/频谱组件）。
- **集成冒烟**：App 启动 → 平台 API 直连（搜索/歌词）→ 桌面端 FFI 直连引擎（AUTOPLAY：库内转码 → miniaudio 播放 → pollEvent 事件）；**手动回归**：播放/seek/切歌/登录核心路径。

## 13. 风险与决策点
| 风险/决策 | 说明 | 对策 |
|---|---|---|
| C 引擎依赖 | 三平台需 FFmpeg 库（Windows 打包经 vcpkg）；**Zig 路线：FFmpeg 保持默认主引擎**（`-Duse-ffmpeg` 默认开），逐格式验收后接管 | Docker 构建链；`-Duse-ffmpeg=false` 纯 Zig 构建为可选裁剪 |
| Flutter 多窗口 / Web UI 重写 | 桌面歌词独立窗已放弃（不做多窗口）；38 个 S* 组件 + AMLL 歌词引擎 + 14 类设置页需 Dart 重写 | Phase 1 单窗口；信息架构复用 + 首期裁剪（§10.7） |
| 开源合规 | AGPL-3.0 + 三方依赖 | 各模块 `THIRD-PARTY-LICENSES.md` 维护 |
| 播放音质 / seek / 容错 | 桌面端不重编码（PCM 直出 + miniaudio 即时 seek），源失效可自动换源，受限音质正常播 + 来源标记 | 库文件保持无损（FLAC 直通可选 bit-perfect）；详见 §5.4 / §10.4 |

## 附：已确认决策记录
1. API 层承载：**纯 Dart 直连**（原 Node 侧车方案已砍掉，未保留代码）。
2. **音频主引擎：C `archoera-audio-engine`（统一转码管线）**——桌面端 FFI 直连；Rust `native/audio-engine` 不引入（2026-08-16 修订：FFmpeg 默认主 + Zig 内核渐进替换 + C 壳保留）。
3. KuGou 集成：**更新克隆 → 提取核心 → 纯 Dart 移植**。
4. 目标平台：**桌面为主**（Windows / macOS / Linux）；首期范围：**Netease + KuGou 在线音乐**。
5. 媒体渲染端：~~media_kit（libmpv）~~ → **miniaudio 自播（src/player.c）**。
6. SQLite 写入：**WAL + busy_timeout 并发模型**（§8；原「一律经 `/api/db/*` 代理」随侧车废弃）。
7. C 引擎待补能力：进程内 seek（Phase 3+）；player 模式默认 raw PCM 直通（`skip_encoder=true`），FLAC 直通输出模式可选（FFT 不受输出格式影响）。
8. 带宽策略：桌面端转码输出即本地文件（零网络开销），播放与网络解耦。
9. 队列 / 播放历史 / UI 偏好 / 业务数据单一事实源：**Dart 本地**（drift/Hive + vault）。
10. 歌词流水线：多源回退 + `lyricMatchCache` + TTML 标准化（含翻译，`lyricTtmlCache`），全在 Dart 侧；多源回退由**前端编排**（`lyricSourceOrder`/`lyricFormatOrder`/`smartPreferOnline`），各源直连。
11. 播放容错：源失效 → 可选自动换源；受限音质正常播 + 来源标记。
12. 桌面配置：Dart 本地 `config/settings.json`（原子写 + 本地迁移）。
13. UI 策略：信息架构/交互保留，组件 Flutter 原生重写；**AMLL 歌词引擎 Dart 移植**。
14. **核心处理逻辑必要时可用 C/C++**：性能瓶颈下沉原生（FFI），需 profile 证据驱动。
15. **桌面端零 TCP 端口（§9）**：媒体面由库内线程转码 + miniaudio 自播承载（无 loopback 媒体口、无 UDS）。
16. i18n 走 `flutter_localizations` + `intl`/`gen_l10n`（非自研）；`EventBus` 为应用层统一事件通道，UI 不直连传输层。
17. **桌面端 FFI 直连引擎**：Dart 加载 `libarchoera_mediaengine`，库内线程全速完整转码 → miniaudio 自播（`skip_encoder=true`），seek 走 miniaudio 即时 seek；事件 FIFO 50ms 轮询（position 只留最新，`set_event_interval` 降频协商）；FFT 自 2026-11-04 v2 起改为引擎 50ms 事件推送。
18. ~~sidecar 播放路径收窄~~（已随去侧车化整体废弃）。
19. **内存播放（不落盘，2026-09-08；S1 引擎 / S2 Dart 已实现，S3 基准收尾待办）**：默认开启、独立开关，与 Stable/EraAudio、SongCache 独立；解码 PCM 驻留进程内「全量块列表」（与 `stream.pcm` 文件块同构，达 cap 才滚动淘汰），频谱由引擎线程直读并 50ms 事件推送（不再用 `pcm_window`），不写 `stream.wav/.pcm`；无设备 + 内存模式 → error（不文件回退）；`cap` = auto（按可用内存均衡，**32 MiB 硬上限**，查询故障回落、append 后记账强制淘汰；另配 8 MiB 块缓冲复用池，`destroy` 时 `malloc_trim`）/ 自定义 / 无上限（须显式警告）。文件模式（设置关 / `ARCHOERA_ENGINE_FILE_MODE=1`）保留字节级现状。规格：`docs/audio-memory-playback.md`。
20. **MCP 控制服务（2026-10-07，可选）**：默认关闭；开启后默认仅绑定 `127.0.0.1`（非特权端口），可手动开「允许局域网访问」绑 `0.0.0.0`（默认关、需确认 + 仍要密钥）。以 MCP Streamable HTTP / REST / WebSocket（JSON-RPC 2.0 / HTTP+JSON）暴露播放/队列/搜索/曲库/偏好只读/外观/收藏/历史/歌词能力；默认要求访问密钥、能力组默认全关。纯 Dart（`dart:io`，无轮询），不参与播放链路，是「零 TCP 端口」的显式可选例外。详见 `docs/mcp.md`。
21. **图片背景可读性下限（2026-11-09）**：图片外观强制暗色主题后正文恒为 `#ECECEC`，用户遮罩（0.3~0.9）在亮图上仍可能不可读 → 选图/启动时把图片解码成 32×32、取不透明像素相对亮度的 **90 分位**，反解出让正文达 4.5:1 的最小黑色遮罩，作为滑块**下限**（封顶 0.75）；生效值 = max(用户值, 下限)，`appearance.backgroundDim` 仍存用户意图；下限缓存 `appearance.backgroundLuminance` 保证重启首帧正确并后台重采样；widget 测试环境跳过采样。
22. **渲染帧数上限（2026-11-09）**：设置「性能 / 渲染」新增 30~165 FPS 全局上限（默认 60；>60 转黄、>100 转红），经 `PowerSavingFrameBinding.scheduleFrame` 合并帧请求实现（Flutter 无公开帧率 API）：目标帧率不低于显示器刷新率时不节流，否则按 `1/fps` 提前 4% 合并；与节能档位取更严格者（失焦/熄屏 1 FPS，最小化停帧）；它只是上限。
23. **UI 设计基准单一来源（2026-11-21）**：本仓库内部新界面以 [`ArchoeraC/ArchoeraMusic-UI`](https://github.com/ArchoeraC/ArchoeraMusic-UI)（skill `archoera-music-ui`）为唯一原型，不以本仓库应用代码 / 现有 UI 源码 / 截图或 §10.7 历史 Web/Vue 版本反推规格；该约定仅约束仓库内部设计流程，不限制第三方依 AGPL-3.0-or-later 使用、复制、修改或分发本仓库 UI 实现、样式与截图。落地用 Flutter 原生实现，复制 skill 文本/代码/资源按 MIT 保留声明。许可：skill 现行 MIT、早期 AGPL-3.0-or-later，可与本仓库 AGPL-3.0-or-later 自由组合；反向把本仓库 AGPL 源码放进 MIT 仓库不改变其许可。细则见 `docs/ui-design-baseline.md`。
