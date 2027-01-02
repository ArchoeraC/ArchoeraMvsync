# 运行时资源优化（Runtime Resource Optimization）

> 状态：**规划中（2026-09-16 立项，未实施）**；主线 **GPU / 渲染开销**（与上游 SPlayer-Next 差距最大，优先处理），副线 **模块按需加载**（页面不卸载；2026-11-09 决策）。定位：在 [player-render-optimization.md](player-render-optimization.md)（播放页三引擎）之上补 ① **跨框架渲染机制调研**（Qt / Chromium / WebRender / Impeller）② **运行时生命周期**（页面 / 模块 / 缓存）；播放页细节仍以专项文档为准。

---

## 0. TL;DR

- 我们比上游「重」的根因**不是 Flutter 本身**，而是**效果预算与生命周期**：上游水纹是 **0.55 尺度的 WebGL canvas**、**展开才挂载、收起即卸载**；我们是**全分辨率逐像素 / CPU 顶点场**、**常驻**。
- 跨框架（Chromium `cc`、Qt Quick Scene Graph、WebRender、Impeller）殊途同归的四个杠杆：**① 图层缓存（FBO / layer）② 只更新损伤区（partial raster）③ 降分辨率/降采样 ④ 不可见即停**。本方案全部对齐这四点。
- 背景（最大头）目标形态：**静态层缓存一次（模糊封面 + 压暗）+ 动态层只在「水纹损伤区」以低分辨率绘制**；回退阶梯保证软渲染/老 iGPU 可用。
- 生命周期：`go_router` 已做「懒建分支 + `Offstage` + `TickerMode`」；**2026-11-09 起不再卸载已访问分支 / 壳内容**（卸载重建的 churn 大于收益），只保留**模块按需**（见 [module-on-demand-load-plan.md](module-on-demand-load-plan.md)）。
- **范围不限于播放页**：列表 / 首页 / 搜索 / 侧边栏 / 顶栏 / 播放条 / 毛玻璃弹窗 / 路由转场 / 图片外观背景同样按四杠杆治理（§2.1、§4.6）。**实现边界硬约束**：只落 **Dart + 既有 FFI 桥接**、**集显优先不依赖独显**、**不改引擎**（§1.2、§4.0、§7）。

---

## 1. 背景与目标

### 1.1 现象（用户 2026-09-16）
我们的**软件渲染要求**与**资源开销**相对上游 SPlayer-Next（Electron / Chromium）**高很多**；GPU 是其中最严重的一项，全屏播放页在集显（iGPU）上掉帧。

### 1.2 目标（可验收）
1. **iGPU 为默认目标**（硬约束）：Intel UHD/Iris、AMD Vega/APU、Apple 集显上全屏播放页达帧预算；软渲染（llvmpipe/SwiftShader）不崩、可降级。**多 GPU 机器默认走集显路径。**
2. **不得依赖 / 请求独显**（硬约束）：不导出 `NvOptimusEnablement`、`AmdPowerXpressRequestHighPerformance` 等「高功耗 GPU」标志；不依赖独显专属能力（compute / storage buffer / 几何着色器 / 大 UBO / 高倍 MSAA）；效果预算按集显设计，独显只是余量。
3. **常量级常驻**：内存峰值与歌长/列表长度/分支数量弱相关，可回收；**不在渲染主路径引入新进程**（遵守 `AGENTS.md`）。

---

## 2. 现状与差距对照

上游（Electron/Chromium）对我们的差距：**水纹背景**——上游 `BackgroundRipple.vue` 用 **0.55 渲染尺度** WebGL/WebGPU canvas + CSS `blur(10px)`，我们 `ripple_background.dart` 是**全分辨率 CPU 顶点场**（≤160×90 顶点 × 48 涟漪，UI 线程），差距在像素量 ×3.3、线程与算法；**背景生命周期**——上游展开后**延迟 500ms 挂载**、收起 **500ms 卸载**（`PlayerBackground.vue:15-43`）且流体就绪前用模糊缩略图铺底，我们轻量样式（渐变/纯色/模糊/主色）路由 push 即建、水纹/流体等重效果等进入动画结束再挂载、采样完成前由模糊封面预览铺底（`PlayerBackground.active`），差距在常驻/首帧成本与黑屏；**图层结构**——上游 blur/ripple **共用** `.bg-blur-wrap` + 单个 `::after` 压暗，我们多遍全屏叠层（gradient + 模糊 + 折射 + 压暗），差距是 overdraw；**文本**——上游有 Chromium 字形栅格缓存 + 合成层，我们 v7 每帧 `TextPainter.layout()`（P1 已部分解决）；**列表/分支**——上游 Chromium tile + occlusion culling、标签可丢弃，我们 `go_router` 懒建分支 + `Offstage` + `TickerMode` 但**访问过即永驻**，缺「卸载」；**模块**——上游渲染/媒体多进程且按需，我们缺加载时机治理，缺「按需」。

> 说明：Electron/Chromium 自身内存并不小；真正可比的是**单个效果的开销预算**与**生命周期纪律**。思路是「**借用机制，不照搬架构**」。

### 2.1 全应用 UI 面盘点（优化**不止播放页**）

| UI 面 | 现状 / 成本来源 | Dart 侧杠杆（§4.6） | 源码依据（§3） |
|---|---|---|---|
| 歌曲/专辑/歌手/歌单**列表** | 每项封面解码 + 圆角裁剪 + 阴影；滚动时 build/layout 大量离屏项 | `cacheWidth/cacheHeight` 按显示解码；`SliverFixedExtentList` + 小 `cacheExtent`；慎用 `ClipRRect`/阴影；`addRepaintBoundaries`/`addAutomaticKeepAlives` 取舍 | 3.7（`viewport.dart:289`、`sliver_fixed_extent_list.dart:410-494`、`scroll_delegate.dart:560-572`） |
| **首页 / 发现** | 大图背景 + 多个横向列表 + 频繁重建 | 分区 `RepaintBoundary`；横向列表同列表纪律；背景静态层 | 3.6 / 3.7 |
| **搜索页** | 输入联动全页重建 + 结果列表 | 去抖；列表复用；拆边界避免整页重绘 | 3.7 |
| **侧边栏 / 顶栏 / 底部播放条** | 常驻；播放进度/封面频繁变化牵连重建 | 进度条/封面单独 `RepaintBoundary` 隔离；热路径避免 `AnnotatedRegionLayer` 等非保留层 | 3.7（`proxy_box.dart:4672-4683`） |
| **设置 / 弹窗 / 毛玻璃**（`glass_surface` 等） | `BackdropFilter` = 额外离屏 pass + 采样 backdrop | 限制范围、避免大层；单控件滤镜优先 `ImageFiltered`；不透明优先 | 3.4（`canvas.cc:1146-1520`）、3.7 |
| **路由转场** | 整页 clip/opacity/filter 动画 → 合成提升/离屏 | 性能模式直切（已有）；避免大范围 `Clip`/分数 `Opacity` 动画，改用位移/淡入小层 | 3.7（`proxy_box.dart:897-900`） |
| **图片外观背景**（`appearanceStyle=image`） | 全屏封面 + 模糊 | 静态层缓存 + 降采样（同背景主线） | 3.6 / 4.1 |
| **播放页**（背景/歌词/频谱） | 见专项文档 | 静态/动态分层、损坏区、批处理 | 3.3–3.9 |

> 列表与图片是除播放页之外**收益最大的两块**（解码内存 + 滚动帧时间）。已落地：播放页 `blur` 背景改为封面/尺寸变化时**一次性烘焙** `ui.Image`（长边 ≤2048）并包进 `RepaintBoundary` 独立成层（`player-render-optimization.md` §4.1）；此前的每帧全屏高斯在 Windows（WDDM/ANGLE 记账）是播放页内存/GPU 的主要来源之一。

---

## 3. 跨框架机制调研（源码级，提炼可迁移项）

> **调研基线（2026-09-16 本地浅克隆）**：Qt `qtdeclarative@3027a40c`（路径省略 `src/quick/scenegraph/`，item 层 `src/quick/items/`）、Chromium `chromium/src@823ae20f`（省略 `cc/`）、WebRender `mozilla-firefox/firefox`（`gfx/wr/webrender/`）、Impeller `flutter/engine@ae5c3603`（省略 `impeller/`）、Skia `google/skia@9875bb59`、Flutter engine `flow/`+`lib/ui/`、Flutter framework `flutter/flutter@3cdba02`（`packages/flutter/lib/src`）、Dear ImGui、Slint（`internal/`）、GPUI（`crates/gpui`）。复现用 `git clone --depth 1 --filter=blob:none --sparse` + `sparse-checkout set cc`/`impeller display_list`/`src include`；WebRender 从 `raw.githubusercontent.com` 按文件定向拉取。以上仅作**机制参考**，不引入其运行时，也不改 Impeller/Skia/引擎。

### 3.1 Chromium / Electron（`cc` 合成器）

- **分块与部分光栅**：GPU 瓦片≈**视口高度 / 4**（收窄到 2、1，夹到最小 **256px**），软件/未分块 **256×256**，**< 512² 小层不分块**，边距 1 texel、向上对齐 32/64（`layers/tile_size_calculator.cc:19-85`、`trees/layer_tree_settings.cc:17-24`）；失效区域按瓦片重映射，**只回放「旧资源 ∩ 脏矩形」**，但 `use_partial_raster` **默认关**且要求无 MSAA（`tiles/tile_manager.cc:1509-1516`、`trees/layer_tree_settings.h:112`）；每帧上限 **32** 个栅格任务，远景 > `max_preraster_distance=1000px` 只解码不栅格。**内存与页面策略**：缓存默认 **64 MiB**（NOW 用硬限、其余按优先级驱逐），空闲 **5 分钟**回收；遮挡裁剪只认**不透明、轴对齐、非 mask** 层，< **160×160** 跳过（`trees/occlusion_tracker.cc:129-226`）；`will-change` → `raster_even_if_not_drawn`，**每个 render surface 一个 FBO**，filter 扩张离屏并保守清遮挡；单帧提交上限 **1**、主帧限 ~60Hz、无损伤 commit 后 ×2 节流（`scheduler/scheduler_state_machine.cc:1481-1503`）；图片解码缓存默认 **128 MiB**（低端 32 / RAM≥4 GiB 256）、按目标尺寸 + mip 解码、工作集 **256 items** LRU（`tiles/image_decode_cache_utils.cc:20-38`、`gpu_image_decode_cache.cc:1247-1270`）。

### 3.2 Qt Quick（Scene Graph + RHI）

- **离屏 FBO 缓存**：`QSGRhiLayer::updateTexture()` 仅在 `(m_live||m_grab) && m_dirtyTexture` 时抓取（内容未变不重渲），RT 只在像素尺寸/格式/递归/mipmap/MSAA 变化时重建；`layer.enabled` 实为 `QQuickShaderEffectSource`（默认 `live=true, mipmap=false, RGBA8`）（`qsgrhilayer.cpp:68-81,138-161`）。**增量重建 / 合批 / 裁剪 / 遮挡**：RHI 无 damage-rect，改为「脏子树重建 + 批次复用」（`qsgbatchrenderer.cpp:570-587,1464-1487`，软件后端才有真正 dirty region）；不透明判据 `inheritedOpacity > 0.999`，不透明**前→后**、透明**后→前**，**透明重叠即停止合并**，自动批根阈值 64 节点 / 1024 顶点、VBO/IBO 池 2 MB；矩形轴对齐走 **scissor**、非矩形才 stencil，**clipList 不同则不合并**（`coreapi/qsgnode.cpp:1097-1103`）；不透明度 < **0.001** 阻断整棵子树，ListView/GridView 视口外 `setVisible(false)`；SDF 字形图集 padding=2、最多 3 张、base font size=64（`qsgrhidistancefieldglyphcache.cpp:47-86`）；Qt 6 已无 `RenderPolicy`，`QSG_RENDER_LOOP` 仅 `basic|threaded`。

### 3.3 WebRender（Firefox）

- **Picture caching（与「背景静态层」同构）**：**tile 即缓存面**，默认 **1024×512**，有效 tile 不重栅格、只重新合成，每 tile 记 `device_dirty_rect`/`device_valid_rect`/`surface`；失效原因只有背景色、surface opacity、无纹理、prim 数量、内容、合成器类型、valid-rect、scale 等（`tile_cache/mod.rs:73-91,254-283`、`invalidation/mod.rs:91-114`）；上一帧未请求的 tile 过期，GC 只保留 `ceil(allocated*0.25)` 空闲纹理，切片上限 `MAX_CACHE_SLICES=16`，**单个不透明 prim 的 tile 不分配纹理**（`picture_textures.rs:135-197,254-327`）。**脏区 / 遮挡 / 合批 / 任务图**：四叉树叶子维持 `dirty_tracker: u64`（近 64 帧），分裂条件 `level<3` 且 `frames_since_modified>64` 且近 64 帧脏 >50%，脏区输出为**单个并集矩形**，**部分更新需平台能力**（`max_update_rects>0` 否则整 tile）（`invalidation/quadtree.rs:213-268,394-434`）；遮挡用 `Occluders{z_id, device_rect}` 精确非重叠面积，完全覆盖则跳过栅格+合成，合成层前→后拆成最多 4 子矩形（`composite.rs:1824-1963`）；`BatchKey{kind, blend_mode, textures, readback}` 全等才合并（`BATCH_LOOKBACK_COUNT=10`），面积 > **屏幕/4** 的遮挡物插表首；pass 数 = 任务依赖深度（非固定几遍），纹理共享 `max_shared_surface_size=2048`，`render_task_cache.rs` 键控复用（**10 帧**未用即失效）。

### 3.4 Flutter / Impeller（**我们的主运行层**）

- **pass 与「合并」**：`Canvas` 持 `render_passes_` 栈，`InlinePassContext::GetRenderPass()` 懒创建并复用同一 command buffer + RenderPass 到 `EndPass()`（load/store 创建时定死：首 pass `kClear`、后续 `kLoad`、MSAA `kDontCare`）。**强制新 pass 的事件**：`SaveLayer`、子 pass `Restore` 合成、**无 framebuffer fetch 的高级混合**、backdrop filter、readback、onscreen blit；**仅换混合模式不破 pass**，且 pass **不回并**，整个 DL 在 CPU 上派发两遍。结论：真正贵的是 **saveLayer / 高级混合 / backdrop / filter / readback**（`canvas.cc:877-897,1146-1520`、`entity/inline_pass_context.cc:74-151`）。
- **批处理 / 不透明 / 裁剪**：跨 entity **不做 run 合并**；**不透明强制** `kSourceOver→kSource`，**纯色铺满被吸收进 clear color** 不发 draw，管线键为 64-bit `ContentContextOptions::ToKey()`（`canvas.cc:1450-1475`）；深度裁剪每个真实 clip 发 **2 次 draw**（`kDepthEpsilon=1/262144`），**廉价路径**为轴对齐、边距整数 < **threshold=0.124** 的相交 clip **跳过 stencil、只更新 scissor**（`entity_pass_clip_stack.cc:149-172`、`clip_contents.cc:69-146`）。
- **离屏 / 滤镜（最大填充率来源）**：`RenderToSnapshot` 分配离屏 subpass，coverage 外扩 **1px**；高斯模糊**最多 4 pass / 3 个 command buffer**（`kMaxSigma=500`、radius≥3 丢 2 采样、downsample 0.5/0.125/0.0625）；`saveLayer` 尺寸按 coverage 取整并夹到最大附件，**opacity peephole** 可跳过子 pass；几何侧凸填充走三角扇、**非凸不做正确剖分**（stencil-then-cover 2 次 draw），`Tessellator` 缓存三角 `kCachedTrigCount=300`，`ContentContext::Variants` 为按 64-bit key 线性扫描、无驱逐（`gaussian_blur_filter_contents.cc:700-847`、`canvas.cc:973-1138`、`fill_path_geometry.cc:41-75`）。

### 3.5 Skia（Flutter 非 Impeller 后端 / `dart:ui` 底层）

- **字形缓存（对歌词最直接）**：strike 缓存 CPU 默认 **2 MiB / 2048 项**（purge 目标 `max(超限, 25%)`，跳过 pinned），**亚像素相位 4×4**（`kSubpixelRound=0.125`），LCD 在 >**48px** 关闭；GPU strike 同样 2 MiB/2048、**text-blob 复用缓存 4 MiB LRU**；SDF magnitude 4 / pad 4、适用 ≥18px、>**384** 转路径（macOS 256 / Android 324）；图集字形上限 `kSkSideTooBigForAtlas=256`（`src/core/SkStrikeCache.cpp:216-275`、`src/text/gpu/StrikeCache.h:24-30`）。**合批 / 缓存 / 滤镜**：Ganesh op 回插合并向后线扫，遇**绘制序冲突即停**（`kMaxOpChainDistance=10`），flush 上限 `kMaxRenderPassesBeforeFlush=100`；`GrResourceCache` 预算 **256 MiB**、CPU 图片缓存 **32 MiB**、图片滤镜缓存 **128 MiB**（transient 32 MiB）；Graphite 用 128-bit `SortKey` **排序后合并**，本次 checkout 仍 `passes.size()==1`（未做 subpass 合并）；`saveLayer` 分配真实离屏 `SkDevice`，`kMaxFiltersPerLayer=16`，大 blur 走逐级 ½ 缓冲、sigma 上限 532（CPU 135）（`OpsTask.cpp:54-55,215-296`、`SkCanvas.cpp:1007-1078`）。

### 3.6 Flutter engine `flow`（光栅缓存 / 损伤 / 图层）

- **RasterCache**：键分 `kLayer / kLayerChildren / kDisplayList`；层缓存准入需尝试次数 `>= threshold`（默认 1），`OpacityLayer` 自身永不缓存但允许缓存子块；**DisplayList 复杂度阈值** GL/Metal `complexity_score > 200000`（≈1ms）、软件 `op_count > 5`；**每帧最多新建 3 个 DL 缓存**且需**连续可见 ~3 帧**；**无字节/条目上限**，唯一回收是「本帧未见即逐出」；键**忽略平移**（`flow/raster_cache.h:139-142`、`layer_raster_cache_item.cc:44-78`）。⚠ 该缓存是 **Skia 专用**（`#if !SLIMPELLER`，Impeller 构建编译掉）——桌面若走 Impeller，`RepaintBoundary` 的实际缓存收益需实测确认（§8.8）。**损伤区 / 图层 → saveLayer**：`Damage = frame_damage + buffer_damage`，**Impeller 仅在 damage 非全屏且某轴比例 ≤ `kImpellerRepaintRatio=0.7` 时**才部分重绘；Dart 侧唯一直接开关是 `SceneBuilder.addPicture(isComplexHint, willChangeHint)`（`willChangeHint` **抑制**缓存）（`flow/diff_context.h:22-35`、`compositor_context.cc:195-221`）；`ContainerLayer::PrerollChildren` 用不重叠检测清零被覆盖孩子的可渲染状态；`ClipRectLayer` **只有 `Clip.kAntiAliasWithSaveLayer`** 才真 `saveLayer`（`container_layer.cc:122-167`）。

### 3.7 Flutter framework（`rendering/` + `widgets/`）

- **重绘边界（最直接的杠杆）**：`isRepaintBoundary` 默认 false、`RenderRepaintBoundary` 为 true，`markNeedsPaint` 走到边界即停；alpha/filter 变化走 `updateLayerProperties`，**复用 display list、不重绘子树**；布局边界 `_isRelayoutBoundary`（紧约束/不依赖父尺寸即可局部化重排）（`rendering/object.dart:249-291,1293-1333`）。**合成提升**：`_needsCompositing = 子需要 || isRepaintBoundary || alwaysNeedsCompositing`；**分数 `Opacity` 强制 `alwaysNeedsCompositing` + 边界**，`ShaderMask`/`BackdropFilter`/`ImageFiltered`/`ColorFiltered`/`Transform(filterQuality)` 同理；帧顺序 `flushLayout → flushCompositingBits → flushPaint → compositeFrame`（`proxy_box.dart:897-900`、`rendering/binding.dart:691-702`）。
- **列表 / Sliver**：默认 `cacheExtent = 250` 逻辑像素（两侧），viewport 本身是重绘边界，`RenderSliverList` 构建到 `targetEndScrollOffset` 后 `collectGarbage`，但**cache 内仍 build + layout**；已知 `itemExtent` 用 `SliverFixedExtentList`；delegate 默认 `addRepaintBoundaries`/`addAutomaticKeepAlives`/`addSemanticIndexes` 全 true，`AutomaticKeepAlive` 把离屏 child 留在 `_keepAliveBucket`（`rendering/viewport.dart:289,749,970-982`、`sliver_fixed_extent_list.dart:410-494`）。**图片 / 可见性 / 效果**：`Image.cacheWidth/cacheHeight` 是**物理像素**解码尺寸；`TickerMode(enabled:false)` 只静音 ticker（时间仍走），`Offstage` 仍**布局**只是不绘制，`Visibility` 默认直接移除子树（丢状态）；`Opacity` 仅 1.0/0.0 有快路径，`Clip` 默认 `antiAlias`（非 saveLayer），`AnnotatedRegionLayer` 每次 paint 都重建（**热路径避免**）（`widgets/image.dart:314-332`、`proxy_box.dart:3833-3889,4672-4683`）。

### 3.8 Dear ImGui（批处理 / 图集 / 裁剪）

- 始终预置一个 `ImDrawCmd`、图元直接追加，**只有** clip/纹理变化、顶点偏移溢出（16-bit）、用户回调、channel 切换才新开 cmd，且新 cmd 空且 idx 连续时**合并回去**；顶点/索引用**写游标**顺序追加，每帧只 `resize(0)` 保留容量；`TexGlyphPadding=1`、图集最小 `512×128`、最大 `8192`，「丢弃面积 < 打包面积 20%」时原地重排；`CurveTessellationMaxError=1.12`、圆分段夹在 `[4,512]`（`imgui_draw.cpp:461-492,2672-2686`）。启示：**持久 append-only 顶点/索引缓冲 + 写游标**，同状态图元合并成一条 draw，纯色用白像素 UV、字形共用一个图集。

### 3.9 Slint（脏区 / 部分渲染 / 逐项缓存）

- **DirtyRegion 上限 3 个矩形**（内联数组，满时并入「增长最小」者），每个可渲染项带 `CachedRenderingData`（`cache_index` + `cache_generation`）跨缓存清理校验；`compute_dirty_regions` 自后向前比较几何、`PropertyTracker::is_dirty`、兄弟顺序 rank，`filter_item` **跳过不与脏区相交的项**；Skia 后端仅「CPU 表面或 `SLINT_SKIA_PARTIAL_RENDERING`」才部分渲染。逐项缓存走 `ItemCache<T>`，box-shadow 全局池 `MAX_CACHED_SHADOWS=16`（LRU），解码图缓存 **5 MiB**、Skia 字体缓存 **64** 项、软件字形缓存 **1 MiB**、布局缓存 `ENTRY_LIMIT=1024`（`internal/core/partial_renderer.rs:42-48,258-317`、`internal/core/item_rendering.rs:38-90`）。

### 3.10 GPUI（Zed，批处理 / 图集 / 元素复用）

- **Scene / 批处理**：每种图元一个扁平 `Vec` + `paint_operations` 回放日志，`insert_primitive` 先按 `bounds ∩ content_mask` 裁剪、空则**剔除**；批次 = 8 路有序流按 `(order, kind)` 归并，**精灵在 `texture_id` 变化处断批**，同 order 种类序 `Shadow < Quad < Path < Underline < Mono < Subpixel < Poly < Surface`；`ContentMask` **不切批**；`Scene::replay(range, prev_scene)` 直接重放上一帧（`crates/gpui/src/scene.rs:288-466`）。**元素复用**：`GlobalElementId` + `Frame.element_states` 逐帧只搬运被访问的键，`ViewElement` 按 `{bounds, content_mask, text_style}` 复用并**整棵子树跳过布局/绘制**，`mark_view_dirty` 把所有祖先标脏（`view.rs:285-296`、`window.rs:3689-3799`）。列表用 `SumTree`/`uniform_list` 只测视口 + `overdraw` 内的项；**无像素级遮挡裁剪**（`BoundsTree` 只做 z-order，遮挡靠显式 `occlude_mouse()`）；图集 `AtlasKey{Glyph,Svg,Image}` 去重、`etagere` 分桶、默认 **1024²**、Metal 上限 **16384²**。反面教材：其核心 `RetainAllImageCache` **无上限、不淘汰**（`elements/image_cache.rs:222-304`）。

> 启示：**批处理键 = (z-order, 图元种类, 图集页)**；`ContentMask` 不切批；缓存子树用「key + 脏集合 + 绘制回放」；GPUI **不做遮挡裁剪**——Flutter 侧同样只能靠 `Offstage`/`TickerMode` 与显式隐藏，而不是指望引擎自动剔除。

### 3.11 可迁移机制清单（附源码出处）

| 机制 | 源码出处 | 我们对应的落点 |
|---|---|---|
| 图层缓存 / FBO 复用（脏标志驱动）+ 缓存子树按 key 脏集合回放 | Qt `qsgrhilayer.cpp:68-81`；WR `tile_cache/mod.rs:254-283`；`cc` `effect_node.h:224-226`；Flutter engine `display_list_raster_cache_item.cc:52-63`（**Skia 专用**）；GPUI `view.rs:285-296` | 背景**静态层**、播放条、侧边栏包 `RepaintBoundary`；稳定层复用 |
| 只更新损伤区（需平台能力） | WR `invalidation/quadtree.rs:394-434`；`cc` `tile_manager.cc:1509-1516`；engine `compositor_context.cc:195-221`（Impeller 仅轴比≤0.7） | 水纹**动态层**只画活动涟漪（Flutter 无 RT partial-update API，只能层隔离近似） |
| 批处理键 = (z-order, 种类, 图集页) + 不透明快路径 | GPUI `scene.rs:288-466`；Impeller `canvas.cc:1450-1475`；Skia `OpsTask.cpp:54-55`；Qt `qsgbatchrenderer.cpp:1545-1549` | 频谱单 Path（已 P3）→ 评估 `drawAtlas`；歌词字形缓存；避免无谓半透明/模糊叠层 |
| 降分辨率 / LOD + 内存上限与空闲回收 | `cc` `tile_size_calculator.cc:67-85`、`tile_manager.cc:912-1092`；WR `texture_cache.rs:1119-1219`；Skia `GrResourceCache.h:89` | 动态层低分辨率离屏、静态层 1/2~1/4 预烘焙；图片/图层缓存上限 |
| 遮挡裁剪 / 不可见即停 | WR `composite.rs:1824-1963`；`cc` `occlusion_tracker.cc:129-226`；Qt `qsgnode.cpp:1329`；GPUI **无遮挡剔除** | `Offstage`/`Visibility` + `TickerMode`（已有，扩展）；**须显式隐藏** |
| 离屏 pass 是最大开销（不合并回）+ 裁剪代价（轴对齐整数 clip 才走 scissor） | Impeller `canvas.cc:1146-1520`、`entity_pass_clip_stack.cc:149-172`；Skia `SkCanvas.cpp:1007-1078`；Qt `qsgbatchrenderer.cpp:2440-2479` | 禁全屏 `BackdropFilter`/`ImageFiltered`、滤镜限小层；减少 `ClipRRect`/AA 圆角/`saveLayer`，列表 delegate 内禁止 |
| 字形/图片缓存必须小且有界；生命周期、后台节流与动画收敛 | Skia `SkStrikeCache.h:31-37`（2 MiB）、`TextBlobRedrawCoordinator.h:34-40`（4 MiB）；`cc` `image_decode_cache_utils.cc:20-38`、`scheduler_state_machine.cc:1481-1503`；Qt `Loader`+`destroy()`；参考合成器项目 retained 三件套 | Paragraph 缓存有界 LRU；`CoverImage` `cacheWidth/Height` + `ImageCache` 上限；分支停绘、`power_saver.dart` + `FrameGovernor`；歌词墙/封面切换/转场（D2） |
| 多玻璃面共享一次模糊输入 / 冷路径解码限流 | 参考合成器项目 `MOBILE_GLASS_OPTIMIZATION_PROPOSAL.md` 方案 1/2、图标组件加载调度器（并发上限 2） | `glass_blur.dart` 共享「下层合成+高斯」（D3）、列表封面冷启动尖峰（D5）；见 `archive/rendering-reference-research.md` |

### 3.12 外部合成器参考（Flutter 原生 Wayland 合成器，2026-11-03 补录）

某 Flutter 原生 Wayland 合成器项目（Rust + Smithay 内嵌 Flutter Engine：Embedder API + AOT，Impeller 直连 KMS，无二次合成 pass；名称与出处见 [acknowledgements.md](acknowledgements.md) 特别鸣谢）以「低且稳定的帧时间」为一等工程目标，本仓已作专项调研（含互证结论与可迁移项 D1–D7）：见 [archive/rendering-reference-research.md](archive/rendering-reference-research.md)。要点：① Impeller GLES 的 raster cache 关闭，缓存必须显式栅格化；② 动画收敛到 render object；③ 模糊成本 = 离屏层数 × 像素量、σ 几乎无关（与本仓 §4.2.1 基准互证）；④ 渲染审计 + 「N 帧 0 构建」headless 回归方法论。

> ⚠ **许可证红线**：参考项目为 GPL-3.0-or-later，本项目为 AGPL-3.0-or-later。只借鉴思想/方法/实测结论，**禁止移植/抄写其代码，禁止照搬其标识符命名**；名称仅登记于 `acknowledgements.md`。

---

## 4. 我们的方案

### 4.0 实现边界与模块归属（硬约束）

> **约束（用户 2026-09-16）**：UI 是 Dart 写的——**所有优化必须在 Dart 或既有 FFI 桥接层实现**，并**保证架构模块化**。§3 的跨框架机制只作**参考**，不引入其运行时/依赖。

**可落点（只有两处）**：① **Dart 层**——widget / `CustomPainter` / `dart:ui`（`Picture`、`Image`、`ImageFilter`、`FragmentProgram`、`Canvas`）/ Riverpod / `SchedulerBinding`；② **既有 FFI 桥接**——`app/native/platform`（`include/archoera_platform.h` 的 `apl_*` C ABI，三端后端 + `backend_stub.cpp`），**仅**用于「系统能力」类需求，且按 `AGENTS.md` 流程扩 ABI；**不得**在 Dart 直调平台 API、不得 `Process.run`/MethodChannel。

| §3 机制 | 能否在 Dart 实现 | 实现手段 |
|---|---|---|
| 图层隔离 / 缓存、静态层预烘焙 | ✅ | `RepaintBoundary`、`TickerMode`、`Offstage`、`Visibility`；`PictureRecorder` + `Picture.toImageSync` / `ImageFilter` / `ColorFilter` → `ui.Image` |
| 动态层低分辨率离屏 + 放大；折射/高光/压暗逐像素 | ✅ | 小尺寸 `PictureRecorder` → `toImageSync` → `Canvas.drawImageRect`；`FragmentProgram`（`app/shaders/*.frag`）+ `CustomPainter` |
| 缓存预算 / LRU 驱逐、自适应画质 | ✅ | `PaintingBinding.instance.imageCache`（`maximumSizeBytes`）+ 有界 LRU；`SchedulerBinding.addTimingsCallback` 滑窗 → 档位（复用 `FrameGovernor`） |
| 页面/模块生命周期 | ✅ | go_router 分支 + Riverpod；原生模块走既有注册表规划 |
| **驱动 Impeller/Skia 的 pass 合并 / 渲染目标部分更新 / tile 栅格**；多进程 GPU 模型 / 自写后端 / fork 引擎 | ❌ | 无公开 API——只能用**层隔离 + 局部绘制**近似；后者明确放弃（§7） |

**GPU 依赖边界（硬约束）**：默认按集显设计、优先集显运行；**禁止诱导切换独显**（不导出 `NvOptimusEnablement` / `AmdPowerXpressRequestHighPerformance`），**不使用独显专属特性**（compute shader、storage buffer、geometry shader、大 UBO、高倍 MSAA）。**设备选择不在我们手里**——Flutter/Impeller 的 GPU 选择由引擎 + 驱动决定，故策略是把效果压到集显够用；如需渲染器/GPU 信息只能经 `apl_*` 桥接且**只读、不切换**，优先用帧时间自适应（§4.5）。

**模块化**：`app/lib/widgets/player/background/` 拆 `player_background.dart`（档位选择）、`blurred_cover.dart`、`ripple_static_layer.dart`、`ripple_dynamic_layer.dart`、`ripple_shader.dart`（现 `ripple_background.dart` 单文件 687 行，应拆）；`app/lib/services/render/` 建 `layer_budget.dart`、`quality_governor.dart`、`damage_region.dart`（纯 Dart 脏区聚合）；`app/lib/services/lifecycle/` 的分支卸载规划（`branch_lifecycle.dart`）**2026-11-09 起不再需要落地**；`app/lib/services/native_module_registry.dart` 沿用 `module-on-demand-load-plan.md`。**验收（架构向）**：`dart analyze lib` 0 issue；**本方案新增代码**不引入 MethodChannel / `Process.run`；新增效果逻辑可单测（纯 Dart 脏区/预算/档位算法）；单文件职责清晰、可独立测试与回退。

### 4.1 GPU 主线 — 背景（最高优先）

**目标形态：静态/动态分离 + 损伤区绘制 + 降分辨率。**

1. **静态层（缓存一次）**：模糊封面 + 压暗（+ 交叉淡入的双缓冲）只在**切歌时重做**，存为稳定 `ui.Image` / `RepaintBoundary` 层，正常帧不重算（对应 Qt `QSGLayer` / `cc` 静态 tile）。
2. **动态层（只画脏区）**：每个活动涟漪只在其**波带邻域**内产生折射/高光，波带外像素与静态层一致可跳过（对应 `cc` partial raster）。
3. **降分辨率 + 收敛 pass**：动态层在 **1/2~1/4** 离屏分辨率计算再放大，静态层预烘焙同样降采样；理想压到 **2 pass**（静态层贴图；动态层脏区），不再 gradient+blur+折射+压暗四遍。

**源码给出的具体形状（照抄机制，不照搬规模）**：`cc` 的「只回放脏像素」= 旧资源 ∩ 脏矩形，我们只需**每个涟漪的波带包围盒作为脏矩形**；但 `cc` partial raster **默认关闭**（`layer_tree_settings.h:112`，要求无 MSAA），说明「损伤区」不是无脑收益，要小规模实验验证（§8.1）。「降分辨率」在 `cc` 是**视口/4** 瓦片，可按设备帧时间**自适应**（§4.5）；小层可**不分块**（< 512²）。静态层「失效原因集」照抄 WR：只有背景色、surface opacity、scale、valid-rect、纹理被逐出才失效，对我们即仅**切歌 / 尺寸变化**时重建；WR「切歌即释放旧 tile、GC 仅留 25% 空闲」对应「切歌即释放旧静态层/旧封面」；「单个不透明 prim 的 tile 不分配纹理」对应纯色/渐变兜底层可完全不入纹理。

**动态层的实现选型（待实测，见 §8）**：A. **局部几何**——按涟漪波带生成环带/局部网格，用 `FragmentProgram` 或 `drawVertices` 绘制；B. **低分辨率场纹理**——先在低分辨率算折射位移场，全屏只做「采样位移场 + 采样封面」的廉价贴图；C. **低分辨率离屏 + 放大**——整层 `Picture.toImageSync(小尺寸)` 渲染再 `drawImageRect` 放大（需测每帧纹理分配成本）。**回退阶梯**（务必保留）：`FragmentProgram` 不可用 / 软件渲染 / 老 iGPU → 降采样倍率 → 只画**活动**且**波带命中**的局部 → 最终退回现有 CPU 网格 `_RipplePainter`；不变量（随机序列、生命周期、速度、间距、交叉淡入）与上游一致。

### 4.2 GPU 纪律 — 图层 / overdraw / 裁剪

- **稳定层**：背景静态层、顶栏、侧边栏、底部播放条、歌词区、频谱各自 `RepaintBoundary`，隔离「每帧变化的层」与「几乎不变的层」。
- **去离屏 pass（最高优先）**：Impeller 里 `saveLayer` / 高级混合 / backdrop / filter / readback **每个都新开 pass + 离屏纹理 + 全量采样，且 pass 不回并**，高斯模糊可达 **4 pass / 3 command buffer**；故清理无谓 `ClipRRect`/`ClipRect`/`saveLayer`/`BackdropFilter`，列表 delegate 内**禁止**裁剪。
- **裁剪优先「轴对齐、非 AA」矩形**：Impeller 对轴对齐、边距整数 < **0.124** 的相交 clip **跳过 stencil、只更新 scissor**，每个真实 clip 则要 **2 次 draw**；Flutter 侧优先 `ClipRect` 并尽量整数对齐。但 `dart:ui`/Impeller **未暴露「渲染目标部分更新」**，所以「损伤区」只能用**图层隔离（`RepaintBoundary`）+ 局部绘制**近似。
- **不透明快路径与遮挡即不画**：避免大层上的 opacity/filter/backdrop 动画（会把层提升为独立 render surface/FBO，是 overdraw 与显存来源）；被遮挡或不可见内容用 `Visibility(visible:false)` 或 `Offstage`，小区域可忽略（`cc` 最小遮挡跟踪 160×160）。**图片预算**沿用 `CoverImage` 按显示尺寸解码，并补 `PaintingBinding.imageCache` 上限与「路由退出 evict」。

### 4.3 文本 / 几何批处理

- **歌词**：延续 P1（Paragraph 缓存 + 去 `saveLayer`）；P4（逐字符图集）对照 Qt 的 distance-field 字形缓存评估，仅在实测仍为瓶颈时做。**频谱**：已在 P3 合为单 `Path`，`drawAtlas` 为进一步手段。**v2（2026-11-04 设计）**：FFT/取窗整体下沉引擎独立频谱线程（[`spectrum-analyzer.md`](spectrum-analyzer.md)），UI 只做事件接收 + 插值/绘制；频谱线程不占解码 worker 池、不在音频回调做 FFT、零每帧分配，频谱关闭时零开销。

### 4.4 运行时生命周期 — 页面 / 模块

- **页面（分支）**：`router.dart` 的 `StatefulShellRoute.indexedStack` 已「**首次访问才创建分支**」，go_router 用 `Offstage + TickerMode` 包裹非活动分支。**2026-11-09 决策：不卸载已访问分支**——实测卸载/重建会 churn 渲染资源，恢复到前台还要重新解码封面、重新拉取页面数据；保持停绘/停 ticker 即可，state 与滚动位置零成本保留。真正要释放的是**非活动分支的临时缓存**（大图解码、订阅），由 provider 的 `autoDispose` / 有界 LRU 管理。
- **模块**：落地 [module-on-demand-load-plan.md](module-on-demand-load-plan.md)——先解除 `bootstrap.dart:46` 的重模块启动常驻，再上注册表引用计数 + 用后释放。
- **播放页 / 暂停后台**：收起/退出即释放（现状 `dispose` 已释放 shader/纹理），可学上游**展开延迟挂载**；`power_saver.dart` 已按最小化/失焦/熄屏压帧率，需确保**连 ticker 一起停**（`TickerMode`/`Visibility(maintainAnimation:false)`）而非仅降帧。

> **已落地（2026-10-01；2026-11-09 修订）**：① **后台只停帧/降频**——最小化/托盘隐藏 0 帧，失焦/熄屏 1 FPS，`power_saver.dart` 不再清缓存、不再 invalidate 页面数据；② **壳内容不卸载**——播放页展开后 `ShellExpandTransition` 只 `Offstage` + `TickerMode(false)`（scale 1→0.95 + opacity 1→0），element/state 全保留，`OffstageWhenComplete` 用于壳背景与播放条，返回零重建；③ **拆掉 `preset.unloadAllMemory` / `BackgroundUnloadGate`**——卸载/重建整棵路由子树会 churn 渲染资源（表面/图层/驱动缓存只涨不缩），`ImageCache.clear()` 还会让恢复时全量重新解码封面；④ **仍然有效**：帧率策略、引擎位置事件降频、窗口状态流 minimized「只置位不清除」。**minimize/show 的内存增长（非本应用代码）**：关闭节能后反复 `hide()/show()` 6 次，RSS 从 631MB 涨到 729MB 后平台期——渲染表面（GTK/Mesa；Windows 为 D3D/DXGI swapchain）销毁重建、驱动内存只涨不缩，**不是 Dart/FFI 泄漏**，故后台**不做任何释放**。**后台常驻基线（release，Linux）**：重模块（mediaengine/kernel/scraper/scanner/ffmpeg）**均已按需未加载**；~290MB 主要来自 GPU 驱动（~67MB）、Flutter 引擎（~27MB）、字体（Noto CJK + MiSans ~22MB）、原生 heap（~58MB）、Dart heap（~29MB）——Flutter/驱动/字形地板，进程内无可卸载 API。

### 4.5 自适应画质

- 帧时间滑动窗口 → 档位：动态层降采样倍率、频谱重绘频率（**已接线 2026-11-03**：`QualityGovernor`（p90 总帧时间 > 20ms 降档、< 12ms 回升，滞回带）→ `renderQualityProvider` → 涟漪/流体 `renderScale`（1.0/0.85/0.7）与频谱重绘步长（每帧/30fps/20fps，**不关闭**以免改变布局观感）；默认开启，内部偏好 `adaptiveRenderQuality` 可关；歌词失焦另有独立的 `LyricsBlurBudget` 守卫。复用 `FrameGovernor`/`performanceMode`，不新增互相冲突的开关。

### 4.6 全应用 UI 纪律（列表 / 图片 / 毛玻璃 / 转场）

> 目标面见 §2.1；原则仍是「图层缓存 / 只画变化 / 降分辨率 / 不可见即停」，全部 Dart 可做。

**列表 / 网格（除播放页外最大收益）**
- 已知行高用 `SliverFixedExtentList`/`itemExtent`（按 index 算偏移，无逐子布局，`sliver_fixed_extent_list.dart:410-494`）；`cacheExtent` 默认 **250** 逻辑像素/侧（`viewport.dart:289`），**cache 内仍 build+layout**（`sliver_list.dart:262-332`），长列表应下调。delegate 默认 `addRepaintBoundaries=true`，行内容轻时可关闭但要先测（`scroll_delegate.dart:560-572`）；慎用 `AutomaticKeepAliveClientMixin`（离屏 child 常驻 `_keepAliveBucket`）。行内**避免** `ClipRRect`/阴影/`BackdropFilter`；封面圆角可改用预烘焙圆角图或小半径 `ClipRRect`。

**图片 / 封面**
- 一律按显示尺寸解码：`Image.cacheWidth/cacheHeight`（**物理像素**，`widgets/image.dart:314-332`，沿用 `CoverImage`）。`PaintingBinding.instance.imageCache.maximumSizeBytes` **恒有界**（2026-09-22）：封面是内存大户，**不再提供「无上限」**——范围固定 `8~1024 MiB`，缺省/旧版写入的 `0` 回落最小值（`prefs_preset.imageCacheLimitMiB` → `app.dart`）。**封面解码尺寸统一化**（2026-09-22）：`coverImageProvider(cover, decodeWidth:)`（`widgets/list/cover_image.dart`，内部 `ResizeImage` + `allowUpscaling:false`）在**解码阶段**压到真实需求：列表/播放条/弹窗用 `CoverImage`（显示尺寸 × DPR）；水纹背景用屏幕长边 × DPR（封顶 2048）；流体背景 64px（最终纹理仅 32×32）。全屏背景图走 §4.1 的静态层 + 降采样。

**毛玻璃 / 弹窗**（`widgets/common/glass_surface.dart`、登录/队列面板等）
- **策略（用户 2026-09-16）**：**模糊本身保留**——部分模糊是**有意为之**的设计，**普通模式不得移除**；**只有性能模式**才降级为「无模糊」（`GlassBlur` 共用包装，`app/lib/widgets/common/glass_blur.dart`），降级口径是去掉 `BackdropFilter` 的**离屏 pass**、用同色半透明底填充，布局/圆角/边框/颜色/动画不变。普通模式仍须限制 clip 范围、避免全屏；单控件过滤优先 `ImageFiltered`（`widgets/image_filter.dart:98-108`）。新增/修改模糊时：若属设计意图**不要顺手删除**，仅在性能模式路径接入 `GlassBlur`。

**转场 / 动画 / 常驻部件**
- 避免大范围 `Clip`、分数 `Opacity`、`ShaderMask` 动画：会触发合成提升与离屏（`proxy_box.dart:897-900`）；性能模式已直切，其余用位移/小区域淡入。侧边栏/顶栏/播放条：用 `RepaintBoundary` 隔离进度条/封面等高频变化区；热路径避免非保留层（`AnnotatedRegionLayer` 每次 paint 重建）。自管动画在隐藏时 `TickerMode(enabled:false)`；`Visibility` 默认移除子树（丢状态），需保状态用 `Offstage`（仍会布局）。

> ⚠ **待实测**：§3.6 指出 `flow` 的 RasterCache 是 **Skia 专用**，Impeller 构建会编译掉——因此 `RepaintBoundary` 在 Impeller 下的缓存收益需实测确认（见 §8.8），再决定列表行是否保留边界。

---

## 5. 分期（可验收）

**R0** profile 基线：**全应用**（列表/首页/搜索/播放页）2K/4K，记录 UI/raster 帧时间 + GPU 占用（iGPU 与 llvmpipe）；Dart（`addTimingsCallback`）｜`services/render/quality_governor.dart`；验收为分页面的基线与瓶颈归属报告。**R1** 背景**静态层缓存** + **动态层损伤区** + 降分辨率（§4.1）；Dart｜`widgets/player/background/*`、`services/render/damage_region.dart`；验收 iGPU 全屏达帧预算、视觉与上游一致、软渲染可回退。**R2** 图层纪律 + 生命周期（§4.2/§4.4）：稳定层隔离、去无谓裁剪、分支停绘 + 有界缓存、重模块解除常驻；Dart + FFI（模块注册表）｜`services/native_module_registry.dart`；验收 RSS 可控、启动时间不退化、切页/切歌后可回收。**R2b** **全应用 UI 面**（§4.6）：列表/网格纪律、图片解码与缓存上限、毛玻璃范围、转场、常驻部件隔离；Dart｜`widgets/list/*`、`widgets/common/glass_surface.dart`、`services/render/layer_budget.dart`；验收列表滚动帧时间达标、图片常驻内存有界、无全屏模糊弹窗。**R3** 文本/几何批处理（§4.3，按 R1/R2 后剩余瓶颈定）；Dart｜`widgets/player/lyrics_amll/*`、`widgets/player/spectrum_view/*`；验收歌词区 UI 帧时间≈常数、频谱无离屏。**R4** 自适应画质（§4.5）；Dart｜`services/render/quality_governor.dart`；验收目标机稳定在帧预算内、无独显依赖。

> 与专项文档的关系：`player-render-optimization.md` 的 **P0–P5** 仍有效；本方案 **R1** 细化并**取代**其中「P2b 半分辨率」的单一手段，改为「静态层 + 损伤区 + 降采样」组合。**所有阶段均在 Dart 层实现**；除非确需系统能力（届时按 `AGENTS.md` 扩 `apl_*` ABI），否则不触碰桥接与引擎。

---

## 6. 验收与指标

- **帧时间（全应用）**：DevTools Performance 分 UI / raster 线程；**播放页 + 长列表滚动 + 首页/搜索** 60Hz 达帧预算（有余量再冲 120Hz）。
- **GPU 占用**：Linux `intel_gpu_top`/`radeontop`；Windows 任务管理器辅以 PresentMon/GPUView。
- **内存**：DevTools Memory，峰值/常驻 RSS；**图片/列表缓存有界**；切歌、切页、退出播放页后可回落。
- **启动时间 / 正确性 / CI**：冷启动到首帧且模块按需后不劣化；涟漪不变量与上游一致，`FragmentProgram` 不可用 / 软渲染时功能可用，列表行为/滚动位置/图片占位不回退；`dart analyze lib` 0 issue、`flutter test` 全绿（既有网络/凭据用例除外）。

---

## 7. 非目标

- **不引入 Chromium/Electron 的多进程模型**（GPU/渲染进程）：与 `AGENTS.md`「不新增进程承载图形/桥接、普通用户权限、同进程动态链接」冲突。
- **不引入外部渲染运行时**：不嵌入 WebView/Chromium/Qt、不依赖其源码/二进制；§3 的框架只作机制参考。
- 不自写跨平台 GPU 后端 / 不 fork Impeller；不改 Flutter 引擎；不驱动引擎内部 pass 合并。
- **不在 Dart 直调平台 API**（禁 MethodChannel / `Process.run`）；系统能力只能经 `apl_*` 桥接。
- **不依赖、不请求、不诱导独显**：不导出 Optimus / PowerXpress 等高功耗标志，不使用独显专属特性；不为「高级效果」牺牲 iGPU 可用性。
- 不做无度量的「感觉优化」：每期必须以 R0 指标对照。

---

## 8. 开放问题（待定）

1. **动态层选型**：§4.1 的 A/B/C 哪种在 iGPU 上最优？（需先做小实验测填充率/分配开销）**静态层载体**：`RepaintBoundary` 层缓存 vs 显式预烘焙 `ui.Image`。
2. **损伤区粒度**：按「每个活动涟漪的波带包围盒」逐个 dirty rect，还是整个动态层半分辨率刷新？（`cc` partial raster **默认关闭**，`layer_tree_settings.h:112`，需小实验权衡。）
3. **Impeller 下 `RepaintBoundary` 还有多少缓存收益？**（§3.6 指出 `flow` RasterCache 是 Skia 专用、Impeller 编译掉）——需实测同页面开关边界对 raster 帧时间的影响，再决定列表行是否保留边界；连带**列表行边界与 `KeepAlive` 取舍**。
4. **画质开关**：新增统一 `effectQuality` 档位，还是继续复用 `performanceMode` 二档？
5. **测量基建**：是否能接入脚本化帧时间/GPU 采集，进 CI 或本地基准（对照 `archive/benchmark-2026-09-10.md`）。
6. **缓存回收与图片预算**：是否照 `cc` 引入「字节上限 + 优先级 + 空闲回收」（`tile_manager.cc:912-1092`），还是保持 Flutter `ImageCache` + 分支停绘的轻量组合；`ImageCache.maximumSizeBytes` 取值与页面退出 `evict` 策略（对照 Skia 32/128、Slint 5 MiB、`cc` 128 MiB）。
7. **毛玻璃降级**：`glass_surface` 等是否提供「无模糊」档，或缩小 `BackdropFilter` 范围？**页面生命周期**：**已决定不卸载**（2026-11-09）——`Offstage + TickerMode` 停绘/停 ticker，状态与滚动位置保留，只对临时缓存做有界 LRU / `autoDispose`。

---

## 9. 关联文档与参考

- [player-render-optimization.md](player-render-optimization.md) — 播放页三引擎专项（背景/歌词/频谱）；[module-on-demand-load-plan.md](module-on-demand-load-plan.md) — 原生模块按需加载与释放；[architecture.md](architecture.md)、[archive/benchmark-2026-09-10.md](archive/benchmark-2026-09-10.md)、[archive/test-suite-2026-09-10.md](archive/test-suite-2026-09-10.md)
- 上游实现：`SPlayer-Next/src/components/player/FullPlayer/PlayerBackground.vue`、`.../BackgroundRipple.vue`
- 外部机制参考（**源码级，§3.1–3.10**；克隆命令见 §3 引言）：Qt `qtdeclarative@3027a40c`、Chromium `chromium/src@823ae20f`（仅 `cc/`）、Mozilla WebRender、Flutter Impeller `flutter/engine@ae5c3603`、Skia `google/skia@9875bb59`、Flutter engine `flow/`+`lib/ui/`、Flutter framework `flutter/flutter@3cdba02`、Dear ImGui、Slint、GPUI。文档补充：Qt Quick Scene Graph / Performance（`doc.qt.io`）；Flutter `dart:ui`：`RepaintBoundary` 层缓存、`FragmentProgram`、`ImageFilter.shader`（仅 Impeller，`painting.dart:4461`）、`Canvas.drawAtlas`。
