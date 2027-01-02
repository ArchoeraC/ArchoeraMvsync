# 第三方音源移植报告（归档·摘要）

> 归档说明：具体项目名、仓库与实现细节从略；结论仅作历史参考。
> 状态：调研稿 v1 · 2026-09-14
> 范围：某 JS 插件集与某 Go 聚合下载器对 ArchoeraMvsync 在线音乐（第三方平台接入）的可移植性评估。
> 结论导向：**三端架构完全不同（主项目 = 纯 Dart 平台协议层 + FFI 原生模块、零侧车），两个项目都只能
> 「移植」——参考其协议与接口设计、在 Dart 侧重实现；不引入运行时、不整包移植**；且硬约束：
> 任何数据不得经过官方平台以外的第三方（见 §6）。

## 1. 结论速览

1. **架构不同 → 只能移植，不能引入**：某 JS 插件集是 Node/CommonJS 运行时且**未声明任何许可证**，
   命中「禁止非 FFI 大运行时」与「许可必须可溯」→ **不可复制代码**；某 Go 聚合下载器为 Go 程序
   （AGPL-3.0，许可兼容），但协议实现位于外部依赖（未随仓库分发），引入 Go 运行时同样被红线排除。
   主项目在线音乐是纯 Dart 直连（`app/lib/apis/` + `app/lib/services/<platform>/`），与两者进程/插件模型不兼容。
2. **真正的价值是「协议知识库 + 统一接口范式」**：两项目覆盖的平台/端点/签名算法补齐主项目
   仅 netease / kugou / qqmusic 三家的缺口；其 `Song`/`Provider` 模型是收敛「散落 switch」的参考。
3. **建议路线**：P0 收敛为纯 Dart `OnlineSource` 接口 + `OnlineSourceRegistry`（行为零回归）并给 `Track`
   增通用 `extra`；P1 用两项目补强现有 QM / 酷狗 / NT；P2 新增酷我 kuwo、咪咕 migu（性价比最高）；
   P3 Bilibili / 千千 / 5sing / Jamendo / JOOX / Apple（按需）；P4 本地签名 + 下载增强（解密/标签内嵌）。
4. **合规动作**：参考移植须在 PR 说明来源，并在模块 `THIRD-PARTY-LICENSES.md` 登记
   （插件集：无许可，仅作协议事实参考、不复制表达；Go 下载器/聚合库：AGPL-3.0）。
5. **请求去向审计**：两项目业务请求全部直达平台官方域名；唯一第三方是插件集源插件的**播放 URL
   聚合服务**（只收 `{source, songId, quality}`，无凭据）——主项目改用官方取流、**不移植该聚合层**。
6. **第三方网关实测**：对插件集各音源端点做无凭据探测，它们只是**官方 CDN 直链网关**（多数 302/返回
   官方 URL），且有卡密/限速/试听阉割/易失效问题，**无独立价值**，按硬约束一律不接入。
7. **按需加载**：平台变多后**不能启动即构造全部 facade**——注册表用「工厂懒构造 + 租约引用计数 +
   空闲 TTL 卸载 + 任务互斥」，并解除 `bootstrap` 全量实例化；`deferred as` 在桌面不可靠，不作方案。

## 2. 三项目总览

| 项 | ArchoeraMvsync | 某 JS 插件集 | 某 Go 聚合下载器 |
|---|---|---|---|
| 形态 / 语言 | Flutter 桌面播放器；Dart + C/C#/C++/Rust/Go FFI | 音源插件分发服务；Node.js | Go CLI + Web + 桌面壳 |
| 协议位置 | `app/lib/apis/` + `app/lib/services/` | 每个 `plugins/*.js` 自包含 | 外部依赖聚合库（本仓库只做编排） |
| 已接入平台 | netease / kugou / qqmusic（+ streaming） | wy/kg/kw/qq/mg/bilibili | 十一家（含 kuwo/migu/qianqian/5sing 等） |
| 许可 | AGPL-3.0-or-later | **无声明** | AGPL-3.0（聚合库同源） |
| 可用性 | — | 仅协议参考 | 仅协议/设计参考 |

## 3. 主项目现状（历史基线，2026-09）

- 每平台三层：协议/加密（`apis/<platform>/core/*`）、模块注册表（`apis/<platform>/modules/*`）、
  领域门面（`services/<platform>/*`，解析为 `Track`/`CoverItem`）；共享注入缝 `ApisRuntime`。
- 唯一已「接口化」的在线源范式是流媒体 `StreamingClient` + `StreamingServerType`，被指定为新源架构模板。
- **关键痛点**：没有 `OnlineSource` 接口，`Track.source` 的分发在播放解析、音质切换、歌词、红心、
  搜索页 tab/聚合、下载过滤、登录弹窗**共 7 类注册点**重复实现——新增平台的真实成本在此，不在协议本身。
- 可复用底座：`ApisRuntime`、`LruCache`、歌词匹配层（`LyricCandidate`/`pickBestCandidate`）、
  已有加密依赖（`pointycastle`/`crypto`）；gb18030 解码当时无依赖（酷我歌词需要）。

## 4. 两项目可移植点

**插件契约**（可直接映射为 Dart 接口）：`search` / `getMediaSource` / `getMusicInfo` / `getLyric` /
`getAlbumInfo` / `getArtistWorks` / `getMusicSheetInfo` / `getTopList*` / `getMusicComments` 等；
元数据 `platform/version/primaryKey/supportedQualities`；统一音质词表
`mgg,128k,192k,320k,flac,flac24bit,hires,atmos,atmos_plus,master,dolby`；分页契约——**分页是插件责任，
失败必须抛错而非截断**，`worksNum` 与 `musicList.length` 可不等。

**各平台移植参考**：QM（桌面签名 `zzcSign` + `ct=19` 全量音质）、NT（eapi 歌词、YRC→QRC、`trackIds`
本地缓存）、酷狗（全局收藏歌单、酷狗码、KRC）、酷我（`yeelion` XOR + 歌词 pako + **gb18030**）、
咪咕（MD5 签名、URL 策略解密、MRC TEA）、Bilibili（WBI、ticket HMAC、DASH 音频、字幕当歌词）。

**Go 侧接口蓝本**：`SongSearcher / SongParser / SongDownloader / LyricProvider / MusicProvider /
AlbumProvider / PlaylistProvider / QRLoginProvider …` 分能力拆接口；统一模型 `Song`
（含 `Extra map[string]string`）**没有独立 Album/Artist 实体**，源 ID 是复合的（酷狗 hash、QM songmid、
咪咕 `contentId|resourceType|formatType`、Bilibili `bvid|cid`），`Extra` 必须端到端保留。
独有能力：自动换源打分（名称 0.7 + 歌手 0.3、±10s/15% 时长校验、Range 可播性探测）、下载元数据内嵌、
扩展名魔数探测、并行 Range 流式下载（首块 32KB、后续 256KB、16 并发）。

## 5. 平台缺口与建议

| 平台 | 主项目（当时） | 建议 |
|---|---|---|
| NT / 酷狗 / QM | ✅ 已接入 | P1 补强 |
| **酷我 kuwo / 咪咕 migu** | ❌ | **P2 新增（首选）** |
| Bilibili / 千千 | ❌ | P3 |
| 5sing / Jamendo / JOOX / Apple | ❌ | P3（Apple 仅试听，价值低） |

能力缺口：歌词需补 MRC 与酷我 `<start,dur>`；歌单分页、专辑/歌手、榜单/推荐标签、自动换源（原实现仅
NT↔KG 弱匹配）需按 P1/P2 补齐。加密难度分级：低（酷狗/千千 MD5、酷我 XOR、QM `zzcSign`）、
中（NT weapi/eapi、咪咕策略解密、Bilibili WBI、QM QRC 3DES）、高（酷狗设备注册、QMC/BKC、NCM）、
特殊（酷我歌词 gb18030 需新增依赖或内嵌码表）。主项目已具备 xeapi/TripleDES/RSA/KRC，故新增源在能力范围内。

## 6. 零第三方硬约束（本次确认）

**任何数据（cookie/token、歌曲 id、搜索词、播放与歌词请求）都不得经过官方平台以外的第三方**——
解析、取流、歌词、歌单、登录、评论只与官方域名通信；任何聚合网关 / 签名服务 / 代理都不得进入请求链路。

| 平台 | 官方取流路径 | 禁止的第三方 |
|---|---|---|
| 酷我 | `m.kuwo.cn` / `mobi.kuwo.cn/mobi.s?type=convert_url_with_sign` | 各类音源网关 |
| 咪咕 | `app.pd.nf.migu.cn/…/listenSong.do`（302 Location 为真链） | 无 |
| Bilibili | `api.bilibili.com/x/player/playurl`（DASH） | 无 |
| 千千 / 5sing / Jamendo / JOOX / Apple | 各自官方域名（Apple 仅试听） | 无 |

现状：NT/酷狗为完整官方直连，QM 已官方直连待补强，其余缺失解析能力需全部走官方新增。
落地验收：新增平台的出站域名白名单只含官方域名（可在 `app/test/` 注入式 transport 中断言）。
**第三方网关实测结论**：其参数映射可作官方取流的对照参考，但**一律不接入**（含「失效兜底」），
也不移植其分发/订阅体系；隐私上无新增风险（请求不含凭据）。
该插件集「源插件」的播放 URL 委托第三方、`share.duanx.cn` 字段均不移植，只取其官方协议部分。

## 7. 目标架构（纯 Dart）

- 新建 `app/lib/services/online/`：`OnlineSource` 接口（`id` / `displayName` / `capabilities` /
  `searchSongs|Albums|Artists|Playlists` / `resolvePlayUrl` / `getLyric` / `getPlaylist|Album|Artist` /
  可选 `login|logout`）+ `OnlineSourceRegistry`（`sourceOf(id)` / `all` / `aggregatable`）；
  所有现有 switch 改为 `registry.sourceOf(track.source)!`。
- `Track` 改造：保留 `KugouTrackInfo`/`QqMusicTrackInfo` 零回归，**新增通用 `extra`**（对齐 Go 侧
  `Song.Extra`），新源统一走 `extra`；`Track.source` 维持开放字符串，由 registry 兜底「暂不支持」。
- 生命周期（P0 必做）：注册表存**工厂**而非实例，首次使用才构造；`acquire/release` 租约引用计数
  （reason ∈ searchTab/currentTrack/lyric/download/fallback/likeSync）；计数归零后空闲 TTL（如 5 分钟）
  卸载——关 `HttpClient(force: true)`、取消定时器、清该源缓存，**不删 vault 会话**；任务互斥（有在途请求/
  下载/播放不释放）；释放后误用抛 `StateError`；每源缓存预算独立，播放内容缓存不随源卸载。
  原则与 `module-on-demand-load-plan.md`（管原生 FFI 模块 dlopen 生命周期）一致，可共用 `ResourceRegistry`。
  Riverpod 的 per-source `autoDispose` 在播放/歌词期间必须 `keepAlive`。

## 8. 落地状态（2026-09-14 收口）

- **P1 QM ✅**：`zzcSign` + `musics.fcg` 桌面签名搜索（`DoSearchForQQMusicDesktop`、`ct=19`、四类
  `search_type` 0/1/2/3 统一），移动搜索已移除；评论接入（读 hot/new，需登录，仅读不发）；
  仍待补专辑分页与榜单增强。
- **P4 部分 ✅**：QM 下载接入（无自研解析 → Dart 播放管线回退注入 URL）；自研 NCM / QMC 解密容器
  （含 `QTag`/legacy/`musicex` footer、`deriveKey(V2)`、Static/Map/RC4 密码），已接入下载器；
  新版 PC 缓存 `musicex` 不含密钥（需客户端本地 key 库），本项目只做算法、不内置密钥。
- **仍待办**：酷狗全局歌单/酷狗码、NT eapi 歌词与 `trackIds` 缓存、自动换源升级、酷我/咪咕/Bilibili
  等新源、扩展名魔数探测、Range 并行下载、标签内嵌。

## 9. 合规红线与风险

| 约束 | 对移植的影响 |
|---|---|
| 禁止非 FFI 大运行时（Node/Go/Python/JVM） | 两项目都不可运行，只能参考 |
| 纯 Dart 平台协议层 | 协议必须纯 Dart 重实现，不起子进程 |
| 不得整包引入「预制菜」 | 参考移植 + 来源可溯 + 逐项登记 |
| 许可白名单 + 登记义务 | Go 侧可登记为参考；插件集无许可，只能参考协议事实 |
| 零第三方数据流、用户数据仅存本地 | 不接聚合网关；不引入外部上报/遥测/强制联网 |
| 禁付费解锁/会员墙 | 只做正常登录态音质 |

风险与缓解：平台风控变化 → 协议隔离在 `apis/<platform>/core` 可单点更新 + 退避；加密复杂度 →
先低/中难度源，高风险项后置并有单测对照；参考来源不可信（聚合库未随仓库分发）→ 移植前拉源码逐项核对；
重构回归 → 复用注入式单测 + 手动回归清单。
