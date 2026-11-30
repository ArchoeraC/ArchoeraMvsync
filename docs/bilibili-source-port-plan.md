# Bilibili 音源增强：与既有音源设计的对齐结论

> 状态：**计划稿（2026-11-29，第二版）**。
>
> **落地进度（2026-11-29）**：P0-1（WBI key `GenWebTicket` 兜底，Dart + Rust 下载器）
> 与 P0-2（BL 直链过期恢复）已实现并通过 `dart analyze lib`、`flutter test`、
> `cargo test --manifest-path app/core/downloader/Cargo.toml`。P0-3（匿名 `buvid`）
> 仍待评审。收藏能力拆分（`supportsLiked/supportsFavorites` +
> `FavoritesOnlyCollectionPlatform`）与 BL 收藏适配器（仅收藏夹）已落地。
>
> **落地进度（2026-11-30）**：P1 评论写（发表 / 楼中楼回复 / 点赞 / 删除）已接入，
> 见 §4「P1 评论写」。
>
> 参照仓库：`/home/betastudio2/文档/SPlayer-Next/NeriPlayer-Desktop`
> （`cwuom/NeriPlayer-Desktop` @ `47e0310`，**GPL-3.0**；只借鉴协议事实，
> 独立 Dart 实现，未复制源码）。
>
> **第二版结论**：BL 是「视频音频源」，不是完整音乐平台。资料库（发现/收藏/历史）、
> 歌词源、评论写、MP4 回退在**历史提交里就是有意去掉的**，不因参照仓库而重新引入。
> 只保留与既有音源设计一致、且不改变 BL 定位的可靠性增强。
>
> **后续方向（2026-11-29 维护者确认）**：
> - 评论：**可按需接入**（不再视为永久边界）；
> - 收藏：若做，**只接「收藏」页作为 BL 资料库，不接「我喜欢」**——需要给
>   `CollectionPlatform` 增加「仅收藏」能力位，并让 `sourceSupportsLike` 不把 BL
>   当作红心源；本版不实现。

## 1. 既有音源设计基线（NT / KG / QM）

先看其它音源是**怎么设计**的，再判断 BL 缺什么是「没做完」还是「故意不做」。

| 设计点 | NT / KG / QM 的做法 | 对应实现 |
|---|---|---|
| 能力显式化 | 一切差异收敛为 `SourcePlatform` 能力位；UI 不写平台分支 | `services/source/source_platform.dart` 头注释 |
| 收藏/我喜欢 | 实现 `CollectionPlatform` 并注册 | `widgets/dialogs/collection_platform.dart` |
| 评论 | 实现 `CommentPlatform`，写能力用 `supportsSend/Reply/Delete` 单独声明 | `comment_platform.dart:44` |
| 歌词 | 每个源实现专属 `LyricSource`；引擎按「本平台 → 用户来源顺序」回退 | `services/lyrics/engine/lyrics_engine.dart:31` |
| 发现/详情 | 专辑 / 歌手 / 歌单搜索 + 详情弹窗 | `openCover` / `searchAlbums` 等 |
| 风控 | 稳定设备身份、退避、限流；**不伪造验证材料**，验证交官方客户端 | `docs/kugou-risk-control.md`、`docs/qqmusic-risk-control.md` |
| 播放容错 | 运行期直链过期 → 原曲重解析续播；失败 → 跨源自动换源（可关） | `urlExpiryRecoverable`、`autoFallback` |
| 音质 | 按实际可用档位裁剪（KG hash / QM 文件大小）；异步源用 `maxQualityProvider` | `source_platform.dart:281` |

也就是说：一个「完整音乐源」在该设计里应具备全部上述能力；**BL 只实现其中一部分，
是定位差异，不是未完成**。

## 2. Bilibili 的既定定位与边界（有意为之，附证据）

| 边界 | 证据 |
|---|---|
| **资料库（发现 / 收藏 / 历史）已整体移除；收藏页按 P1 恢复** | commit `4d1b0a93`「refactor(bilibili): … 整个移除资料库功能」删除页面、路由、`discovery.dart`、`library.dart`、11 个 l10n 键；后续维护者确认「只接收藏页、不接我喜欢」，见 §4「P1 收藏页」 |
| 收藏只有「收藏夹」，不参与红心 | `source_platform.dart` BL `collections => collectionPlatform(source)`（`_BilibiliCollection extends FavoritesOnlyCollectionPlatform`）；`supportsLiked == false`，`sourceSupportsLike` / `LikeController` 按能力位跳过 BL |
| 不参与聚合搜索 | `source_platform.dart:1147` 注释：视频搜索混入歌曲聚合会污染结果，只在显式选择时用 |
| 无封面搜索（专辑/歌手/歌单） | `supportsCoverSearch => false` |
| 评论**读写**（2026-11-30 起） | 读：主楼 `/x/v2/reply/wbi/main`（公开免登录）+ 楼中楼 `/x/v2/reply/reply`；写：`modules/reply_write.dart`，要求 `SESSDATA` + `bili_jct`；适配器已覆写 `supportsSend/Reply/Delete/Like` 与楼内回复分页（见 §4「P1 评论写」） |
| **没有专属歌词源** | `lyrics_engine.dart:31` 注释：「没有专属歌词源的在线平台（如 B 站视频）按用户来源顺序用其它平台补全」 |
| 长视频不缓存、引擎直连流式 | `source_platform.dart:1177` `streamDirectOnly => true` 注释「不整首拉入内存 / 不后台缓存整片」 |
| **只收 DASH 音频，`durl`/视频流从不读取** | `modules/playurl.dart` 文件头：「播放器只接收音频 URL……即使响应里同时包含视频流也不会进入选集、播放或下载链路」 |
| 下载需登录、以账号实际权限为准 | `source_platform.dart:1172` |
| 不做自动换源 | `source_platform.dart:1192` `autoFallback => false` |

因此上一版清单里被判为「大差距」的收藏夹 / 评论写，已按维护者确认的边界各自
落地（收藏只接收藏页；评论读写完整，含楼中楼分页）；UP 主 / CC 字幕 / 歌词源
仍属既定不移植项。`BilibiliFavFolder`、`BilibiliTrackPage` 已在收藏协议层实际
使用，不再是死类型。

## 3. NeriPlayer 能力的去留

| NeriPlayer 能力 | 本仓库结论 | 理由 |
|---|---|---|
| 匿名指纹 `finger/spi` | **需评审**（不作为默认 P0） | 与 KG「稳定设备身份」思路一致，但新增指纹字段；若做只取 `buvid3/4`、`b_lsid`，仅内存 |
| WBI key 兜底 `GenWebTicket` | **移植（P0）** | 纯可靠性，官方接口，不改变定位 |
| DASH 空音轨 → 渐进 MP4 `durl` | **不移植** | 违反「只收音频、不读视频流 / durl」的既定策略；会引入视频轨与更大流量 |
| CDN 排序（含 `mountaintoys.cn`） | **部分移植** | 仅保留 `upos-*` / `*.bilivideo.com` 排序；第三方 CDN 域名不引入 |
| 音乐区搜索 `tids=3` / 排序 / 去重 | **可选（P1）** | 属 BL 搜索范围内，能降噪；不新增资料库 |
| UP 主搜索 / 空间 / 合集 | **不移植** | 资料库与歌手页在 `4d1b0a93` 已移除；UP 主页是同一类内容浏览 |
| 收藏夹列表 / 内容分页 | **已接入（仅「收藏」页）** | 维护者确认只作为 BL 资料库的收藏界面恢复，不接「我喜欢」；见下方 P1 落地记录 |
| CC 字幕 → 歌词 | **不移植** | 歌词设计是无专属源的平台走其它平台匹配；字幕不属于音乐歌词管线 |
| 评论发表 / 点赞 / 楼中楼 | **已接入（2026-11-30）** | 维护者确认后接入，行为见 §4「P1 评论写」 |
| 跳过区间 | **不移植** | 音乐源没有该概念；属视频播放体验 |
| 跨源替代音源（网易云 → B 站） | **需产品决策** | 设计与 `autoFallback` 兼容，但会改变 NT/KG/QM 行为，且视频匹配有误判风险 |
| 音质 badge 按实际返回 | **可选（P2）** | 对齐 KG/QM 的 `maxQualityProvider` 设计，但需额外一次 playurl |
| 分P `pagelist` 兜底 | **可选（P2）** | 纯可靠性；`view.pages` 缺失时有用 |

## 4. 保留的增强项

### P0-1 WBI key 兜底（Dart + Rust 两份）——已落地 2026-11-29

- 现状：`core/request.dart:196 _wbiKeys()` 只走 `/x/web-interface/nav`；下载器
  `app/core/downloader/src/resolvers.rs:1205 bili_wbi_keys()` 同样只走 nav。
- 做法（对齐 `client.rs:230` 的协议事实，独立实现）：
  `POST https://api.bilibili.com/bapis/bilibili.api.ticket.v1.Ticket/GenWebTicket`
  query：`key_id=ec02`、`context[ts]`、`hexsign=HMAC-SHA256("XgwSnGZ1p","ts{ts}")`，
  可选 `csrf`；空 body；从 `data.nav.img/sub` 取 key（字段名与 nav 不同）。
  nav 失败或 key 解析失败时启用，缓存仍 10 分钟。
- 落点：
  - `core/request.dart` 增加 `postJson`（也为将来可选写接口留位，但本次不接写）；
  - `downloader/src/resolvers.rs` 增加同样的兜底（需评估 `hmac`/`sha2` 依赖，
    现有 `Cargo.toml` 已有 `hex`，确认后按供应链规则登记）。
- 测试：`test/bilibili_wbi_test.dart` 增签名向量；Rust 侧
  `cargo test --manifest-path app/core/downloader/Cargo.toml`。

### P0-2 Bilibili 直链过期恢复——已落地 2026-11-29

- 现状：`source_platform.dart:1192` BL 未覆写 `urlExpiryRecoverable`（默认 false），
  但 playurl 返回的直链带 `deadline`（`playurl.dart:220` 已解析，仅用于诊断）。
  长视频播放跨过签名有效期后，暂停/seek 恢复可能报源错误，当前直接停下。
- 做法：`_BilibiliSource` 覆写 `urlExpiryRecoverable => true`。行为与 NT
  （`source_platform.dart:502`）一致：运行期 error → 原曲原音质重解析 → 从当前
  进度续播，失败才停在原地（`playback_notifier_session.dart:289`）。
- 测试：`bilibili_source_test.dart` 能力位断言；恢复逻辑已有 NT 覆盖，无需新机制。

### P0-3（可评审）匿名 `buvid` 引导

- 现状：`core/request.dart` 只被动合并 `Set-Cookie` 白名单；
  `config.dart:29` 白名单含 `buvid3/buvid4`。
- 可选做法：首次请求前调用官方 `https://api.bilibili.com/x/frontend/finger/spi`，
  只取 `buvid3 / buvid4 / b_lsid`（**忽略 `buvid_fp*`**），仅内存持有、不写 vault，
  注入前确认没有被新登录覆盖；1 小时进程内缓存。
- 理由：与 KG「设备身份按安装稳定」的风险控制思路一致，减少 `-352/-412`。
- 不做也成立：BL 未登录只用于搜索/取流，风控失败已有分类文案；因此列为「评审项」
  而不是默认 P0，需在安全评审里确认是否接受新增请求。

### P1 收藏页（仅收藏）——已落地 2026-11-29

- 目标：给 BL 注册「只有收藏页」的适配器，不把 BL 变成红心源。
- 已完成：
  - `CollectionPlatform` 新增 `supportsLiked` / `supportsFavorites` 能力位；
  - 新增 `FavoritesOnlyCollectionPlatform` 基类：红心能力关闭，并给出安全的
    默认红心实现（不读网络、不写库），收藏页成员仍由子类实现；
  - 新增 `likedCollectionPlatforms(ref)` / `favoritesCollectionPlatforms(ref)`；
    「我喜欢」「收藏」页各自只使用对应列表；
  - `preferredCollectionSource` 新增 `requireLiked` / `requireFavorites`：默认音源
    设为 BL 时，「我喜欢」页自动退回登录态默认值；
  - `sourceSupportsLike`、`LikeController.isLiked/toggle/_syncOnce` 都检查
    `supportsLiked`——BL 注册收藏适配器后也不会点亮红心。
- 已接入：
  - 协议层 `apis/bilibili/modules/favorite.dart`：文件夹列表（我创建的
    `/x/v3/fav/folder/created/list` / 我收藏的 `/x/v3/fav/folder/collected/list`，
    50/页、最多 5 页）与文件夹内容（`/x/v3/fav/resource/list`，仅 `type=2` 且
    `attr=0`，20/页、最多 50 页），解析函数为纯函数；
  - 门面 `BilibiliApi.favoriteFolders/favoriteVideos`，收藏接口经
    `_requireAccount()` 用当前账号 `mid`；
  - 适配器 `_BilibiliCollection extends FavoritesOnlyCollectionPlatform`：
    「我创建的 / 我收藏的」两个收藏夹 Tab，文件夹网格 →
    `showKugouTracksDialog` 拉全量视频；
  - 新增 7 个 l10n 键（9 份 ARB），`flutter gen-l10n` 已生成；
  - 测试：`test/bilibili_favorite_test.dart`（固定夹具）、收藏页能力位与注册表断言。
- 后续可做（未做）：文件夹信息实时刷新、收藏夹内视频分页的进度提示、
  视频失效条目的文案提示。

### P1 评论写（发表 / 回复 / 点赞 / 删除）——已落地 2026-11-30

- 协议层 `apis/bilibili/modules/reply_write.dart`：
  - `POST /x/v2/reply/add`：根评论 `root=0&parent=0`；楼中楼 root = 根评论 rpid、
    parent = 被回复评论 rpid；表单 `type=1 / oid / message / plat=1 / csrf`，
    并带官方 Web 端固定的 `gaia_source=main_web` / `statistics` 标记；
  - `POST /x/v2/reply/action`（`action=1` 点赞 / `0` 取消）；
  - `POST /x/v2/reply/del`（服务端鉴权，只能删自己的评论）；
  - 三者都要求 `SESSDATA` + `bili_jct`（CSRF），本地先校验 aid / rpid 与 1000
    字符上限，业务码仍由 `bilibiliData` 统一分类（-101 / 风控 / 限流）。
- 传输层 `core/request.dart`：新增 `postForm`（表单 body，不经 query）与
  `canComment` / `csrf`（沿用 Cookie 白名单，`bili_jct` 已在名单内）。
- 门面 `BilibiliApi`：`canComment` / `sendComment` / `setCommentLiked` /
  `deleteComment`。
- 协议层 `apis/bilibili/modules/reply.dart` 增加楼中楼分页
  `GET /x/v2/reply/reply`（`type=1/oid/root/pn/ps`，按 `data.page.{num,size,count}`
  判断是否还有下一页）。
- 适配器 `_BilibiliCommentPlatform`：`supportsSend/Reply/Delete/Like` +
  `expandsReplies` + `supportsReplyPaging`；
  - 未登录先 toast 并弹 B 站扫码登录（与 NT / QM 的引导一致）；
  - 读取时解析 `action`（已赞）、`root` / `parent`（楼内定位）、`member.mid`
    （只有自己的评论显示删除）；
  - `12002`（评论区关闭）、`12051`（频率限制）、`-101`（会话过期）映射为本地化
    文案，其它业务消息原样展示。
- 通用弹窗：`CommentPlatform` 新增 `supportsLike` / `like` /
  `supportsReplyPaging` / `fetchReplies`，`delete` 增加 `targetId`（写接口需要
  aid）；`like` / `delete` 带 `BuildContext` 并返回 bool（未登录 = 不提交、不改
  本地状态）；点赞先乐观更新，失败回滚并 toast。
- 楼中楼：楼层下按「展开剩余 N 条回复」逐页补拉（20 条/页），与预览去重后合并；
  不改变主楼游标分页。
- 新增 6 个 l10n 键（`commentClosed` / `commentLikeFailed` /
  `commentTooFrequent` / `commentTooLong` / `commentMoreReplies` /
  `commentLoadRepliesFailed`，9 份 ARB + `flutter gen-l10n`）；BL 单条 1000 字
  上限在弹窗本地拦截。
- 测试：`test/bilibili_reply_write_test.dart`（表单字段、鉴权门槛、业务码、
  `action/root/parent` 解析、楼中楼分页解析、能力位），全部本地夹具、不联网。
- 范围外：点赞态只在打开弹窗时读取，关闭后不缓存；楼中楼回复按根评论扁平展示，
  不单独递归「回复的回复」分层。

### P1（可选）搜索降噪

- 现状：`modules/search.dart:11` 只有全站视频搜索，无排序/分区/去重。
- 可选改动（保持 BL 只做视频搜索）：
  - `order=totalrank`、`duration` 可选参数；
  - 结果按 `aid` 去重、`type=video` 过滤、`bvid` 缺失时 `aid→bvid`；
  - 「音乐区」筛选：`tids=3`（搜索页 BL 专属开关，默认关闭）；
  - 高亮清洗只剥 `<em>`，不要剥掉标题里合法的 `<`（现在 `_cleanText` 剥所有标签）。
- 不新增 Tab / 资料库入口，不影响聚合搜索。

### P2（可选）能力对齐小项

- **音质展示按实际返回**：BL 现在 `qualityBadge` 恒为 `AAC`、`qualityLabel` 恒为
  `AAC / FLAC / Dolby`（`source_platform.dart:1200` 附近），与 KG/QM「按实际可用档
  裁剪」的设计不一致。可加 `maxQualityProvider`（缓存 `bvid:cid → 最高档`），
  打开详情/音质选择时解析一次；无权限时显示受限档而不是假装无损。
- **分P 兜底**：`view.pages` 缺失时用 `/x/player/pagelist`（`client.rs:656`），
  落点 `modules/view.dart`。
- **空音轨文案**：区分「无权限 / 仅提供视频流」；不引入 `durl`，只把
  `bilibiliUnavailable` 说明写清楚。
- **死类型清理**：`BilibiliFavFolder`、`BilibiliTrackPage` 已无实现，可删除以免
  误导后续维护（属清理，不新增功能）。

## 5. 明确不移植（与既定边界一致）

- CC 字幕 / 字幕歌词 / 歌词缓存与语言匹配；
- 发现、历史、UP 主主页、合集/系列、UP 主搜索（收藏页是否恢复见 §7）；
- 渐进 MP4（`durl`）、`html5` 降级、视频流任何形式的使用；
- 跳过区间、一起听、歌单同步、桌面歌词、Tauri/Vue 界面；
- `mountaintoys.cn` 等非 `bilivideo.com` CDN；
- 任何绕过付费墙 / preview 的取流（两家实现都明确拒绝）。

## 6. 合规与验证

- 参照仓库为 GPL-3.0，本仓库 AGPL-3.0-or-later；本次只借鉴协议事实与行为，
  独立 Dart/Rust 实现。若后续复制其代码/文本，需在
  `docs/acknowledgements.md` 登记（仓库 + commit + 许可证）。
- 不持久化设备指纹、不记录 Cookie/直链/字幕签名 URL。
- 门禁：`cd app && dart analyze lib`、`flutter test`；
  Rust 改动跑 `cargo test --manifest-path app/core/downloader/Cargo.toml`；
  新增接口一律本地 mock / 固定夹具，不依赖外网。

## 7. 待确认

1. P0-3 匿名 `buvid` 引导是否接受（涉及新增网络请求）？
2. 跨源替代音源（NT/KG/QM → BL）是否要做（需产品决策）？
3. 搜索降噪（排序 / 去重 / 音乐区）是否纳入？
4. 评论写（发表 / 回复 / 点赞）是否一并接入？——**已确认接入**
   （2026-11-30，见 §4「P1 评论写」）。