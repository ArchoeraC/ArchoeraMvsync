# Bilibili 音源增强：与既有音源设计的对齐结论（归档）

> 状态：计划稿第二版（2026-11-29），各项已按维护者确认的边界落地（见 §3）。
> 参照仓库：`NeriPlayer-Desktop`（`cwuom/NeriPlayer-Desktop` @ `47e0310`，**GPL-3.0**）——只借鉴协议事实，
> 独立 Dart 实现，未复制源码。
> **核心结论**：BL 是「视频音频源」，不是完整音乐平台。资料库（发现/收藏/历史）、歌词源、评论写、MP4 回退
> 在历史提交里就是**有意去掉的**，不因参照仓库而重新引入；只保留与既有音源设计一致、且不改变 BL 定位的
> 可靠性增强。后续方向（维护者确认）：评论**可按需接入**；收藏若做，**只接「收藏」页、不接「我喜欢」**。

## 1. 既有音源设计基线（NT / KG / QM）

一个「完整音乐源」应具备：能力显式化（一切差异收敛为 `SourcePlatform` 能力位，UI 不写平台分支）、
实现 `CollectionPlatform` / `CommentPlatform`（写能力用 `supportsSend/Reply/Delete` 单独声明）、专属
`LyricSource`（引擎按「本平台 → 用户来源顺序」回退）、专辑/歌手/歌单搜索与详情、风控（稳定设备身份、退避、
限流，**不伪造验证材料**）、播放容错（直链过期重解析续播、跨源自动换源可关）、按实际可用档位裁剪音质。
**BL 只实现其中一部分，是定位差异，不是未完成。**

## 2. BL 的既定边界（有意为之）

| 边界 | 依据 |
|---|---|
| 资料库（发现/历史/UP 主/合集）已整体移除；**收藏页按后续决议恢复** | 历史提交「整个移除资料库功能」删除页面、路由、`discovery.dart`、`library.dart` 与 11 个 l10n 键 |
| 收藏只有「收藏夹」，不参与红心 | `_BilibiliCollection extends FavoritesOnlyCollectionPlatform`；`supportsLiked == false`，`sourceSupportsLike`/`LikeController` 按能力位跳过 BL |
| 不参与聚合搜索 | 视频搜索混入歌曲聚合会污染结果，只在显式选择时用 |
| 无封面搜索（专辑/歌手/歌单） | `supportsCoverSearch => false` |
| 无专属歌词源 | 无专属源的平台按用户来源顺序用其它平台补全 |
| 长视频不缓存、引擎直连流式 | `streamDirectOnly => true`：不整首拉入内存、不后台缓存整片 |
| **只收 DASH 音频，`durl`/视频流从不读取** | 播放器只接收音频 URL，即使响应含视频流也不进选集/播放/下载链路 |
| 下载需登录、以账号实际权限为准；不做自动换源 | 能力位 `autoFallback => false` |

评论自 2026-11-30 起读写完整：读主楼 `/x/v2/reply/wbi/main`（公开免登录）+ 楼中楼 `/x/v2/reply/reply`；
写要求 `SESSDATA` + `bili_jct`，适配器覆写 `supportsSend/Reply/Delete/Like` 与楼内分页。

## 3. 参照能力去留与落地状态

| 能力 | 结论 |
|---|---|
| WBI key 兜底 `GenWebTicket` | **已移植（P0-1，2026-11-29）**：nav 失败或 key 解析失败时启用（Dart + Rust 下载器两份），纯可靠性、官方接口 |
| BL 直链过期恢复 | **已落地（P0-2）**：覆盖 `urlExpiryRecoverable => true`，行为与 NT 一致（原曲原音质重解析、从当前进度续播） |
| 匿名 `buvid` 引导 | **已落地（P0-3，2026-11-30）**：仅官方 `/x/frontend/finger/spi`、只取 `buvid3/4`（**忽略 `buvid_fp*`**）、仅内存（`_ephemeralCookies`，不落 vault、登出清空）、1 小时进程内缓存、已登录不触发、失败静默 |
| 收藏夹列表/内容分页 | **已接入（仅「收藏」页）**：`CollectionPlatform` 增 `supportsLiked/supportsFavorites`；`FavoritesOnlyCollectionPlatform` 给安全默认红心实现（不读网络、不写库）；`preferredCollectionSource` 增 `requireLiked/requireFavorites` |
| 评论发表/回复/点赞/删除 + 展示保真 | **已接入（2026-11-30）**：`reply/add`（根评论 `root=0&parent=0`，楼中楼 root/parent=rpid，带 `csrf`/`gaia_source=main_web`）、`reply/action`、`reply/del`；本地校验 aid/rpid 与 1000 字上限；`12002/12061`、`12051`、`-404/12006`、`12004/-102/-111`、`-101` 等映射本地文案；正文按 `content.emote` 渲染内联表情、配图缩略图 + `InteractiveViewer` 预览、Lv 标签、评论总数 |
| 音乐区搜索降噪 | **已接入（API 层）**：可选 `order`（totalrank/pubdate/click）、`tids=3`、`duration`；只收 `type=video`、bvid 合法、按 bvid 去重；高亮只剥 `<em>`（不用 `<[^>]*>` 吞掉合法的 `<`）；搜索页专属开关未加 |
| 音质 badge 按实际返回 | **已接入**：播放解析成功后把实际档位写内存缓存（key = bvid），徽标/音质菜单只读缓存、不额外发 playurl |
| 分P `pagelist` 兜底 | **已接入**：`view.pages` 缺失时调 `/x/player/pagelist`，再退回顶层 cid 单段，失败静默回退 |
| 空音轨文案统一 | **已接入**：新增 `SourcePlatform.playbackErrorText` hook（默认 null 回退原始异常），BL 区分「无可用音轨（可能仅视频流/需更高权限）」与「仅预览片段」 |
| DASH 空音轨 → 渐进 MP4 `durl` | **不移植**：违反「只收音频、不读视频流/durl」策略 |
| UP 主搜索/空间/合集、CC 字幕→歌词、跳过区间 | **不移植**：资料库与歌手页已移除；字幕不属音乐歌词管线；跳过区间是视频播放概念 |
| CDN 排序 | **部分移植**：仅保留 `upos-*` / `*.bilivideo.com`，第三方 CDN 域名不引入 |

收藏页后续补齐：头部「刷新」按钮（清分类缓存后重拉）、分页进度（「已获取 N 条」）、文件夹声明数量与实际
条数不一致时 toast 提示；死类型 `BilibiliFavFolder` / `BilibiliTrackPage` 已在协议层实际使用。

## 4. 明确不移植

- CC 字幕 / 字幕歌词 / 歌词缓存与语言匹配；
- 发现、历史、UP 主主页、合集/系列、UP 主搜索；
- 渐进 MP4（`durl`）、`html5` 降级、视频流任何形式的使用；
- 跳过区间、一起听、歌单同步、桌面歌词、Tauri/Vue 界面；
- `mountaintoys.cn` 等非 `bilivideo.com` CDN；
- 任何绕过付费墙 / preview 的取流（两家实现都明确拒绝）。

## 5. 合规与门禁

参照仓库 GPL-3.0，本仓库 AGPL-3.0-or-later；本次只借鉴协议事实与行为，独立 Dart/Rust 实现；若后续复制其
代码/文本，须在 `docs/acknowledgements.md` 登记（仓库 + commit + 许可证）。不持久化设备指纹、不记录
Cookie/直链/字幕签名 URL。门禁：`cd app && dart analyze lib`、`flutter test`；Rust 改动跑
`cargo test --manifest-path app/core/downloader/Cargo.toml`；新增接口一律本地 mock / 固定夹具，不依赖外网。

## 6. 仍待确认

跨源替代音源（NT/KG/QM → BL）是否要做——设计与 `autoFallback` 兼容，但会改变 NT/KG/QM 行为且视频匹配有
误判风险，**需产品决策**。其余待确认项（匿名 `buvid`、搜索降噪、评论写）均已在 2026-11-30 确认并落地。
