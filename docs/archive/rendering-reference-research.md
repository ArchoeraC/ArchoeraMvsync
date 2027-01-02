# 渲染优化参考调研（外部合成器项目）

> 状态：**调研完成（2026-11-03），未实施**——结论供 P0 测量补全与后续候选项参考。参考项目为某 **Flutter 原生
> Wayland 合成器**（Rust + Smithay 底座，内嵌 Flutter Engine，GPL-3.0-or-later），名称与出处见
> `acknowledgements.md`「特别鸣谢」，本机克隆**不入库**；关联 `player-render-optimization.md` 等。

## 0. 结论速览

其优化与我们的痛点（填充率 / 离屏层 / 每帧重建）同源，多条实测结论与我们的基准**独立互证**。最有价值四条：
① **Impeller GLES 下 raster cache 关闭，需缓存处必须显式栅格化**；② **动画收敛到 render object（Retained 化），
每帧 0 build / 0 layout**；③ **模糊成本 = 离屏层数 × 像素量，σ 几乎无关**（与我们实测一致）；④ **渲染审计 +
「N 帧 0 构建」headless 回归方法论**。合成器本体技术（direct scanout、GBM/DMA-BUF、引擎 fork）**不适用**。

## 1. 许可证边界（硬约束）

参考项目 **GPL-3.0-or-later**，本项目 **AGPL-3.0-or-later**（`licensing.md`）。**禁止逐行/逐段移植其代码，禁止
照搬其标识符命名**（「命名原创」）；只借鉴思想、方法与实测结论（算法与结论不受版权保护），落地实现一律自研
重写。本项目文档/代码**不以参考项目命名**（名称仅出现在鸣谢条目），注释可写「思路参考外部合成器项目
（GPL-3.0），自研实现」，不贴源码。自研判定基准：依据本文记录的行为描述实现，不逐行对照其源码。

## 2. 核心实测结论

- **raster cache 是摆设**：其 pinned engine 上 `GPUSurfaceGLImpeller::EnableRasterCache` 返回 false，
  `RepaintBoundary` + `isComplex/willChange` 只保住树身份，**矢量绘制（SVG/Path/渐变）每帧照样重放**。故需要
  缓存处必须**显式栅格化**为 `ui.Image`（模糊预烘焙正是这条路，被独立验证）；反面要排查「包个 `RepaintBoundary`
  就当已缓存」的假设。
- **模糊成本模型**（互证）：成本由离屏层数 × 模糊像素量主导，σ 影响极小；「整层一次」只在**降采样**后便宜
  （@1/4 赢、@1/1 更贵）；「运动中降分辨率、静止后恢复」与我们的 latch 降级同构。**新增洞察**：① 共享模糊
  输入——同屏多个玻璃面各自 `BackdropFilter` 是重复劳动，应把「下层合成 + 高斯」一次算完；② 收紧滤波取样区
  ——小暴露面配大包围盒是白烧。
- **连续运动与结构状态分离**：连续运动（progress/translation/scale，不改内容）留在 render 边界，结构状态
  （改内容）才走 widget 重建。手法：动画进度以 `ValueListenable` 直连自定义 `RenderObject`，监听器只更新矩阵；
  位移按物理像素 snap；几何插值每 paint 求值一次、命中测试跟随同一变换；子树保持挂载（隐藏时停 ticker 而非
  卸载）。回归 = headless 断言「60 帧动画 0 次 build / paint 计数不变」。
- **分层隔离与遮挡剔除**：含外部纹理（`TextureLayer`）的子树**永远不会被 raster cache 接纳**，混在一起会作废
  静态件的缓存键 → 近静态件（封面、背景、控制栏）必须与每帧变的层（歌词、频谱）**兄弟级隔离**；完全被不透明
  层覆盖的层不参与采样，但引擎不会替我们做，只能 `Offstage`/`Visibility`/`TickerMode` 显式隐藏。
- **审计与回归方法论**：build ≠ paint（分开计数）；`FrameTiming` 按 avg/p50/p95/p99/max 且 UI 线程 / raster
  线程 / build→raster 排队三段分开，每秒聚合、关闭时零开销；paint-only 瓶颈可能是填充率/纹理带宽，须真机
  trace；回归断言「被消除的工作量」（如手势更新后原始列表零重复读取），不依赖真机帧时间。

## 3. 可迁移项清单（全部自研实现）

| # | 机制 | 我们的落点 / 状态 |
|---|---|---|
| D1 | **测量补全**：FrameTiming 百分位分组 + build/paint 计数 + 「N 帧 0 构建」headless 回归 | `player-render-optimization.md` **P0**；2026-11-03 落地 `frame_timing_stats.dart` + `build_paint_probe.dart` + `test/frame_probe_test.dart`（探针 2026-11-18 移除，仅留 FrameTimingStats；真机基线待补）——**已落地** |
| D2 | **Retained 化** + 显式栅格化缓存 | **部分落地（D2a，2026-11-03）**：歌词墙整层档稳态逐行烘焙（`lyrics_physics_wall_bake.dart`）；逐行 Retained 与精灵图集留候选，待 P0 真机实测 |
| D3 | **玻璃共享模糊输入** | **已落地（2026-11-03）**：`GlassBlur.backdropIsBakedBlur`——停靠播放条复用壳层预烘焙模糊壁纸；动态内容的玻璃面保留真毛玻璃（剩余收益待实测） |
| D4 / D5 | **显式栅格化纪律** / **冷路径解码限流**（并发上限 2、队列排空驱动，防一屏 codec 任务打爆低端 CPU） | D4 中优先级（排查「包 `RepaintBoundary` 当缓存」的假设）；D5 低优先级（播放列表/歌手页封面滚动） |
| D6 | **遮挡显式隐藏** | **已落地（2026-11-03）**：`OffstageWhenComplete`——播放页完全展开后停绘壳层背景与停靠播放条 |
| D7 | draw call 纪律（GLES 状态重复下发） | 已有 P3（频谱单 Path）；继续避免碎 draw |

验收见 `player-render-optimization.md` §6；**D1 的测量基建是其余各项的验收前提**。

**不适用清单（防走弯路）**：引擎 fork（GLES 状态缓存、外部纹理自主 damage，也是「小 draw call 变贵」的成因，
但改引擎属非目标）、direct scanout / 硬件 overlay、per-output GBM 缓冲与 DMA-BUF 零拷贝、AOT 嵌入与
FlatBuffers 控制协议、引擎级 backdrop 缓存分组——均为合成器/引擎专属，普通 app 不可达（Dart 层等价物即 D3）。
