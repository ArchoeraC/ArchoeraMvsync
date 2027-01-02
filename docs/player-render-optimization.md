# 播放页渲染优化专项（Player Render Optimization）

> 状态：**进行中**。P0 测量基建（`frame_timing_stats.dart`）、P1（歌词缓存）、P2（背景）、P3（频谱批处理）已实现；P2b 由 [runtime-resource-optimization.md](runtime-resource-optimization.md) R1 取代；P4 字形图集 / P5 自适应画质待定。**真机基线仍待**（本机 WSL 无 GPU）。
> 目标：消除**全屏播放页**在高刷新率 / 大面积渲染下的卡顿，以**集成显卡（iGPU）为基线**（独显只作上限，不作前提）。范围：播放页三块渲染重件——**高级歌词 / 背景 / 频谱**；不含列表页、设置页。
> 关联：[architecture.md](architecture.md)、[runtime-resource-optimization.md](runtime-resource-optimization.md)、[archive/rendering-reference-research.md](archive/rendering-reference-research.md)、[archive/CROSS_PLATFORM_CAPABILITY_IMPROVEMENT.md](archive/CROSS_PLATFORM_CAPABILITY_IMPROVEMENT.md)。

## 0. TL;DR

- 卡顿集中在**全屏播放页**，是「三块独立引擎 + 大面积画布」叠加的结果，**不是 Flutter/Impeller 引擎的问题**；三块瓶颈**性质不同，必须分开优化**，不要指望一个 GLSL 方案通吃：

  | 模块 | 真正瓶颈 | 主手段 | GLSL 定位 |
  |---|---|---|---|
  | 背景（水纹/流体/模糊） | 逐像素填充率 + CPU 顶点场 | **片元着色器** | 主解 |
  | 高级歌词 | **UI 线程** `TextPainter.layout()` + 逐行 `saveLayer` | **Paragraph 缓存 + 字形图集批渲染** | 仅后处理特效 |
  | 频谱 | draw call 数量（每 bar 一次 `drawRRect`） | **批处理** | 基本不需要 |

- **渲染器（GPU）优先**：默认走 GPU；仅当 GPU 路径彻底失败（着色器编译失败、后端不支持、软件渲染）才回退 CPU，CPU 只作最后兜底而非并列选项。
- **iGPU 优先**：瓶颈是填充率 / 带宽 / overdraw，不是算力——效果层降分辨率、合并全屏 pass、只用通用着色器特性、自适应降级。**先测量再动手**：`flutter run --profile` + DevTools Timeline 区分 UI 线程 vs raster 线程，按实测排序。

## 1. 症状与初步定位

### 1.1 症状

- 全屏（尤其 2K/4K、120Hz）下播放页明显掉帧；窗口态较轻。窗口越大越重 → 与**填充率/面积**强相关，而非纯逻辑。

### 1.2 嫌疑点（待 profile 复核）

1. **背景** `app/lib/widgets/player/player_background.dart`：`ripple` 走 CPU 逐顶点涟漪场（`ripple_background.dart:376` `_computeField`），网格上限 `160×90 ≈ 14,400` 顶点（`:340`）、每顶点遍历最多 48 个涟漪（`sqrt + exp×2 + sin`，`:397-402`）→ 单帧数千万次超越函数，全在 **UI 线程**，再叠 `14px ImageFiltered` 模糊 + `ColorFiltered` 饱和 + 交叉淡入 `saveLayer` + 3× `drawVertices`；`blur` 是全屏 `sigma 45` 模糊 + 1.5 放大（`:99`），**纯填充率成本**最贵；`gradient` 近乎零成本。
2. **高级歌词** `app/lib/widgets/player/lyrics_amll/lyrics_physics_wall/lyrics_physics_wall_painter.dart`：`paint()` 对**每个可见行每帧**新建 `TextPainter` 并 `layout()`（`:51`、`_painterFor` `:96`），每行一次 `saveLayer`（`:53`），翻译行再建一个（`:72`）。
3. **频谱** `app/lib/widgets/player/spectrum_view/spectrum_view_painter.dart`：20fps 重绘（`pushIntervalMs = 50`），`bars` 模式每根 bar 一次 `drawRRect`（`:125`）；量级最小。

### 1.3 必须区分线程

- **UI 线程**贵 → 歌词排版 / 水纹 CPU 场 / 每帧 Dart 计算；**raster 线程**贵 → 全屏模糊 / `saveLayer` / 大面积绘制 / overdraw。GLSL 只解决 raster 侧，UI 侧靠缓存与批处理。

### 1.4 实测线索

- 全屏播放页 GPU 占用极高（Windows 任务管理器），与「raster / 填充率瓶颈」推断一致：最烧 GPU 的是全屏 `ImageFiltered` 模糊（`sigma 14`/`45`）、`ColorFiltered` 饱和、逐行 `saveLayer` 与 overdraw。但 GPU% 含 DWM 合成、**不能单独作结论**，判定以 DevTools raster 帧时间为准（Windows 可辅以 PresentMon/GPUView）：**GPU 路径是主线**，CPU 只在 GPU 彻底不可用时兜底（§3.3）。

## 2. 现状盘点（引擎边界）

| 引擎 | 文件 | 状态 | 备注 |
|---|---|---|---|
| 背景 | `player_background.dart` + `ripple_background.dart` / `fluid_background.dart` | 活跃 | 5 档：gradient/blur/solid/ripple/fluid |
| 高级歌词（AMLL） | `lyrics_amll/lyrics_physics_wall.dart` | 活跃 | 自研布局 + 闭式弹簧 + CustomPainter |
| 简单歌词 | `lyrics_legacy.dart` | 活跃 | 回退档 |
| 频谱 | `spectrum_view/spectrum_view_painter.dart` | 活跃 | bars/wave/waveUp |

> AMLL 引擎已有独立**布局**（`lyrics_shared/lyrics_layout.dart`）、独立**物理**（`lyrics_amll/spring.dart` 闭式解 `Spring1D`）、独立**绘制循环**（`CustomPainter` + `_Repaint` + `Ticker`）。**残血之处：把「文字」这件最贵的活外包给 `TextPainter` 每帧现排。**

## 3. 设计原则

### 3.1 三个引擎分开

- 不追求「统一渲染框架」：背景是逐像素、频谱是几何批处理、歌词是字形排版，硬凑只会三方都别扭。**只共用基建**：`FragmentProgram` 资产加载与实例缓存、性能开关、`RepaintBoundary`/图层策略、自适应画质；每块可独立开关、降级、回退。

### 3.2 iGPU 优先（硬约束）

iGPU 瓶颈 = 填充率 / 显存带宽 / overdraw。原则：

1. **效果层降分辨率**：水纹 / 模糊在 **1/2 或 1/4 分辨率**离屏纹理上算再放大合成（省 4~16×）。
2. **合并全屏 pass**：当前 `blur + saturate + ripple + darken` 是 4 遍全屏；目标压成 **1~2 遍**。
3. **限制逐像素工作量**：降涟漪数、避免逐像素重复 `exp/sin`，或把场预计算进小纹理采样。
4. **只用通用特性**：`sampler2D` + 小 uniform 数组；**不用** compute / storage buffer / 大 UBO。
5. **不依赖独显能力**：无 MSAA 高倍、无几何/网格着色器、无光追。
6. 避免高成本 `ImageFilter`：全屏 `sigma 45` 属红线级，必须降采样或改单 pass 近似。
7. **这是性能预算基线，不是「必须落在集显」**：双显卡 Intel Mac 的 GPU 选择由系统决定（§3.5）。

### 3.3 渲染器优先，CPU 仅兜底

- **默认一律走 GPU 渲染路径**（`FragmentProgram` / `drawAtlas` / 批处理）。**仅当 GPU 路径彻底失败**才回退 CPU：`FragmentProgram.fromAsset` 加载/编译失败、后端不支持该能力、软件渲染（llvmpipe / SwiftShader）。CPU 路径是**最后兜底**，不参与常规档位选择，不作为性能选项暴露给用户。
- **自适应降级**：按实测帧时间在 **GPU 路径内部**动态减档（效果分辨率、涟漪数、模糊开关），而非退回 CPU。
- 提供 `性能 / 均衡 / 画质` 档位，默认按 GPU 能力 + 帧时间自动；复用既有 `performanceMode` 开关。

### 3.4 内存预算与缓存纪律

- 目标：歌词渲染**常驻内存 ≤ ~5 MB，且与歌长无关**。
- **`ui.Paragraph` 缓存**：按**可见窗口 ± N**（约 10~20 行 + 余量）缓存，滑出即淘汰；单段约 1~3 KB，但**不做全量**，保持 O(视口)。
- **字形图集（glyph atlas）**：单张纹理，按实际唯一字形增长；优先 **R8 灰度 / SDF**，上限 ~4 MB；字号档 / 字体变化时重建（中文唯一字约 500~1500，28px 下 R8 ~1.5 MB）。
- **生命周期**：切歌（`groups` 变化）**整体失效**，不跨歌保留；`performanceMode` / 不可见时停表并可清缓存。**校验**：DevTools Memory 实测峰值与常驻。

### 3.5 macOS 后端：Impeller + Metal

> 结论：**macOS 的 Flutter UI 已经是 GPU 渲染，不需要自研 Metal 通道**（Flutter 3.50.4；3.47+ 默认 Impeller，后端即 **Metal**）。但「走 Metal」不等于「走独显」。

#### 渲染后端开关

- **契约/开关**：`app/macos/Runner/Info.plist` 显式写 `FLTEnableImpeller=true`（3.47 起默认开启；显式写 true 防止模板复制或依赖升级把 GPU 路径悄悄关掉）。
- **系统 API**：Metal。Flutter Engine 内部创建 `MTLDevice` / `MTLCommandQueue` / `CAMetalLayer` 并提交命令缓冲；应用侧**不**持有 Metal 上下文，不新增 `Metal.framework` 渲染通道（遵守 §7）。App Sandbox 不需要额外 entitlement，不要加 `com.apple.security.device.metal`。

#### 双显卡：为什么「要求独显却跑在集显上」

「用哪块 GPU」有**两层**：① **WindowServer 驱动屏幕**——由 `Info.plist` 声明 + 系统「电池 → 自动显卡切换」决定；② **Flutter 引擎渲染**——由引擎内部 `SelectMetalDevice()` 决定，**不受 plist 影响**。第 ② 层才是真正原因：Flutter macOS 嵌入层（`shell/platform/darwin/macos/framework/Source/FlutterRenderer.mm`，随 [flutter#164569](https://github.com/flutter/flutter/pull/164569) 引入）**硬编码**在 `MTLCopyAllDevices()` 里取第一个 `hasUnifiedMemory` 的设备（核显 `YES`、AMD 独显 `NO`），故双显卡 Intel Mac 永远拿到核显。

##### 开关：设置页「独立显卡加速」（三档）

| 位置 | 当前值 | 说明 |
| --- | --- | --- |
| `Info.plist` → `NSSupportsAutomaticGraphicsSwitching` | `true` | **只声明「允许自动切换」**；写 `false` 时即使选「集成显卡」系统仍保留独显驱动屏幕 |
| 设置页 → 性能 / 渲染 → **独立显卡加速** | 默认 `auto` | 存 `prefs.json` 的 `render.macos_gpu`（`auto` / `discrete` / `integrated`）；`GPUSelection.m` 在**启动时**读取，**改完需重启应用**；早期布尔键 `render.macos_discrete_gpu` 自动迁移 |
| 环境变量 `ARCHOERA_MACOS_GPU` | 未设置 | 现场 A/B 用，优先级最高：`auto` / `discrete` / `integrated`（兼容 `default` / `high-performance`） |

- **自动（默认）**：独显 Metal 能力**不低于**集显时才用独显（要求独显支持集显具备的全部 family Mac2 / Common3 / Metal3），不做降级。
- **优先独立显卡**：强制独显，**可能降级**——`Intel UHD Graphics 630` → Metal 3 / 1536 MB，`Radeon Pro 555X` → Metal 2 / 4 GB；Polaris 独显还落在 flutter#196265 的 `toByteData` 全 0 范围内。**集成显卡**：始终集显，省电优先。

##### 第 2 层：引擎设备（`GPUSelection.m`）

`app/macos/Runner/GPUSelection.m` 用 dyld 的 `__DATA,__interpose` 段在进程内替换两个 C 符号（不改引擎、不打补丁、不加新 GPU 通道）：`MTLCopyAllDevices()` 只保留高性能设备（非 `isLowPower`、非 `hasUnifiedMemory`、非 `isRemovable`）；`MTLCreateSystemDefaultDevice()` 在系统默认设备不是高性能设备时直接返回高性能设备。两端「拿不到就原样透传」，故 **Apple Silicon / 单核显 Intel**、**eGPU**（`isRemovable`，不倒退 flutter#163218）、**开关关闭**时与 Flutter 默认一致。代价：开启期间独显常开（更耗电、更热）；显示 GPU 与引擎 GPU 不同时每帧要跨 GPU 拷贝，A/B 须同时看「活动监视器 → 能耗 → 需要高性能 GPU」与 DevTools raster 帧时间，确认存在拷贝可把 `NSSupportsAutomaticGraphicsSwitching` 设为 `false`。

##### 探针与验收

- **启动探针与真机验收**：`MainFlutterWindow.swift` 用 `MTLCreateSystemDefaultDevice()` + `MTLCopyAllDevices()` 只读探测（不建 command queue），打印 `[archoera] GPU[启动]: preference=…, default=… (lowPower=…, removable=…, unified=…)`、`[archoera] GPU device: … families=… rwTex=… buf=…MB`，以及**必须出现**的 `[archoera] GPU interpose active (MTLCopyAllDevices / MTLCreateSystemDefaultDevice)`——缺这行即 dyld 未应用 interpose。真机验收：① `flutter run -d macos --verbose 2>&1 | grep -iE "impeller|metal"` 应见 `Using the Impeller rendering backend (Metal)`；② Console.app 过滤 `archoera` 应见 `preference=discrete`、`default=… lowPower=no` 与 `GPU interpose active`（选 `discrete` 却拿到 `lowPower=yes` 会打 WARNING）；③ 活动监视器「需要高性能 GPU」为「是」且 GPU 历史里独显有占用；④ DevTools 确认非软件回退；三档各跑一次 A/B。
- **守卫**：`app/test/macos_impeller_config_test.dart`（纯文本，三端 CI 可跑）断言 `FLTEnableImpeller=true`、`NSSupportsAutomaticGraphicsSwitching` 不为 `false`、Runner 的 Metal 探针与运行期监听、`GPUSelection.m` 的 interpose 段与逃生口、该文件已加入 Runner target 的 Sources 阶段（漏加 = 静默不生效），以及 Dart 偏好键与原生读取的 JSON 键完全一致。##### 核显 / 独显不是同一套 Metal 能力

能力差异（同为 Mac2 起步、独显才常见 `MTLGPUFamilyMetal3`；`maxBufferLength` / `maxThreadgroupMemoryLength` / 纹理尺寸上限各异；`readWriteTextureSupport`、`argumentBuffersSupport` 的 tier 不同）、内存模型（集显统一内存 `hasUnifiedMemory`/`isLowPower`，独显独立显存 `recommendedMaxWorkingSetSize`）、生命周期（`MTLTexture` / 管线绑定 device，**不能跨设备复用**，shader 按设备编译）都不同，故**选设备有门槛**：只强选满足 `MTLGPUFamilyMac2` 的高性能设备，`auto` 档还要求独显支持集显具备的**全部** family（`ArchoeraSupportsAllFamilies`），首次选设备打印 `families=Mac2,Metal3 rwTex=tier2 argBuf=tier2 buf=…MB tgMem=…KB`。

- **读回兜底**：`Image.toByteData` 在部分 AMD 独显上会全 0（flutter#196265、flutter#195402 缺 `synchronizeResource`）。`lib/services/render/gpu_readback.dart` 的 `isBlankReadback()` 用「全 0（含 alpha）」与「真正的纯黑封面（alpha=255）」区分，封面取色 / 亮度采样 / 流体背景三条链路均已接线（失败时回退默认主色 / 保留用户遮罩 / 退回非流体背景）；`FragmentProgram`（水纹 / 流体）在独显上编译失败时回退阶梯继续生效。

#### x86_64（Intel Mac）补充

- **同一套路径**：`FLTEnableImpeller` 与 Metal 后端架构无关，不需要第二份 plist 或架构分支（部署目标 macOS 14.0）。
- **已知风险与打包**：Flutter 对 Intel Mac 进入维护 / 弃用窗口；Impeller 仍有已登记问题（图片网格滚动整窗闪烁 flutter#191538、eGPU 崩溃 flutter#163218），发版前必须真机冒烟（全屏播放页 / 图片网格滚动 / 歌词滚动），出现 Impeller 专属问题时临时把该构建的 `FLTEnableImpeller` 设为 `false` 止损（会回退软件渲染，不能作为默认）。`packaging/macos/build-release.sh --arch x86_64` 已有架构守卫；GPU 配置不改变 Mach-O 架构，也不需要额外框架链接（Swift `import Metal` 自动链接）。

## 4. 分模块方案

### 4.1 背景 → `FragmentProgram`（主解，P2 已实现）

- `app/shaders/ripple.frag`：**单 pass** 完成折射 + 饱和 + 波峰高光/波谷压暗 + 压暗；`pubspec.yaml` 增 `flutter: shaders:`；`RippleShaderLoader` 启动 `FragmentProgram.fromAsset` 并缓存 `FragmentShader`（`app/lib/widgets/player/ripple_shader.dart`）。Uniforms 扁平布局（`RippleUniforms`，含与 `ripple.frag` 一致性的单元测试）：`uSize`、`uDarken`、`uSaturation`、`uImgAspect`、`uMix`、`uRipples[48]`（x,y,radius,amp）、`uSeeds[48]`、`uCount`；sampler：`uCoverFrom`/`uCoverTo`。
- **封面模糊/饱和预烘焙一次**（Dart 离屏，封面变更时重做），取代原先**每帧全屏 `ImageFiltered` 模糊**——P2 的最大 raster 收益；`saturate/darken` 已并入 shader，交叉淡入以 `uMix` 混合两纹理仍为单 pass。不变量：涟漪随机序列、生命周期、速度、间距、交叉淡入与上游一致。**加载失败**（或 `flutter test` 软件渲染）→ 回退 `_RipplePainter`（CPU 网格折射）。
- ⚠ **实测（Intel Raptor Lake-S UHD 核显，Mesa/Impeller GLES）**：全分辨率逐像素 48 涟漪的着色器**远超帧预算**。**故默认关闭着色器路径**（`kEnableRippleShader = false`），改走优化后的 CPU 网格：封面模糊/饱和预烘焙一次；涟漪场**逐顶点 `|dw|>0.5` 裁剪 + 每涟漪预计算 amp**。
- **P2b（→ 由 R1 取代）**：原为「低分辨率（1/2~1/6）离屏降采样」，现升级为 `runtime-resource-optimization.md` §4.1 的 **R1**——「静态层缓存一次 + 动态层只画损伤区 + 降采样」（选型见该文 §8.1）。重开 `kEnableRippleShader` 由 R1 实测决定。
- **`blur` 档同样预烘焙一次**：原用 `ColorFiltered(ImageFiltered(blur σ=45))` 实时包裹封面，每帧全屏重算高斯；现改为 `BlurredCover` 在封面/尺寸变化时把「cover 适配 → 放大 1.5 → 模糊 → 饱和」**烘焙成一张 `ui.Image`**（长边封顶 2048），每帧只 `RawImage` 贴图；切歌仍保留两层交叉淡入。实时滤镜仅在烘焙不可用（软渲染 / `toImageSync` 失败）时回退。

### 4.1b 流体背景（对齐上游 AMLL `MeshGradientRenderer`，P2 已实现）

上游 SPlayer-Next 的 `playerBgType: 'animation'` 是 AMLL 的 WebGL 网格渐变（Hermite 控制点形变封面 + 片元旋转/缩放/dither/晕影 + 切歌 alpha 0→1.1 交叉淡入）。Flutter 端落法：

- **Hermite 形变一次性烘焙为位移贴图**（`fluid_mesh.dart`）：`buildFluidWarpMesh` 逐行照搬上游 `updateMesh`（含 gl-matrix 列主序矩阵与 5 组预设 / `cp-generate` 随机生成），把「未 aspect 校正的 NDC `pos` → 纹理坐标 `v_uv`」前向栅格化进 `drawVertices`（顶点色 = RG 存 `v_uv`，`BlendMode.dst`），`Picture.toImageSync` 出图；**每首歌只烘焙一次**（`512×512`，subdiv=50）。
- **片元单 pass**（`app/shaders/fluid.frag`）：屏幕 uv → **逆 aspect** → 查位移图得 `v_uv` → 旋转/缩放 → **镜像重复**采封面 → 音量 alpha/晕影/dither → 预乘输出。uniform 扁平布局 `FluidUniforms`（uSize/uAspect/uVolume/uSinAngle/uCosAngle/uAlpha，sampler uWarp/uCover）。⚠️ **两张采样纹理都必须显式 `FilterQuality.low`**：`setImageSampler` 默认 `FilterQuality.none`（最近邻）会把 32×32 封面与位移贴图放大成色块/折线；上游 WebGL 均为 `LINEAR`。
- **封面预烘焙**（`fluid_cover.dart`）：封面压到 32×32 → 上游四步色调（对比度 0.4 → 饱和 3.0 → 对比度 1.7 → 亮度 0.75，合并成**单个颜色矩阵**）→ `blurImage(radius=2, quality=4)`，纯 CPU 字节运算、可单测。
- **多状态与设置项**：每个曲目状态持有（位移图, 封面）与 alpha，按序叠加绘制（引擎会**拷贝** uniforms，复用同一 `FragmentShader` 安全），旧状态在新状态 alpha 达 1.1 后释放；`player.playerBg*` → 流速（0.1~10，默认 4）/ 渲染比例（0.5~2，默认 0.5，尺寸按 **逻辑像素 × DPR × scale**）/ 帧率上限（24~120，默认 30）/ 暂停冻结 / 低频节拍脉动（`getBassPulse` 80~180Hz + attack/decay 平滑），性能模式停表。**回退**：着色器不可用 / `ARCHOERA_FLUID_SHADER=0` / 位移图烘焙失败 / 软渲染 → 「预烘焙封面直铺」，不崩不空。

### 4.2 高级歌词 → 字形引擎（不上 GLSL 做排版）

1. **Paragraph 缓存 + 去 `saveLayer`（P1，收益最大、不需 shader）**：每行/每片段用 `ui.ParagraphBuilder` 建 `ui.Paragraph` 并缓存（文本/字号/字体/宽度变才重建，**按可见窗口 ± N（§3.4），非全量**）；逐字进度只改颜色不再 `layout`；去掉逐行 `saveLayer`（alpha 写进 `TextStyle.color`），缩放用 `canvas.scale`。
2. **逐字符精灵图集批渲染（变体 A，P4 待实测后定）**：`dart:ui` 只暴露**字符**包围盒（`Paragraph.getBoxesForRange`）、**不暴露字形 ID/位置**，故无法做真正的 glyph 级图集；可行替代是每个唯一字符渲成精灵（`ui.Paragraph` → `toImage`）缓存，用 `Canvas.drawAtlas` 逐字 `Color` 批量画完整行（代价：无连字、组合字符/RTL 边缘复杂）。因 **P1 已消除每帧 shaping 与 `saveLayer`**，残留仅 ~15 次 `drawParagraph` + 活跃行 1 次 shaping/帧 → 边际收益小，结论：**先由 P1–P3 实测决定是否需要 P4**（§6.1）。
3. **后处理（可选，GLSL 的正确落点）**：glow / blur / 色散等逐像素效果对**已合成的歌词图层纹理**做 `FragmentProgram`，半分辨率、单 pass。
4. **简单引擎 `LyricsLegacy`（默认档）已重写**：自绘视口 + 线性滚动（单 `AnimationController`，换行恒速约 0.34 px/ms，大幅 seek 直接吸附）；只构建视口 ± 一屏的行，行高 `TextPainter` 实测并缓存，位置 tick（~20Hz）**0 次排版**；逐字歌词按片段时长连续扫亮；上下渐隐直接乘进行颜色（零离屏层）。回归：`lyrics_legacy_test`。
5. **歌词上下渐隐 / 全屏封面右缘渗入：保持 `ShaderMask`（dstIn）**。「`RepaintBoundary` + dstOut 叠加」在软件光栅下逐像素等价、测试通过，但**真机上 dstOut 未被边界隔离，把歌词列下层页面背景擦成深色块**，已回退——跨图层混合模式的等价性不能只靠软件光栅像素测试验证。

#### 4.2b 表现层：AMLL 效果对齐

P1 只解决了「排版权」成本；**观感**靠本轮补齐（AMLL 是 DOM + Web Animations，逐 `<span>` 可独立变换），逐条对齐清单与成本见 [lyrics-amll-alignment.md](lyrics-amll-alignment.md) §2 / §3。要点：

- **时钟与逐字**：`lyrics_shared/lyrics_clock.dart` 以 ~20Hz 位置事件外推（上限 150ms）；`lyrics_fragment_render.dart` 用整行段落取逐字盒 + 逐字左对齐小段落（缓存），未唱 α0.4 → 已唱 α1.0 的 dstIn 渐变遮罩做羽化扫亮，每帧仅激活行 1 层 `saveLayer`。
- **景深与逐词动画**：非激活行「整层一次 + 1/4 重采样」（可切逐行 σ=`min(5,1+距离)`）+ 弹簧化 `scale 0.97` + 距离透明度，帧预算守卫自动降级；`lyrics_word_anim.dart` 的 float/emphasize 脉冲复用预渲染段落（0 段/帧，辉光已停用）。
- **其余**：间奏仅 `computeLyricsInterludes` 识别 ≥7s 空隙（**三点等待动画已移除**）；背景人声行 0.7× 字号 / 0.4 透明度 / 0.4× 行距挂在上一行下方；`kLyricLineHeightEm 1.2` + `kLyricLineGapEm 1.0`；`spring_policy.dart` 按行间隔自适应（170~220，ζ≈1.1 不过冲）；音译走 `LyricGroup.romaji` + `showRomanization`，绘制在译文**之上**。
- **视口窗口化与失焦守卫**：只有视口 ± 自适应余量内的行参与弹簧/过渡（窗口外 `park()`），成本从 **O(歌长) → O(视口)**；`LyricsBlurBudget` 连续多帧「光栅超 14ms 且 UI 线程正常」即 latch 成关闭失焦（§4.2.1）。

- **性能纪律**：所有效果都受 `animate`（性能模式）与 `amll.enableBlur` / `amll.enableScale` 开关约束；性能模式下直接吸附目标值、无 ticker。

### 4.2c 整层档稳态烘焙（D2a）

> 思路参考外部合成器渲染调研的「显式栅格化」纪律（Impeller GLES 下 raster cache 关闭）与「模糊成本 = 离屏层数 × 像素量」结论；出处与许可边界见 [archive/rendering-reference-research.md](archive/rendering-reference-research.md) D2/D4。

**问题**：整层档（默认）每帧「整层 saveLayer（物理分辨率离屏 target）→ compose 滤镜链」并重放全部非激活行段落，但稳态下非激活外观**完全不变**。

**方案**（`lyrics_physics_wall_bake.dart` `_WallBake`）：

1. **稳态判定与逐行烘焙**：非激活外观静止（`staticIdle`）+ 整层强度已落定（`blurStrengthSettled`）+ 激活外观完整（fade==1）+ 缩放终值时，每静态行走「行内容**物理分辨率**栅格 → 双线性降采样到 1/4 逻辑网格 → blur(σ·k) → 存 1/4 小图」；单行全分辨率中间图随建随弃，**不做整墙全分辨率中间图**（4K ~75MB，红线）。常驻内存 ≈ 视口/16（1080p≈0.5MB、4K≈2MB）；**缓存与位置无关**（y / 激活行 / 淡入权重都在绘制时应用），换行/滚动**不使缓存失效**。
2. **稳态与过渡帧**：稳态逐行 `drawImageRect` 贴图 + 激活行（clipRect 替代 α=1 的 saveLayer），整层高斯 saveLayer 与全部非激活段落重放消失；过渡帧（换行级联/悬停/seek/浏览）**基座同样复用烘焙图**（贴图跟随 y，激活外观仍逐帧重绘），仅在强度动画中回退逐行统一 σ 高斯。观感等价实测：过渡帧「缓存贴图 vs 逐行高斯」mean 差 **1.20**/255、高差像素 **0.50%**。
3. **失效判定 = 样式键**：只含**影响非激活外观**的量（行内容/样式、字号/字重/字体、颜色、行高、σ、缩放终值、DPR），不含 y / 激活行 / 淡入权重 / 可见集合。**烘焙摊帧**：绘制路径**只查不烘**（`lookup`），缺失的行本帧回退逐行高斯；稳态帧用 `prefetchOne` 每帧最多烘 1 张，预取视口上下各 2 行；逐行档 / 轻量档 / 关闭档不烘焙。

**观感变化（需在发版说明注明）**：旧整层滤镜链在 Impeller 下**带各向异性拖影伪影、等效模糊约 3× 于设计值**；现统一为**干净的 σ=4 单峰高斯**（对齐 AMLL 设计值）。标定：旧链 vs 干净高斯逐像素 mean 差 2.89、>32/255 像素 3.57%（无法复刻旧伪影，故放弃「逐像素复刻」）。

**验收（`test/lyrics_bake_test.dart`，headless 可复现）**：稳态帧走烘焙贴图（`debugBakeActive()`）；换行过渡回退逐行、收敛后恢复；观感等价（统计口径）：烘焙贴图帧 vs 过渡逐行帧 mean 差 ≤ 8/255 实测 **0.98~1.18**、高差(>32)像素 ≤10% 实测 **0.35%**；既有歌词墙回归全绿。**真机验证（待办）**：带 GPU 的 Windows/Linux 上 A/B（`ARCHOERA_LYRICS_BLUR=panel` + 烘焙开关）确认帧时间与观感；弱机确认 LyricsBlurBudget 行为不变。

### 4.2d 上下渐隐：逐行 alpha（默认）vs ShaderMask

**问题与结论**：歌词列上下渐隐用外层 `ShaderMask`（dstIn）每帧对**歌词列面积**建一次离屏层，全屏封面右缘渗入是第二处同类开销——这两处是播放页里仅剩的「每帧 × 面积」离屏层，故默认改为 `wall`（逐行 alpha，零离屏层）。等价性实测（400×500、默认字号、`test/lyrics_edge_fade_test.dart`）：逐行 vs `ShaderMask` **mean 0.07/255、最大差 9/255、>32 像素 0%**，差异只在最上/最下 1~2 行的行内梯度。

**开关**：设置页「性能 / 渲染 → 歌词边缘渐隐」（偏好键 `render.lyricsEdgeFade`，默认 `wall`，可切「逐行 / 遮罩 / 关闭」）。环境变量 `ARCHOERA_LYRICS_FADE` 优先级更高：

```bash
ARCHOERA_LYRICS_FADE=wall     # 默认：逐行 alpha（amll 与 legacy 引擎都支持）
ARCHOERA_LYRICS_FADE=shader   # 回退：外层 ShaderMask（任意引擎都正确）
ARCHOERA_LYRICS_FADE=off      # 不渐隐（仅诊断，会露硬边）
ARCHOERA_COVER_MASK=off       # 跳过全屏封面右缘渗入遮罩（仅诊断，会露硬边）
```

- `wall` 由两种墙体（`AmllPhysicsWall.edgeFade` / `LyricsWall.edgeFade`）与 `LyricsLegacy.fadeEdges` 驱动：每行按**行块外缘**（`lyricsRowEdgeAlpha(top, bottom)`，取上下缘曲线较小值）乘进基础层/激活层透明度（贴图路径乘 `Paint.color` alpha，与位置无关缓存天然兼容）；**部分越出视口的行直接隐藏**（alpha=0）——被视口裁掉一半的行不再以非零 alpha 露出被硬切一半的字形，完整进入视口后再从 0 平滑淡入。曲线与 `LyricsEdgeFade` 的停点逐段一致（`test/lyrics_edge_fade_test.dart` 断言停点、夹紧、中段恒 1、越界行隐藏）。`legacy` 默认也走逐行（`ListenableBuilder` 监听滚动重建可见行），不再套外层 `ShaderMask`。

**成本模型（为什么全屏才严重）**：

| 元素 | 每帧成本 |
|---|---|
| 歌词墙稳态（烘焙） | 可见行数 × 行贴图面积 ≈ 视口/16 的采样 + 一次填充 |
| 歌词渐隐 | 默认 `wall` 0（逐行 alpha 乘进绘制颜色）；`shader` 回退为歌词列面积 × 2 |
| 封面渗入 `ShaderMask` | 封面面板面积 × 2 |
| 背景 / 频谱 | 背景（gradient/blur 烘焙）1 次全屏贴图；频谱 90px 高条带按帧步长重绘 |

窗口态下 `ShaderMask` 面积只有全屏的 1/4~1/16，「窗口看着没事、全屏极为严重」正是它们的特征；封面遮罩可用 `ARCHOERA_COVER_MASK=off` 单独测占比（下一步候选见 §5.1）。

### 4.2.1 失焦策略基准与选择

**动机与方法**：对齐 AMLL 的「除高亮行外全模糊」后真机明显卡顿，失焦又是本引擎唯一的重光栅项，故先量成本。方法（任意机器可复现、不需 GUI）：`flutter test` 里录制同一场景的 `Picture`，`await picture.toImage(900, 600)` 真栅格化并计时；场景 = 26 行、字号 44、连续滚动（每帧 1.6px，保证不复用缓存）。**环境**：本机 WSL、**无 GPU 节点**（`/dev/dri` 不存在）、软件光栅（llvmpipe），即**最坏情况**；绝对值不代表独显机器，但「层数/像素量决定成本」的排序通用。

| 策略 | p50 ms/帧 | 相对无失焦 |
|---|---|---|
| 无失焦 | **6.3** | 1.0× |
| 逐行 bounded blur（旧默认 σ=0.5×(1+d)）/ σ 再减半 / @1/4 | 28.5 / 49.7 / 24.5 | 4.5× / 7.9× / 3.9× |
| 整层一次 blur σ=1.5 @1/1 / @1/2 | 39.4 / 23.3 | 6.3× / 3.7× |
| **整层一次 blur @1/4（现行默认）** | **16.2** | **2.6×** |
| 整层一次 blur @1/8 / σ=2.5（AMLL 上限）@1/4 | 14.7 / 16.5 | 2.3× / 2.6× |
| 零高斯「假失焦」（缩放+透明重绘） | 7.7 | 1.2× |

**结论**：① 成本由**离屏层数 × 模糊像素量**主导，**σ 影响很小**（16.2 vs 16.5；更小的 σ 因算法分支反而更慢）→「把 σ 调到 AMLL 原值」几乎免费；② 「整层一次」在 1/1 下**不比逐行便宜**，只有**降采样**后才赢；③ 故 `auto`（默认）/`fast` 档都走 `panel`（整层 + 1/4 重采样，`ImageFilter.compose` + `ImageFilter.matrix`，**不产生纹理缓存、不占显存**），要上游半径梯度可选 `quality`（逐行），弱机可选零高斯 `lite`，用户也可直接 `off`；④ 再往下（@1/8）收益递减且过糊。

**真机确认方式**：设置里选档位（`amll.blurQuality`），或诊断用 `ARCHOERA_LYRICS_BLUR=perline|panel|off` 启动 A/B（显式指定会禁用自动降级）。⚠ 待办：在带 GPU 的 Windows/Linux 真机上复测（Impeller 的 blur 实现与 Skia 不同，见 flutter#191207）。

### 4.3 频谱 → 批处理（P3 已实现）

> **v2**：频谱分析整体下沉引擎（[`spectrum-analyzer.md`](spectrum-analyzer.md)），UI 只做事件接收 + 插值/显示平滑/绘制，不再拉 PCM/调 FFI；本节 P3 的单 Path 批处理与画笔渐隐继续有效。

- FFT 平滑仍在 CPU（廉价，且需跨帧状态）；`bars`：所有柱子合成**单个 `Path`（多个 RRect）一次性 `drawPath`**，替代 N 次 `drawRRect`，保留圆角与几何；横向渐隐从 widget 侧 `ShaderMask`（离屏层）**并入画笔 `LinearGradient` shader**，去掉一次合成 pass，`wave`/`waveUp` 同样改用该画笔 shader；重绘频率维持插值所需的每帧。

### 4.4 共用基建

- `FragmentProgram` 加载 + `FragmentShader` 实例缓存（背景、歌词后处理共用）；统一性能开关与「不可见即停表」；统一 `RepaintBoundary`/图层隔离策略；帧测量基建 `frame_timing_stats.dart`（分位数分组）留存 `FrameTimingStats` 作为基线来源。
- **共享模糊输入（D3）**：`GlassBlur.backdropIsBakedBlur`——面板背后只有预烘焙模糊背景且无动态内容穿过时免掉 `BackdropFilter`（对已模糊图再做 σ16 高斯近乎无差，却每帧付整条离屏 pass）。**落点：停靠播放条**（细条 82px / 整条填充 60px，`player_bar_sections.dart`）；悬浮播放条 / 搜索下拉 / 队列面板 / 登录弹窗**保留真毛玻璃**。
- **遮挡显式隐藏（D6）**：`/player` 路由是 `opaque: false`，播放页完全展开后壳层仍会被绘制；用 `OffstageWhenComplete`（`widgets/common/offstage_when_complete.dart`）在路由动画完成（≥0.999）后停绘壳层背景与停靠播放条、**保留 element/state**（返回无重建闪烁），收起过渡期间自动恢复。播放条另有 120ms 让出相位（`PlayerBarExitTransition`）：条本体只做 paint 级位移 + 透明度；内容层底部让位（`PlayerBarDockInset`）只在播放条显隐（300ms）与播放页进出（120ms）期间发生。
- 统一自适应画质控制器（帧时间滑动窗口 → 档位）：**首个落地是歌词失焦**（`lyrics_blur_budget.dart`，§4.2.1），后续频谱/背景可复用同一守卫。

## 5. 阶段计划（可验收）

| 阶段 | 内容 | 验收 |
|---|---|---|
| **P0 部分✅** | `FrameTimingStats`（build/raster/队列/vsync 分组，avg/p50/p95/p99/max，环形 600 帧）；FPS 浮层显示 UI/R/队列 p50/p95。**真机 profile 基线仍待**（全屏 2K/4K、120Hz） | 基线与瓶颈归属报告 |
| **P1 ✅** | 歌词：Paragraph 缓存（可见窗口）+ 去 `saveLayer` | UI 线程帧时间显著下降；回归全绿；内存符合 §3.4 |
| **P2 ✅** | 背景：`FragmentProgram`（单 pass + 封面模糊预烘焙；CPU 仅失败兜底） | 四后端（SKSL/GLES3/Vulkan/Metal）编译通过；CPU 回退可用；三端待真机 |
| **P2b** | 半分辨率离屏降采样（仅当实测 iGPU 仍不足）→ 由 R1 取代 | 帧时间进一步下降、视觉可接受 |
| **P3 ✅** | 频谱：单 Path 批量 + 渐隐并入画笔 | 无 `ShaderMask` 离屏层；三样式冒烟绿 |
| **P4** | 逐字符精灵图集（公开 API 限制，§4.2；待实测后定） | 歌词区 UI 线程≈常数 |
| **P5 部分✅** | `QualityGovernor`：涟漪/流体 `renderScale` 按档位降采样、频谱降重绘频率（不关闭），默认开启；歌词失焦仍由 `LyricsBlurBudget` 守卫。**真机验证待做** | 弱机自动降档 |
| **P6 ✅（配置）** | macOS：Impeller（Metal）+ 显卡三档（自动 / 优先独显 / 集成） | `FLTEnableImpeller=true`；`render.macos_gpu` → `GPUSelection.m` dyld interpose 覆盖引擎硬编码的「优先集显」（flutter#164569）；能力日志 + `MTLGPUFamilyMac2` 门槛 + `ARCHOERA_MACOS_GPU` 逃生口；AMD 独显 `toByteData` 全 0 三处兜底；Runner 探针 + 换屏监听；`macos_impeller_config_test.dart` 守卫；真机三档 A/B 待跑 |

> 顺序原则：**先 P1（收益最大且不依赖渲染后端）→ 再 P2**；P3 随时可插；P4/P5 视 P1/P2 后剩余瓶颈决定。

### 5.1 补充候选（源自外部合成器渲染调研）

> 来源与许可证边界见 [archive/rendering-reference-research.md](archive/rendering-reference-research.md)（参考项目 GPL-3.0：只借鉴思想/方法/实测结论，**自研实现，不抄代码、不照搬命名**；项目名称仅登记于 `acknowledgements.md`）。均为**候选**，排期由 P0 实测决定。

| 项 | 内容 | 对应调研条目 |
|---|---|---|
| **P0 补全** | 帧指标分组（UI / raster / build→raster 排队三段）+ build/paint 计数（**build ≠ paint**）+「N 帧 0 构建 / paint 计数不变」headless 回归；空闲零开销 | D1 |
| **P-R（Retained 化）** | **部分✅（D2a）**：整层档稳态烘焙已实现（`lyrics_physics_wall_bake.dart`）。**观感有变化**（旧链 ~3× 过模糊 → 干净 σ4），发版需注明。剩余：逐行档烘焙、逐行 Retained 化（ValueListenable 直连变换）视 P0 真机实测决定 | D2/D4 |
| **P-Mask（封面渗入烘焙）** | 全屏封面「图片 + 右缘遮罩」一次性烘焙成 `ui.Image`（长边封顶 2048，失败回退 `ShaderMask`），去掉每帧封面面板面积的离屏层；先用 `ARCHOERA_COVER_MASK=off` 测占比（§4.2d） | D4 |
| **P-G（玻璃共享输入）** | **✅**：`GlassBlur.backdropIsBakedBlur`——背后只有预烘焙模糊背景的面板免 `BackdropFilter`；落点为停靠播放条 | D3 |
| **P-Cover（封面限流）** | 列表封面解码并发上限 ~2 的队列调度，平滑冷启动尖峰 | D5 |
| **纪律修正** | 「包 `RepaintBoundary` = 已缓存」在 Impeller GLES 下不成立（raster cache 关闭）；需缓存处一律显式栅格化 | D1 |

## 6. 验收与测试

- **性能**：目标机含 **iGPU**（Intel UHD/Iris、AMD Vega、Apple 集显）与软件渲染（llvmpipe）；全屏播放页在 60Hz 达帧预算、条件允许时 120Hz；用 Timeline 帧时间而非肉眼。
- **内存**：歌词相关常驻峰值符合 §3.4 预算（DevTools Memory 实测）。
- **正确性**：涟漪随机序列/生命周期/速度与上游一致；歌词高亮/锚点/seek 行为不回退（`test/amll_physics_wall_test.dart`、`test/lyrics_legacy_test.dart`）。
- **回退与跨端**：`FragmentProgram` 不可用 / 软渲染时功能与观感可用；Linux / Windows / macOS 三端视觉一致，Windows 注意 Impeller/ANGLE 后端差异与老 iGPU 驱动。
- **CI**：`dart analyze lib` 0 issue、`flutter test` 全绿（既有网络/凭据用例除外）。

### 6.1 P1–P3 测量方法（决定是否做 P4 / P2b）

1. 用 **profile/release 包**运行（`flutter run --profile` 或已打包产物）；全屏播放页、2K/4K、120Hz（若有）。
2. DevTools **Performance** 分别记录 **UI 线程**与 **raster 线程**帧时间：UI 高 → 歌词/水纹 CPU；raster 高 → 填充率/模糊。
3. **A/B 对照**（设置 → 播放）：背景 `ripple`（GPU shader）↔ `blur`/`solid`；开关 `performanceMode`；歌词引擎 `wall` / `amll` / `legacy`；频谱开/关。GPU 占用看 Windows 任务管理器（辅以 PresentMon/GPUView）或 Linux `intel_gpu_top`/`radeontop`。
4. 内存：DevTools **Memory**，看歌词段落缓存常驻是否随视口有界、切歌后回落（§3.4）。
5. 结论分派：歌词 UI 仍高 → 做 **P4**；raster 仍高（iGPU）→ 做 **P2b 半分辨率**；均达标 → **P5 自适应画质**收尾。

## 7. 非目标

- 不手写跨平台渲染框架；不改 Flutter/Impeller 引擎。
- 不为整屏 UI 引入 FFI + 原生 GPU（Vulkan/Metal/D3D）通道——除非某单一特效用着色器确实做不到。
- 不追求独显专属效果；不以「上独显才流畅」为前提。

## 8. 开放问题（待定）

1. ~~是否新增 `player.effectQuality` 偏好~~ → 移交 [runtime-resource-optimization.md](runtime-resource-optimization.md) §8.4。
2. ~~背景 `blur` 档是否并入 ripple~~ → **已定**：`ripple` 叠在模糊封面（`_BlurredCover`）之上，与 `blur` 档共用基座（`player_background.dart`）。
3. 歌词后处理（glow/blur）是否在 P4 之后才评估？
4. iGPU 目标基线机型/分辨率/刷新率清单（用于 P0/R0 基线）。
5. ~~帧时间自适应降级是否做成全局服务~~ → 移交 [runtime-resource-optimization.md](runtime-resource-optimization.md) §4.5。
