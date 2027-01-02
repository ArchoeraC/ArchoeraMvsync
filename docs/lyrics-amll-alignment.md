# 歌词表现层：AMLL 效果对齐（Lyrics AMLL Alignment）

> 状态：**已实现**。AMLL 仅作**观感参考**：不沿用其算法、数据结构与接口。
> 范围：歌词墙引擎（`lyrics.engine = 'wall' / 'amll'`）的**表现层**——时钟、扫亮、景深、逐词动画、间奏识别、背景人声行；另含隐藏已唱行、水平对齐、边缘渐隐与稳态烘焙。`amll` 为旧实现（观感参考），`wall` 为四层重写引擎（见 §9）。间奏三点等待动画已移除（间奏期间不点亮任何行、锚点停在间奏前一行）。
> 上游参考：`amll-dev/applemusic-like-lyrics`（`packages/core/src/lyric-player`，AGPL-3.0-only；本项目为 Dart 衍生实现，随本项目以 AGPL-3.0 分发，保留上游版权声明与修改说明）。
> 关联：[player-render-optimization.md](player-render-optimization.md) §4.2 / §4.2b、[architecture.md](architecture.md) §10.2。

> **维护原则**：AMLL 不是实现或接口基线，底层算法、数据结构、缓存策略、时钟/调度实现与对外接口都可整体替换；重构后须保留本文记录的全部增强（逐字提前换行、高速换行刚性滚动、滚动预滚、视口窗口与 `park()`、失焦档位/自动降级、边缘渐隐、隐藏已唱行、水平对齐、悬停与手动浏览、`lite` 轻量档、稳态烘焙等），以「观感不倒退」为验收标准：跑 §6 回归测试与 `docs/player-render-optimization.md` §4.2 的基准；有意改变观感/常量时同步更新本文条目与理由，不允许只改代码、文档漂移。

## 1. 为什么做

引擎骨架与 AMLL 同源（闭式弹簧 `solveSpring`、锚点/高亮分离、级联 50ms/1.05 衰减、掩码式高亮思路），但**表现层几乎全缺**。AMLL 是 DOM 结构，每个字/词一个 `<span>`，可逐字独立 `transform` / `text-shadow`、用 CSS `mask-image` 做**羽化渐变扫亮**、对整行 `filter: blur()` 做景深；`ui.Paragraph` 做不到逐 run 变换、也不能给文字直接加 `ImageFilter`，故这些效果需要重新设计实现方式（见 §3）。

## 2. 对齐清单

> 本表说明**观感目标**；不要求沿用 AMLL 的实现方式或接口。

| AMLL | 我们 | 文件 |
|---|---|---|
| rAF 每帧驱动 `currentTime` | `LyricsClock`：事件位置 + vsync 外推（上限 150ms） | `lyrics_shared/lyrics_clock.dart` |
| `mask-image` 渐变扫亮（未唱 .4 / 已唱 1.0，羽化 `wordFadeWidth×字高`） | 逐字 `dstIn` 线性渐变遮罩 | `lyrics_fragment_render.dart` + painter |
| 非激活行 `blur(1+distance)` + `scale .97` + opacity | 指数平滑的 `_blur` / `_scale` / `_fade`（无逐行弹簧对象） | `lyrics_physics_wall_state.dart` |
| `float` 每词 0→-0.05em（BG ×2）、`emphasize` 长音脉冲 + 白辉光 + 缩放 + 推挤 + bob | `resolveWordAnim` 的 `dy`；同参数，辉光**已停用**（不复用 `ui.TextStyle.shadows`，避免逐帧重建阴影段落），缩放/推挤/bob 保留 | `lyrics_word_anim.dart` + painter |
| `interlude-dots`（≥7s 空隙）、`isBG` 背景人声 | 仅保留 `computeLyricsInterludes`（锚点/高亮），**三点等待动画已删除**；`LyricGroup.isBG`（解析期剥离括号） | `lyrics_shared/lyrics_interludes.dart` / `services/lyrics/lyric_line.dart` |
| `cubic-bezier` 手搓缓动、`getPosYSpringPolicy` 自适应弹簧 | `cubicBezier` / `empathEasing`；`resolvePosYSpringPolicy` | `curves.dart` / `spring_policy.dart` |
| `.lyricLineWrapper` 排版度量（`line-height:1.2` + `padding:.4em`；主子行块级堆叠、无 flex gap） | `kLyricLineHeightEm=1.2` / `kLyricLineGapEm=1.0` / `kLyricTranslationGapEm=0` | `lyrics_layout.dart` |
| `LayoutReason`（只有 PlaybackTick 带级联；`snapPosY` 仅连续拖拽）、`resetPosition` 整墙飞入 | `_maybeRetarget(stagger:/snapNow:)` + 触摸拖拽跟手；`_flyIn` 新歌/首帧把各行放到视口下方再由弹簧归位 | `lyrics_physics_wall_state.dart` |
| 音译（罗马音）小字 + `showRomanization` | **译文在上、音译在下**，对齐 AMLL 子节点顺序 | `lyric_line.dart` / `lyrics_layout.dart` / painter |
| 隐藏已唱行、水平对齐（居中/靠左/靠右） | `amll.hidePassed`：激活行之前的行整行不绘制，无激活行（前奏/间奏/末尾）时边界取「锚点 + 1」；`textAlign` 由布局注册表声明（默认居中；poster/vutron 靠左），段落与逐字盒同源 | `lyrics_physics_wall_painter.dart` / `lyrics_physics_wall.dart` / `pages/player/layouts` |

### 2.1 关键常量（与上游一致）

- 未唱 / 已唱透明度：**0.4 / 1.0**（`--dark-mask-alpha` / `--bright-mask-alpha`）。羽化宽度：`wordFadeWidth(默认 0.5) × 字号`。
- 时钟外推上限：**150ms**（上游 `MAX_FRAME_DELTA` 100ms 的同量级取值）。
- 间奏最小空隙：**7000ms**；间奏期间不点亮任何行、锚点停在间奏前一行（§3.5 与 `lyrics_shared/lyrics_interludes.dart`）。
- 长音强调门槛：时长 ≥1000ms（CJK 不限字数；拉丁词 2~7 字符）；末词 `amount×1.6 / blur×1.5 / du×1.2`。
- 级联：`kCascadeStepMs = 50`、`baseDelay /= 1.05`。

## 3. 实现要点

### 3.1 逐字渲染（`lyrics_fragment_render.dart`）

`ui.Paragraph` 不能逐 run 变换，所以：① 先按整行文本排一个**居中**「布局段落」，`getBoxesForRange`（`BoxHeightStyle.max`）取每个字/词在段落内的盒——自动换行、居中、shaping 全由它决定；② 每个字/词另排一个**左对齐**小段落，绘制时放到对应盒的原点，因此可单独平移/缩放/加辉光。「居中」只是默认值：布局段落、逐字盒、译文/音译都按 `AmllPhysicsWall.textAlign` 生成（`poster` / `vutron` 声明靠左），缓存键含对齐值；对齐只影响水平排布，行高与纵向锚定不重算。按行缓存（键含文本/字体/字号/字重/宽度/颜色），只保留「激活行 + 淡出中的上一激活行」（`LyricsFragmentCache.pruneTo`）。

### 3.2 羽化扫亮

当前正在唱的字/词：未唱变体打底 → `saveLayer` 画已唱变体 → 以 x 方向线性渐变（α 1→0，过渡带宽 `wordFadeWidth×字号`）`dstIn` 裁切；已唱/未唱字直接用对应变体。**每帧只有 1 层 `saveLayer`**（P1 之前是「每行每帧一层」）。

### 3.3 景深

- `blur`：**除高亮行外每一行都失焦**（对齐 AMLL `resolveBlurLevel`），三种画法（`LyricsBlurMode`）：**`panel`（默认）**——所有非激活行画进**同一个** `saveLayer`、一次高斯且在 1/4 尺寸上做（`ImageFilter.compose` + `matrix` 降采样→模糊→放大），运动/过渡帧不走纹理缓存、稳态由逐行烘焙接管（§3.10，常驻约全视口 1/16），层数与可见行数无关，半径统一 σ=4（`kPanelBlurSigma`，取上游 2~5 的中值偏上，理由见 §4）；**`perLine`**——逐行 `saveLayer + ImageFilter.blur`，σ = `min(5, 1 + 距离)`，最贴上游半径梯度但每帧离屏层数 ≈ 可见行数；**`lite`（轻量/近似）**——**不跑高斯**，把非激活行「放大 4% + 低透明」重绘一次做伪散焦（零离屏层，基准 7.7ms ≈ 无失焦的 6.3ms），观感是重影式柔化。
  - ⚠ 逐行档 σ **不折半**：CSS `blur(Xpx)` 的参数就是高斯 σ（Filter Effects 规范），AMLL 的 `blur(1+d)` 即 σ=2…5。另有收敛：**鼠标悬停时全部取消**（对齐 `:hover … filter: unset`），`panel` 档以强度 0~1 平滑归零。
- `scale` / `fade` / `blur` 都用**指数趋近**而不给每行挂弹簧：行数可达数百，逐行弹簧对象 + 逐帧求解不划算，且这三项是纯装饰量。焦点行 = 激活行；无激活行时用布局锚点，避免整墙瞬间变灰。

### 3.4 时钟

`LyricsClock` 以「权威位置 + 本地累加时间」外推，位置/播放状态变化即重新锚定；同一位置的重复上报不清空外推。`performanceMode`（`animate=false`）下不推开时钟，回到事件驱动 + 直接吸附。

### 3.5 间奏

- 空隙起点 = 上一行**真实唱完**时间（有逐字时取字级结束时间，否则取 `endMs`＝下一行起始 → 普通 LRC 不产生间奏，与 AMLL 一致）。
- 布局：不为三点预留额外垂直空间；锚点停在间奏前一行；间奏期间 `active = -1`（不高亮任何行），**不绘制三点等待动画**。

### 3.6 背景人声

整行被 `()`/`（）` 包裹即 `isBG`（对齐 `isBackgroundVocalText`），解析期剥掉最外层括号（逐字行同步剥首尾片段）；该行不继承主行的翻译/音译（TTML `x-bg` 自带译文仍保留并计入行高）、字号 ×0.7、透明度 ×0.4，以 `0.4 × 行距` 挂在上一行下方，下一行从其下方继续排。

> ⚠ 重建 `LyricGroup` 的地方必须一并保留 `isBG`：`parseLyricGroups` 内部（行结束时间后置计算）与 `services/lyrics/engine/lyric_pipeline.dart` 的 `UncensorLyricProcessor`（脏话还原），后者最容易漏。

### 3.7 排版度量（间距）

AMLL 行距由 `.lyricLineWrapper` 的 `padding: .4em`（上下各一颗）+ `line-height: 1.2` 决定；主行、译文、音译是 `.lyricLine` 内三个**块级** div，直接堆叠、不参与 `gap`。据此统一为：主行行高 `1.2 × 字号`；相邻行间距 `1.0 × 字号`（wrapper 上下各 `.4em` 的等价物，放宽到 1.0 避免密集排版偏挤）；主行↔子行间距 `0`（视觉间隔仅来自各自半行距）；子行字号 `max(0.5 × 字号, 10px)`、子行行高 `1.5 × 子字号`。

**测量与绘制必须用同一组度量**：`computeLineHeights`（`TextPainter` 的 `height`）与 painter（`ui.ParagraphStyle`/`ui.TextStyle` 的 `height`）都按上表，否则行高会与实际渲染漂移。`kMainTranslationGapEm` / `kTranslationFontScale` 两个旧常量仍被简单引擎 `LyricsLegacy` 使用，不要混用。`computeCenters` 一律以**紧邻的上一行**为基准累计；`heights[i]` 是「主行 + 译文/音译」整块高度，主行从 `cy - heights[i]/2` 起排、子行顺次向下，离屏层范围也取 `cy ± heights[i]/2`。`kLyricTranslationGapEm` 归零（AMLL 的 `gap: .3em` 作用于 wrapper 的 flex 子项，不是主↔子间距）。

### 3.8 换行弹簧（「高速换行不如 AMLL」的根因）

AMLL 正常播放**不用固定弹簧**，而是按当前行与上一行的时间差自适应（`lyric-player/base/spring.ts`）：间隔钳制 100~800ms → `ratio = 1 - (interval-100)/700` → `ratio^0.2`（五次方根，让 ratio 偏大 → 偏向更快）；`stiffness = 170 + ratio × 50`（100ms → 220，≥800ms → 170）；`damping = √stiffness × 2.2` → **阻尼比 ζ≈1.1，略过阻尼、不过冲**；Seek / 间奏 → 慢速（90 / 15）；歌末 → 中速（140 / 22）；质量固定 0.9。

原 `default` 预设 `0.85 / 11 / 160` 是 **ζ≈0.47 的欠阻尼**：慢歌看着「弹」，高速换行（每行 300~500ms）时弹簧还没稳就换下一行，整墙一直在过冲抖动——这正是根因。因此 `default` 改为**自适应策略**（`kDefaultSpringPreset`），固定手感（`smooth`/`responsive`/`jello`/`heavy`）保留给想手动覆盖的用户。

### 3.9 级联（stagger）与飞入

- **级联只在「播放推进换行」时启用**（对齐 `LayoutReason.PlaybackTick`）；Seek / 尺寸变化 / 首帧 / 重建一律不加延迟（`disableStagger`）。累积规则：`if (y_i + height_i >= 0) { delay += 50ms; if (i >= anchor) delay /= 1.05 }`；锚点跨屏跳转仍禁用级联。**新歌/首帧整墙从视口下方飞入**（对齐 `resetPosition`），尺寸/字号变化保留当前位置由弹簧过渡（对齐 `Resize`）；触摸拖拽 `snapPosY`（1:1 跟手），滚轮走弹簧。
- **高速换行不吸附**：换行**一律**走弹簧（`_restart` 保留当前速度），仅 **seek / 拖拽 / 性能模式 / 禁用动画** 才硬切（回归测试 `高速换行不硬切（降级为整墙刚性滚动）` / `正常速度换行同样走弹簧`）。
- **高速换行降级为整墙刚性平滑滚动**：间隔 100~350ms 的密集段里逐行弹簧会被 50ms 级联叠成「按规则追赶」的抖动，故改为**整墙共用一个偏移弹簧**（`_glideSpring`）：进入条件为当前行或下一行间隔 ≤ `kFastLineChangeEnterMs`（350ms）且只推进一行、位移 ≤ 0.4 屏、非 seek / 间奏 / 拖拽 / 性能模式；期间取消逐行级联与逐行独立目标，所有行按同一偏移平移（`y_i = center_i + offset`），行距恒定；退出带迟滞（当前行与下一行都 > `kFastLineChangeExitMs`（450ms）后等共享弹簧收敛再交回逐行弹簧），seek / 跨屏跳转 / 间奏 / 用户接管立即交回。**与 500ms 逐字提前换行解耦**：`kWordSwitchLeadMs` 只推进 `_c.active`，布局锚点仍由 `_scrollActiveAt`（预滚）决定。
- **滚动预滚（对齐 `applyScrollPreroll`）**：滚动锚点用**提前的**行起点——与前行无重叠提前 600ms（不早于上一组结束），对唱重叠提前 400ms（不早于前一行时长的 30%），背景行随主行；**只影响滚动锚点**，高亮/逐字仍按原始行时间。间隔/重叠判定用**真实唱段结束**（逐字行取末字结束），不能用管线统一置为「下一行起点」的 `endMs`（曾导致预滚被整体钳没）。
- **逐字行提前换行（`kWordSwitchLeadMs = 500`）**：换行瞬间的一次性成本（新激活行构建逐字数据、旧行淡出/新行淡入、弹簧重定目标）与扫亮同帧开始会掉帧，故下一行有真实字级时间轴且开启扫亮时高亮提前切换（`_highlightIdxAt`）；切换点取**理想提前量 500ms 与上一行扫亮结束的较晚者**，仅当扫亮越过下一行起点（对唱）才不提前。提前切换后、行正式开始前 `_sweepActiveFor` 有行开始守卫，不会空跑 60fps 重绘。

### 3.10 性能：只做视口内的工作

「屏幕只显示得下这么多行」是本节所有优化的前提。

| 手段 | 做法与省掉的成本 |
|---|---|
| **行窗口** | 维持 `[_winStart, _winEnd)`：只有视口 ± 自适应余量（`max(视口高 × 0.6, 180px)`）内的行参与弹簧/过渡，边界按**行本体**（中心 ± 半高）判定，窗口外 `Spring1D.park()`（**不重建求解器**）——换行不再为全量行重建闭式解，每帧循环从 O(歌长) 降到 O(视口) |
| **按需测量行高** | 视口外用 `estimateLineHeight()` 估算，进视口才 `computeLineHeight()` 实测；中心用 O(N) 纯算式重算——拖字号/改窗口宽度不再为整首逐行 `TextPainter.layout()` |
| **重绘抑制** | `_tick` 只在「弹簧在动 / 过渡在动 / 激活行有逐字片段」时 `notify()`——整行级歌词不再按 60fps 重绘，只在位置事件（~20Hz）重绘 |
| **失焦（对齐上游）** | 除高亮行外**每一行**都失焦，两档：默认「整层一次 + 1/4 重采样」（半径统一 σ=4；稳态转逐行烘焙）；可切逐行 σ=`min(5,1+距离)`；悬停时全部取消——本机基准 900×600：无失焦 6.3ms → 逐行 28.5ms → 整层 1/4 为 16.2ms 且层数恒定 |
| **失焦档位可选 / 自动降级** | `amll.blurQuality`：自动 / 流畅（整层）/ 轻量（零高斯伪散焦）/ 画质（逐行）/ 关闭，**显式档位不吃自动降级**；自动档由 `LyricsBlurBudget` 兜底——歌词墙在动时连续多帧「光栅超 14ms 且 UI 线程正常」就 latch 成关闭失焦（只降不升） |
| **字体上限** | 字号可调范围 14–**60px** |
| **整层档稳态烘焙**（D2a） | 稳态时把每个非激活行烘焙成 1/4 逻辑分辨率小图（含 σ=4 失焦），每帧只贴图 + 画激活行；绘制路径**只查不烘**，缺行当帧回退逐行高斯、后续稳态帧每帧预取 1 张——整层 `saveLayer` 与全部非激活行段落重放一并消失，缓存与位置无关；像素等价验收见 `docs/player-render-optimization.md` §4.2c |

> 前置条件是 `Spring1D.park()`：视口外的行停在目标位置但**不重建求解器**（`_settled = true`，`update()/arrived()` 直接返回），进视口时再由 `setTarget/hardSet` 按当时位姿重建。⚠ `park()` 只停驻，旧轨迹的 `_pos/_vel` 成为残值，必须用 `_solverValid` 标记挡掉（停驻态初速度按 0 处理）：否则「倒带」后重新入窗的行会把停驻前的速度注入新运动冲过目标（表现为下方歌词叠层/换行）。回归测试见 `test/lyrics_amll_spring_test.dart`（park 后 setTarget 不继承速度）与 `test/lyrics_amll_engine_test.dart`（倒带后继续播放不叠行）。

### 3.11 交互：悬停/手动浏览取消失焦、拖动进度条高亮跟随

- **悬停取消失焦**：`MouseRegion` 进入歌词区时把窗口内各行的失焦目标设为 0，整层档与逐行档都按 `kBlurTau`（~0.22s）平滑过渡，移出后平滑恢复（对齐 `:hover … filter: unset`）。
- **手动浏览态（`isUserScrolling`）**：拖拽/滚轮后的 5s 窗口内，除冻结自动滚动外所有行失焦目标归 0、行透明度不再按离播放位置的距离压暗（背景行仍 ×0.4）。**高亮与布局解耦**：只冻结**滚动锚点**，`active` 与间奏锚点仍按播放位置推进，5s 回弹时按**当前**播放位置重新取锚点。
- **拖动进度条时高亮跟随**：`PlayerLyricsBlock(dragMs:)` 在拖动期间用**拖动位置**驱动歌词（高亮与滚动跟手指）并冻结内部时钟；播放条当前歌词（`_ProgressLyric`）同样跟随。拖动是连续大跳变，走 seek 路径（慢速弹簧、无级联）。

### 3.12 隐藏已唱行（`amll.hidePassed`）

设置页「歌词 → 歌词墙 → 隐藏已唱行」（默认关）。开启后 painter 收集可见行时直接跳过「激活行之前」的行：不绘制，也不参与失焦、烘焙与边缘渐隐。边界取 `active >= 0 ? active : anchor + 1`——前奏 / 间奏 / 已播完没有激活行时，当前锚点行仍保留，不会把整墙清空。

### 3.13 多声部对唱分栏（`ttm:agent`；Apple TTML 声部模型 + SPlayer-Next 视觉规则）

视觉规则参照 SPlayer-Next（`parseTTML.ts` / `parseLyS.ts` / `renderer.css`，本地参考提交 `09e48eaa`；仅取交互与视觉规则，Dart 侧独立实现），数据模型升级为 Apple TTML 的完整 agent 模型：

- **解析与声部轨道**：`parseTtmlDocument` 返回 `TtmlDocument`（`groups` + `agents` + `meta`）；`LyricAgentInfo` 保留 `id` / `type`（`person` / `group` / `other` / `unknown`）/ `ttm:name type="full"`；`amll:meta`（`isrc` / `ncmMusicId` / `qqMusicId` / `appleMusicId` / `musicName` / 可重复 `artists`）按 key 保序存为值列表。`LyricGroup` 新增 `agentId`（多 agent 齐唱为空格分隔原值）、`agentType` 与 `vocalSide`（`left` / `right` / `center`；null = 未标声部），`isDuet` 保留为 `vocalSide == right` 的兼容 getter。非 group 声明按文档顺序交替分轨（`v1` → 左、`v2` → 右……）；`type="group"`、合唱 id `v1000`、多 id 齐唱 → 居中；无 `ttm:agent` 的主行为 null；未声明的单个 id 取主声部（第一个 `type="person"`，缺省 `v1`）→ 左，其余 → 右。祖先元素（`<tt>` / `<body>` / `<div>`）上的 `ttm:agent` 继承到 `<p>`；`x-bg` 未单独标注时继承主行的三个字段；`UncensorLyricProcessor` 与 `parseLyricGroups` 的行结束重算都保留这三个字段。
- **词级换人与三轨分栏**：`<span ttm:agent>` 优先于行/祖先 agent，`LyricFragment` 保留片段级三字段。一行内带内容的片段出现 ≥2 个不同轨道时，按有效轨道拆成最多三列（左/中/右）在同一垂直行块内并排绘制：左列贴左、右列贴右、居中列居中，列间留 6% 间隙、列宽等分；每列独立平衡换行与逐字扫亮，行高取各列最高者，译文/音译仍挂整个行块下方。由设置 `lyrics.duetMix`（「歌词 → 歌词墙设置 → 词级对唱混排」，默认开）控制。整首出现任意右侧声部行即启用分栏——左靠左、右靠右、居中行保持 `TextAlign.center`；分栏后非背景、非居中的行在对侧让出 15%（视口 ≤600px 时 8%）宽度，背景行与居中合唱行保持整行；排版宽度同步传给行高实测与平衡换行（`WallGeometry` / 引擎按需测量）。第 3 个及以上个人声部按 agent 顺序左右交替；激活行缩放锚点逐行取对齐边（`lyricsScaleAnchorX`），缓存键含 `textAlign` 与 `maxWidth`。
- **非 TTML 说话人标记（KRC / QRC / YRC / LRC 等）与声部校准**：NetEase / QQ / Kugou 的同曲歌词都用独立 `说话人：` 行（只说明「换人」不说明声部归属）。引擎在识别到 ≥2 个标记行且 ≥2 个不同说话人时，取 AMLL DB TTML 的 `ttm:agent` 逐行声部（不覆盖平台歌词；TTML 覆盖开关关闭也为声部校准取元数据并共用缓存，仅当平台歌词带说话人标记才发请求，预算 4s；当前平台不支持或未命中时借来源顺序中的 NetEase / QQ 歌词匹配拿到跨源 id 再查对应 TTML）。用归一化文本 + 时间逐行对齐，按每个说话人落在左/右/居中声部的票数决定轨道并回填 `agentId` / `agentType` / `vocalSide`（保留平台翻译/音译/逐字标签），标记行从可见歌词移除。无有效票时仅恰好两种说话人保留「先出现者左、另一人右」的二元兜底，3 人及以上不做名字推断；仅认「整行短名字 + 末尾冒号」。
- **`amll:meta` 校验与跨平台别名缓存**：取到 TTML 后用 `musicName` / `artists` 与当前曲目保守校验——元数据缺失放行；歌名与歌手同时存在时任一维度相符即放行（包含或短文按序覆盖 ≥60%，兼容版本后缀/夹字标题），两者都不符则拒绝并继续下一来源。通过的文档把 `ncmMusicId` / `qqMusicId` 作为别名写入同一份 TTML 缓存（`netease` / `qqmusic` 键），后续同曲可从任一平台直接命中。
- **未纳入本轮**：SPlayer 的间奏圆点右对齐（三点动画已移除）、其 LyS 格式属性码（当前来源不产出 LyS）；`--lp-duet-color` 在 SPlayer 默认也回落主色，暂不额外着色。

## 4. 与上游的刻意差异 / 简化

| 项 | 差异 | 原因 |
|---|---|---|
| 颜色模型 / 非激活行透明度 | 保留 `playedColor`/`unplayedColor` 双色（上游单一 `--amll-lp-color` + 蒙版 α）；距离渐淡 + 下限 `inactiveAlpha`（上游动态词 1.0、非动态 0.2），**手动浏览期间恢复 1.0** | 既有用户设置与主题色联动；双色模型下需要更明显的层次 |
| 逐字变换粒度 | 以 `LyricFragment` 为单位（CJK 多为单字）；上游对强调词再拆 grapheme | 片段已是字/词级，收益有限 |
| 背景人声位置 | 恒在主行**下方**（上游按时间可上可下、带 80px 滑入） | 简化；滑入动画后续可加 |
| 上下边缘渐隐 | 默认 `wall` 逐行 alpha（零离屏层），可切 `shader` / `off`（§5） | AMLL 无此效果，属我们的阅读增强 |
| 翻译显示 | 全屏播放器恒显示译文；设置项只作用于播放条迷你歌词 | 产品决策：避免全屏下误关后读不到译文 |
| 手动浏览回归 | 除「下一行开始时 ≥500ms 未滚动」外，另保留 5s 无操作兜底 | 长间奏里不会把用户永久留在浏览态 |
| 弹簧预设 | 保留 `smooth/responsive/jello/heavy` 固定手感供覆盖 | 上游没有预设概念；`default` 已与上游一致 |
| 轻量档（`lite`） | 用「放大 4% + 低透明重绘」近似散焦，不是高斯模糊 | 零离屏层；给连 1 层高斯都吃不住的核显留选项 |
| 失焦半径分布（整层档） | `auto`/`fast` 档用**统一** σ=4，而非上游逐行梯度（σ 2→5） | 整层一次 = 层数恒定、成本可预测；要梯度可选 `quality`（或 `ARCHOERA_LYRICS_BLUR=perline`） |
| 换行平衡 / ruby / 对唱 | 换行平衡与多声部对唱分栏已实现（两墙共用 `lyrics_shared/lyrics_balance.dart`；对唱经 `LyricsDuetPlan` 分栏，15% / 窄屏 8% 对侧缩进，见 §3.13）；ruby 仍待专项 | 属数据模型/排版层，ruby 另立专项 |

## 5. 开关与成本

| 开关 | 默认 | 作用 |
|---|---|---|
| `lyrics.engine` | `legacy` | 歌词模式：`legacy` 列表 / `wall` 四层重写歌词墙 / `amll` 旧 AMLL 实现 |
| `lyrics.fontSize` / `lyrics.adaptiveFontSize` | `18`（14–**60**）/ `true` | 字号上限 60px；自适应随窗口高度缩放（三种模式共用），关闭后严格用 `lyrics.fontSize`；`lyrics.fontWeight` 默认 `600`（激活行，非激活固定 w400） |
| `amll.blurQuality` | `auto` | 失焦档位：`auto` 自动（整层档起步 + 帧预算兜底）/ `fast` 固定整层（1 层 + 1/4 重采样）/ `lite` 零高斯伪散焦 / `quality` 固定逐行 σ=`min(5,1+距离)` / `off` 关闭。**显式档位不吃自动降级**；旧键 `amll.enableBlur=false` 自动迁移为 `off` |
| `ARCHOERA_LYRICS_BLUR` | 未设 | 诊断/AB 用：`perline` / `panel` / `off`。显式指定时**禁用自动降级** |
| `render.lyricsEdgeFade` | `wall` | 歌词区上下渐隐：`wall` 逐行 alpha（零离屏层）/ `shader` 遮罩层 / `off`；`ARCHOERA_LYRICS_FADE`（未设）可覆盖设置页同项 |
| `lyrics.duetMix` | `true` | 词级对唱混排：同一行内不同声部按左/中/右列并排 |
| `amll.hidePassed` | `false` | 隐藏已唱行（无激活行时边界取锚点 +1，§3.12） |
| `amll.enableScale` / `amll.inactiveAlpha` / `amll.wordSweep` | `true` / `0.45` / `true` | 非激活行缩放 / 透明度下限 / 逐字扫亮（关掉后激活行走整行模式） |
| `amll.alignFraction` / `amll.springPreset` / `preset.performanceMode` | `0.5` / `default` / `false` | 激活行锚定位置 / 滚动弹簧手感 / 吸附所有过渡且不推开时钟 |

**成本提醒**：本机（WSL、无 GPU、软件光栅）900×600 / 26 行 / 连续滚动的 headless 基准：无失焦 **6.3ms**、逐行失焦 **28.5ms**、整层 1/4 重采样 **16.2ms**（明细见 `docs/player-render-optimization.md` §4.2）。**逐行档在弱机上必然爆帧**——这正是默认改整层档并加「帧预算自动降级」的原因；真机 GPU 的绝对值会低很多，但排序不变。

## 6. 测试

- `test/lyrics_amll_engine_test.dart`：时钟外推/钳制/重锚、缓动曲线、间奏识别（不再绘制三点）、背景人声解析（含逐字剥括号）、逐字渲染几何与回退、**行纵向弹簧策略**（Seek/间奏/歌末/按间隔自适应/ζ≈1.1）、**排版度量**（间距常量、中心距、音译＋译文计入行高）、**罗马音与背景人声共存**，以及墙体行为（插值推进、淡入、缩放、按距离失焦、间奏期高亮清空、缓存有界、羽化扫亮像素级验证、**高速换行降级为整墙刚性滚动**）、整层档为默认且强度收敛、悬停归零/恢复、强制逐行档仍按距离失焦、关闭档恒不失焦、轻量档伪散焦不抛异常、连续掉帧自动降级且只降不升、显式档位不吃降级。
- `test/lyrics_blur_budget_test.dart`（档位解析映射、显式档位不吃降级、环境变量覆盖优先级、`LyricsBlurQuality.parse`；帧预算守卫的窗口未满不下结论/达阈值才降/UI 线程卡顿不计入）与 `test/lyrics_bake_test.dart`（稳态走贴图、换行/seek/浏览回退、换行只烘新进入视口的行、与逐行高斯路径像素等价）。
- `test/amll_physics_wall_test.dart`：锚点/高亮分离、seek 与高速换行、左右对齐渲染。`test/lyrics_wall_test.dart`：四层引擎的时间轴（预滚/间奏/逐字提前/背景行）、几何（中心累计/可见窗口）、运动（逐行指数跟随收敛、无过冲与刚性行距）、组件行为（seek、高速推进、悬停失焦归零、帧预算降级、拖拽有界、点击 seek）、稳态烘焙（贴图生效、换行/悬停回退与恢复、开关关闭、销毁释放）。
- `test/lyrics_edge_fade_test.dart`：逐行渐隐曲线的停点/夹紧/单调性、`wall` 与 `shader` 的差异只在上下边缘带、环境变量解析。
- `test/lyrics_duet_test.dart`：对唱分栏（无对唱不启用 / 左靠左 / 右靠右 / 居中三轨）、词级单行左右混排（列分组/槽位/整行宽/长列换行测量/两墙像素验证/关闭 `duetMix` 后回落居中）、说话人标记与 TTML 声部行对齐（多人合唱按真实声部分组、保留 `agentId` / `agentType` 与居中轨道、标记行移除、平台翻译保留、无 TTML 时两种说话人兜底 / 三人以上不推断）、15% 与窄屏 8% 缩进、`WallGeometry` 分栏宽度实测、水平缩放锚点。
- `test/lyrics_ttml_parser_test.dart`：`ttm:agent` 主唱/对唱判定、背景人声继承与显式覆盖、多 agent / `type="group"` 齐唱不算对唱、左右交替 / `v1000` 居中、祖先 `div` 继承、词级 `span ttm:agent` 单行混排、`amll:meta` 解析。`test/lyrics_engine_test.dart`：TTML 声部校准（开关关闭也取元数据、跨源 QQ mid）、`amll:meta` 通过后回写跨平台 id 别名、不匹配时拒绝并继续跨源取声部。
- `test/lyrics_prefs_test.dart`（`amll.blurQuality` 默认/写入/非法值回落/旧键迁移；`lyrics.duetMix` 默认开启与读写）与既有回归 `lyrics_amll_spring_test.dart`（含新度量下的行高断言）、`lyrics_paragraph_cache_test.dart`、`lyrics_legacy_test.dart`、`lyrics_engine_test.dart`、`lyrics_track_switch_test.dart`（切歌时新歌词解析期间不得把上一首结果当作当前曲目）全绿。

### 6.1 与 main 的合并注意

本工作先基于 `ArchoeraOS`、后整体迁到 `feat/lyrics-amll-alignment`（基于 `origin/main`）逐文件合并。要点：`LyricGroup.romaji`、`parseLyricGroups(romaji:)`、`LyricMatchResult.romaji` 链路（`apis/lyric` → `engine/lyric_decoder`）、`showRomanization` 偏好（`prefs_player.dart`）全部保留；排版/绘制顺序为 **译文在上、音译在下**，两者各自计入行高与离屏层范围；**新增 `LyricGroup` 字段时**，除 `parseLyricGroups` 的行结束时间后置计算，还必须检查 `engine/lyric_pipeline.dart` 的 `UncensorLyricProcessor`（以及任何其它重建 `LyricGroup` 的位置）。

## 7. 解析格式补齐 + AMLL DB TTML 覆盖

> 起因：部分歌词（尤其 QM 逐字）显示异常。对照 SPlayer-Next / AMLL 的 `parseQRC` / `parseLRC` / `bg.ts` / `parseTTML` 补齐解析层。

### 7.1 QRC（QM 逐字）

云端 QRC 是 **XML 外壳**（`<Lyric_1 LyricContent="[0,2250]晴(0,160)天…"/>`），字级为 `字(绝对起始,时长)`。此前 `parseLyricGroups` 只认 `[mm:ss.xxx]` + `<相对,时长>`，QRC 解析为 **0 行**，引擎随即把 QM 当成「无歌词」回退到别的平台。新增 `convertQrcToYrc`：解 XML 外壳（含实体还原）→ 归一化为 `[m:ss.xxx]<相对起始,时长>字`，复用既有逐字管线（对齐 `parseQRC` 的字级切分：裸括号仅在 `(` 后紧跟数字时才算时间标记）。归一化放在**解码器**（`parseLyricGroups`）而非抓取层，历史缓存里未解包的 QRC 也能恢复。QM 的**罗马音同样是 QRC**（`romajiFormat` 标为 qrc）：`_parseSubLines` 按 `translationFormat` / `romajiFormat` 解析子行并剥残留字级标签。

### 7.2 增强 LRC / ESLRC

- **ESLRC**：`[mm:ss.xx]<mm:ss.xxx>字`（尖括号内为时间；末尾空标签 = 行尾）；**增强 LRC**：行内 `[mm:ss.xx]字[mm:ss.xx]字`（标签之间的文本归属前一个标签）——仅当「标签之间确有文本」才视为逐字，`[t1][t2]重复行` 这类纯多标签仍按重复行展开。
- **行内 QRC（混合行）**：标准 LRC 行头 + 正文 `(起始,时长)` 字级标记。判定：至少 2 个标记且起始时间非递减、时长 1~60s，或单个标记位于行尾；首个标记前的文字归行首。

### 7.3 行内尾随和声（对齐 AMLL `splitTrailingBackground`）

`主歌词（和声）` 拆成主行 + 紧随的 `isBG` 子行：整行括号包裹仍走原有整行 `isBG`，日文注音「漢字（かんじ）」不拆；普通行子行与主行**同时间**（引擎同时覆盖时优先高亮非背景行）；逐字行子行取背景段首字时间为起点、片段重基到子行时间（可独立扫亮）；`endMs` 后置计算中同时间背景子行不占用主行的「下一行」边界。`lyrics_physics_wall_state.dart` 的 `_activeIdxAt` / `_scrollActiveAt` 改为「同时覆盖时优先非背景行；仅无主行覆盖时（独立和声段）背景行才接管」。

### 7.4 AMLL DB 在线 TTML 覆盖

- 抓取：`apis/lyric/ttml.dart` 的 `fetchTTML` + 缓存，补 `fetchTTMLOverlay` 作为渲染端入口（与 `prefetchTTML` 共享 inflight）；解析：`services/lyrics/ttml_parser.dart`（自带容错 XML 扫描器，零新增依赖）→ `List<LyricGroup>`，支持逐词 `<span begin end>`、`x-translation` / `x-roman`（按语言择优）、`x-bg` 背景行。
- 引擎：`LyricsEngine.resolve(enableTtmlOverlay:)` 先试 TTML，命中即返回，否则照常平台来源回退；设置：`lyric.enableOnlineTTMLLyric` / `lyric.amllDbServer`（默认关 / 默认官方模板），UI 在「设置 → 歌词」；**偏好实时读取**：`AppPrefs` 快照由根组件刷新，经 `setRuntime(getSetting:)` 暴露给 apis 层。
- 修复 `_fetchOne` 的**自等待死锁**：`whenComplete` 回调此前返回 `_inflight.remove(key)` 的结果（即该 Future 自身），会让完成回调等待自己而永久挂起。

### 7.5 流媒体逐字歌词归一化

`StreamingLyricSource`（Subsonic / Jellyfin / Songloft）只使用服务端自带的歌词：`lyric` 整行、`tlyric` 翻译、`lxlyric` 逐字、`rlyric` 罗马音；逐字与罗马音服务端没给就不展示，**客户端不主动在线抓取**（`preferRich` 只决定有多份候选时是否优先逐字）。`detectStreamingLyricFormat` 按「新版 YRC → YRC/KRC/ESLRC → QRC」识别，`normalizeStreamingWordLyric` 再归一化：

| 形态 | 处理 |
|---|---|
| 传统 YRC/KRC/ESLRC（`<rel,dur>字`、`<mm:ss>字`） | 原样交给引擎 |
| 新版 YRC（`[ms,dur](绝对起点,dur,flag)字`） | `convertNeteaseNewYrc` → 传统 YRC |
| QRC（`[ms,dur]字(start,dur)`） | 原样（引擎按 `qrc` 自行归一化） |
| 非标准 `[ms,dur]<rel,dur>字` | 只把行头改写成 `[mm:ss.xxx]` |

翻译 / 罗马音的同一套行头也归一到 LRC（新 YRC 走 `convertNeteaseNewYrcToLrc`，其余改写行头并剥字级标签）。

### 7.6 测试

`lyrics_amll_engine_test.dart`（QRC 的 XML/纯文本/裸括号/罗马音、增强 LRC / ESLRC、尾随和声的普通行/逐字行/日文注音保护、同时间背景子行不抢高亮、独立和声段仍可高亮）；`lyrics_ttml_parser_test.dart`（真实 62 行样例 + 角色/语言/背景/时间推断/容错）；`lyrics_engine_test.dart`（TTML 覆盖优先 / 未启用回退 / 非 TTML 平台不请求；平台说话人标记的声部校准）；`lyrics_prefs_test.dart`（TTML 偏好默认值/写入读回/非法模板回落）；`streaming_lyrics_test.dart`（新版 YRC 不被误判为 QRC、传统 YRC 原样、新版 YRC 转换、`[ms,dur]` 行头改写、QRC 原样交引擎）。

## 8. 普通逐行歌词不做逐字

> 历史：曾用 `SyntheticSweepProcessor` 把单行 LRC 切成「假逐字」。但推算时间轴并非源数据，长行/快歌会与演唱不同步，翻译/音译逐字也干扰阅读，该方案已移除。

- 逐字扫亮只在**真实字级时间轴**存在时启用（YRC/QRC/KRC、ESLRC、增强 LRC、TTML 等），判据为 `LyricGroup.fragments`（子行同理看 `translationFragments` / `romajiFragments`）非空。普通单行 LRC（含其翻译/音译）整行切换点亮，主行走整行段落路径，不触发长音强调。
- 相关代码已删除：`SyntheticSweepProcessor`、`synthesizeSweepFragments`、`LyricFragment.synthetic`、偏好键 `amll.syntheticSweep` 与设置开关。

## 9. 四层重写引擎

> 依据 §0 的维护原则：AMLL 仍是**观感参考**，不是实现基准。墙体算法整体重写为独立模块 `app/lib/widgets/player/lyrics_wall/`，与旧 `lyrics_amll` 并列。设置里可选 `legacy`（默认）/ `wall`（新四层引擎）/ `amll`（旧实现，保留作对照）。

### 9.1 分层

| 层 | 文件 | 职责 |
|---|---|---|
| 时间轴 | `wall_timeline.dart` | 一次构建只读索引：覆盖行、逐字提前换行、预滚起点、间奏、锚点/未来行 |
| 几何 | `wall_geometry.dart` | 行高估算 + 窗口内实测、自然中心、可见窗口二分、锚点目标偏移 |
| 运动 | `wall_motion.dart` | **逐行指数跟随 + 锚点先行级联**（无过冲/回弹）、激活行放大/推开邻行 + 可见行淡入/失焦过渡 |
| 渲染 | `lyrics_wall_painter.dart` | 逐字扫亮、景深档位、上下渐隐、段落/片段缓存 |
| 烘焙 | `wall_bake.dart` | 整层档稳态逐行烘焙：1/4 逻辑分辨率贴图，缓存与位置无关 |

状态机 `lyrics_wall.dart` 只做三件事：把播放位置喂给时钟、把尺寸/手势翻译成滚动目标与用户偏移、把结果写进 `WallFrame` 交给 painter。

### 9.1.1 两墙共用层（`lyrics_shared/`）

AMLL 墙与四层墙只在时间轴/运动/几何模型上分叉，以下组件共用：

| 组件 | 文件 | 职责 |
|---|---|---|
| 播放时钟 / 间奏 | `lyrics_clock.dart` / `lyrics_interludes.dart` | 事件位置 + vsync 外推（上限 150ms），暂停严格贴锚点；7s 空隙识别，支持传入行真实结束时间 |
| 烘焙缓存 | `lyrics_bake_cache.dart` | 物理分辨率栅格 → 1/4 降采样 → blur(σ·k)，逐行缓存/预取/淘汰 |
| 文本样式 / 行文本 | `lyrics_text_style.dart` / `lyrics_line_text.dart` | Paragraph/TextStyle/段落排版；平衡换行、整行段落、译文/音译小字、逐字渲染缓存 |
| 逐字绘制 / 布局换行 | `lyrics_fragment_paint.dart` / `lyrics_layout.dart` / `lyrics_balance*.dart` | 三态逐字绘制 + 羽化扫亮（位移/缩放由调用方注入）；实测行高、平衡换行与缓存 |
| 段落/逐字缓存 / 失焦预算 | `lyrics_paragraph_cache.dart` / `lyrics_fragment_render.dart` / `lyrics_blur_budget.dart` | 可见窗口内缓存，内存 O(视口)；掉帧检测与自动降档 |

### 9.2 与旧实现的关键差异

- **锚点先行 + 逐行挤压 + 无回弹**：每行各自持有目标位置，换行时高亮行延迟 0，其余行按距锚点行数延迟（基准 24ms/行，最多 6 步）。步长按本轮换行位移与可见窗口内最小视觉行距反解，保证挤压最多吃掉 `kWallCascadeSqueezeRatio`（0.4）的行距；多行歌词/大字号时步长自动缩短，极端情况降为 0（整墙同步）。相邻行按距离指数衰减最多推开 2px；高亮行保留整行 6% 放大（随淡入平滑过渡），**逐词强调只在墙引擎移除**（不做放大/推挤/bob，只保留基础上浮；AMLL 引擎保持原样）。未激活行缩小（0.97）可选；锚点跟随声明式对齐：水平左/中/右分别固定内容区左缘/中心/右缘，垂直以锚定位置（`alignFraction × 视口高`）为中心留一行高度的连续过渡带。拖拽/seek 才全部同步、不加级联。
- **无回弹**：位置用指数衰减逼近目标（`resolveWallFollow` 只给时间常数），不引入速度量，**永远不会冲过目标再弹回来**，到达阈值即吸附；密集换行（≤350ms）、跨屏跳转、间奏、seek、歌末分别选择时间常数。与 AMLL 墙不同，本引擎**不切整墙刚性滚动**，密集段仍保留逐行级联，只收紧时间常数。
- **预滚只影响锚点**：`scrollAt` 用 `[scrollStart, coverEnd)` 判定，高亮仍按原始覆盖窗口；间奏期间锚点停在空隙前一行。**间奏三点动画不再需要**（产品决定不迁移，§3.5）。
- **失焦与稳态烘焙**：`panel` 仍是一个离屏层统一高斯，`perLine` 逐行 σ，`lite` 放大重绘，`off` 只留透明度，帧预算自动降级沿用旧 `LyricsBlurBudget`；`wall_bake.dart` 把每个非激活行按物理分辨率栅格、降采样到 1/4 逻辑网格后做 blur(σ·k) 缓存为 `ui.Image`，稳态帧只贴图 + 重绘激活行，缺行当帧回退逐行高斯、后续稳态帧每帧预取一张，缓存键不含屏幕 y / 激活行 / 淡入权重，换行不会失效。

### 9.3 验收

```bash
cd app
flutter test test/lyrics_wall_test.dart
```

设置页「歌词 → 引擎」切到「歌词墙」即可真机 A/B；「默认」和「AMLL」分别对应旧列表与旧 AMLL 实现。新引擎的 `dart analyze` 与单测必须保持全绿。切换前至少确认：密集换行不抖、seek 不拖影、悬停后失焦能恢复、弱机开启 `auto` 能降级到 `off`、点击/拖拽/滚轮浏览与旧引擎一致。
