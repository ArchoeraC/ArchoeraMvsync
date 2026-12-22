# 歌词表现层：AMLL 效果对齐（Lyrics AMLL Alignment）

> 状态：**已实现（2026-09-20 起，持续迭代；最近更新 2026-11-22）**。
> AMLL 仅作**观感参考**：新版重构会替换算法、数据结构与接口，不再沿用 AMLL
> 的实现。
> 范围：歌词墙引擎（`lyrics.engine = 'wall' / 'amll'`）的**表现层**——时钟、扫亮、景深、
> 逐词动画、间奏识别、背景人声行；另含隐藏已唱行、水平对齐、边缘渐隐与稳态烘焙。
> `amll` 为旧实现（观感参考），`wall` 为四层重写引擎（见 §9）。布局/弹簧/缓存的既有设计不变。
> （间奏三点等待动画已移除：间奏期间保持不点亮任何行、锚点停在间奏前一行。）
> 上游参考：`amll-dev/applemusic-like-lyrics`（`packages/core/src/lyric-player`，AGPL-3.0-only；
> 本项目为 Dart 衍生实现，随本项目以 AGPL-3.0 分发，保留上游版权声明与修改说明）。
> 关联：[player-render-optimization.md](player-render-optimization.md) §4.2 / §4.2b、
> [architecture.md](architecture.md) §10.2。

> **维护原则（2026-11-22，同日修订）**：AMLL 只作为**观感参考**，不是实现或
> 接口基线。底层算法、数据结构、缓存策略、时钟/调度实现以及对外接口都可以
> 整体替换；重构后应保留本文记录的、我们已经确认的增强（逐字提前换行、高速
> 换行刚性滚动、滚动预滚、视口窗口与 `park()`、失焦档位/自动降级、边缘渐隐、
> 隐藏已唱行、水平对齐、悬停与手动浏览、`lite` 轻量档、稳态烘焙等），并以
> 「观感不倒退」为验收标准：对照 §2 的观感目标与 §4 的差异清单，跑 §6 回归
> 测试与 `docs/player-render-optimization.md` §4.2 的基准；有意改变观感/常量时
> 同步更新本文对应条目和理由，不允许只改代码、文档漂移。

---

## 1. 为什么做

我们的 AMLL 引擎骨架与 AMLL 同源（闭式弹簧 `solveSpring`、锚点/高亮分离、级联
50ms/1.05 衰减、掩码式高亮思路），但**表现层几乎全缺**。AMLL 是 DOM 结构，每个
字/词一个 `<span>`，因此可以：

- 逐字独立做 `transform` / `text-shadow`（上浮、长音强调）；
- 用 CSS `mask-image` 做**羽化渐变扫亮**；
- 对整行做 `filter: blur()` 景深。

Flutter 的 `ui.Paragraph` 做不到逐 run 变换、也不能给文字直接加 `ImageFilter`，
所以这些效果需要重新设计实现方式（见 §3）。

---

## 2. 对齐清单

> 本节是 2026-09-20 的对齐记录，用于说明**观感目标**；新版重构不要求沿用
> AMLL 的实现方式或接口。

| AMLL | 我们 | 文件 |
|---|---|---|
| rAF 每帧驱动 `currentTime` | `LyricsClock`：事件位置 + vsync 外推（上限 150ms） | `lyrics_shared/lyrics_clock.dart` |
| `mask-image` 渐变扫亮（未唱 .4 / 已唱 1.0，羽化 `wordFadeWidth×字高`） | 逐字 `dstIn` 线性渐变遮罩 | `lyrics_fragment_render.dart` + painter |
| 非激活行 `blur(1+distance)` + `scale .97` + opacity | 指数平滑的 `_blur` / `_scale` / `_fade`（无逐行弹簧对象） | `lyrics_physics_wall_state.dart` |
| `float` 每词 0→-0.05em（BG ×2） | `resolveWordAnim` 的 `dy` | `lyrics_word_anim.dart` |
| `emphasize` 长音脉冲（`empEasing` 0→1→0）+ 白辉光 + 缩放 + 推挤 + bob | 同参数；辉光**已停用**（不复用 `ui.TextStyle.shadows`，避免逐帧重建阴影段落），缩放/推挤/bob 保留 | `lyrics_word_anim.dart` + painter |
| `interlude-dots`（≥7s 空隙） | 仅保留 `computeLyricsInterludes`（锚点/高亮）；**三点等待动画已删除** | `lyrics_shared/lyrics_interludes.dart` |
| `isBG` 背景人声（整行括号判定） | `LyricGroup.isBG`（解析期剥离括号） | `services/lyrics/lyric_line.dart` |
| `cubic-bezier` 手搓缓动 | `cubicBezier` / `empathEasing` | `curves.dart` |
| `getPosYSpringPolicy` 按行间隔自适应弹簧 | `resolvePosYSpringPolicy` | `spring_policy.dart` |
| `.lyricLineWrapper` 排版度量（`line-height:1.2` + `padding:.4em`；主行/子行为块级堆叠、无 flex gap） | `kLyricLineHeightEm=1.2` / `kLyricLineGapEm=1.0` / `kLyricTranslationGapEm=0` | `lyrics_layout.dart` |
| `LayoutReason` 策略（只有 PlaybackTick 带级联；`snapPosY` 仅连续拖拽） | `_maybeRetarget(stagger:/snapNow:)` + 触摸拖拽跟手 | `lyrics_physics_wall_state.dart` |
| RebuildView 时 `resetPosition`（整墙从下方飞入，不瞬移） | `_flyIn`：新歌/首帧把各行放到视口下方再由弹簧归位 | `lyrics_physics_wall_state.dart` |
| 音译（罗马音）小字 + `showRomanization`（main 已实现） | 与本轮的逐字/间距/弹簧改动合并保留（**译文在上、音译在下**，对齐 AMLL 子节点顺序） | `lyric_line.dart` / `lyrics_layout.dart` / painter |
| 隐藏已唱行（上游 hide passed lines） | `amll.hidePassed`：激活行之前的行整行不绘制；无激活行（前奏/间奏/末尾）时边界取「锚点 + 1」 | `lyrics_physics_wall_painter.dart` |
| 水平对齐（居中/靠左/靠右） | `textAlign` 由布局注册表声明（默认居中；poster/vutron 靠左），段落与逐字盒同源 | `lyrics_physics_wall.dart` / `pages/player/layouts` |

### 2.1 关键常量（与上游一致）

- 未唱 / 已唱透明度：**0.4 / 1.0**（`--dark-mask-alpha` / `--bright-mask-alpha`）。
- 羽化宽度：`wordFadeWidth(默认 0.5) × 字号`。
- 时钟外推上限：**150ms**（上游 `MAX_FRAME_DELTA` 100ms 的同量级取值）。
- 间奏最小空隙：**7000ms**；间奏期间不点亮任何行、锚点停在间奏前一行
  （三点等待动画已移除，见 §3.5 与 `lyrics_shared/lyrics_interludes.dart`，不再有淡入/退场/
  错峰/呼吸等参数）。
- 长音强调门槛：时长 ≥1000ms（CJK 不限字数；拉丁词 2~7 字符）；末词
  `amount×1.6 / blur×1.5 / du×1.2`。
- 级联：`kCascadeStepMs = 50`、`baseDelay /= 1.05`（原有，未变）。

---

## 3. 实现要点

### 3.1 逐字渲染（`lyrics_fragment_render.dart`）

`ui.Paragraph` 不能逐 run 变换，所以：

1. 先按整行文本排一个**居中**「布局段落」，`getBoxesForRange`
   （`BoxHeightStyle.max`）取每个字/词在段落内的盒——自动换行、居中、shaping
   全部由它决定；
2. 每个字/词另排一个**左对齐**小段落，绘制时放到对应盒的原点，因此可以单独
   平移/缩放/加辉光。

「居中」只是默认值：布局段落、逐字盒、译文/音译都按 `AmllPhysicsWall.textAlign`
生成（`poster` / `vutron` 布局声明为靠左，其余居中），缓存键包含对齐值；对齐只
影响水平排布，行高与纵向锚定不重算。

按行缓存（键含文本/字体/字号/字重/宽度/颜色），只保留「激活行 + 淡出中的上一
激活行」（`LyricsFragmentCache.pruneTo`）。

### 3.2 羽化扫亮

当前正在唱的字/词：未唱变体打底 → `saveLayer` 画已唱变体 → 以 x 方向线性渐变
（α 1→0，过渡带宽 `wordFadeWidth×字号`）`dstIn` 裁切。已唱/未唱字直接用对应
变体，无额外图层。**每帧只有 1 层 `saveLayer`**（对比 P1 之前「每行每帧一层」）。

### 3.3 景深

- `blur`：**除高亮行外每一行都失焦**（对齐 AMLL `resolveBlurLevel`），两种画法
  （`LyricsBlurMode`）：
  - **`panel`（默认）**：所有非激活行画进**同一个** `saveLayer`，一次高斯，且在
    1/4 尺寸上做（`ImageFilter.compose` + `matrix` 降采样→模糊→放大）；运动/过渡
    帧不走纹理缓存，稳态则由逐行烘焙接管（见 §3.10，常驻约全视口 1/16）。层数与
    可见行数无关，半径统一 σ=4（`kPanelBlurSigma`，取上游 2~5 的中值偏上，理由
    见 §4）。
  - **`perLine`**：逐行 `saveLayer + ImageFilter.blur`，σ = `min(5, 1 + 距离)`
    ——最贴上游的半径梯度，但每帧离屏层数 ≈ 可见行数。
  - **`lite`（轻量/近似）**：**不跑高斯**，把非激活行「放大 4% + 低透明」重绘一次
    做伪散焦（零离屏层，基准 7.7ms ≈ 无失焦的 6.3ms）。观感是重影式柔化，
    与上游高斯不同 —— 给吃不住任何高斯层的核显/软件光栅。
  - ⚠ 逐行档的 σ **不再折半**：CSS `blur(Xpx)` 的参数就是高斯 σ
    （Filter Effects 规范），AMLL 的 `blur(1+d)` 即 σ=2…5；早先实现误当半径
    折了 0.5，观感只有上游一半强度。
  - 另有收敛：**鼠标悬停时全部取消**（对齐 AMLL `.amll-lyric-player:hover … filter: unset`，
    方便悬停阅读与滚动）；`panel` 档以强度 0~1 平滑归零，不会「啪」地跳变。
- `scale` / `fade` / `blur` 都用**指数趋近**而不是给每行再挂弹簧：行数可达数百，
  逐行弹簧对象 + 逐帧求解不划算，且这三项是纯装饰量。
- 焦点行 = 激活行；无激活行（前奏/末尾/间奏）时用布局锚点，避免整墙瞬间变灰。
  

### 3.4 时钟

`LyricsClock` 以「权威位置 + 本地累加时间」外推，位置/播放状态变化即重新锚定；
同一位置的重复上报不清空外推（配合上限，事件停更时停住）。`performanceMode`
（`animate=false`）下不推开时钟，回到事件驱动 + 直接吸附。

### 3.5 间奏

- 空隙起点 = 上一行**真实唱完**时间（有逐字时取字级结束时间，否则取
  `endMs`＝下一行起始 → 普通 LRC 不产生间奏，与 AMLL 一致）。
- 布局：不再为三点预留额外垂直空间；锚点停在间奏前一行。
- 间奏期间 `active = -1`（不高亮任何行，对齐 AMLL 清空高亮集合），
  **不绘制三点等待动画**（按产品要求移除）。

### 3.6 背景人声

整行被 `()`/`（）` 包裹即 `isBG`（对齐 AMLL `isBackgroundVocalText`），解析期
剥掉最外层括号（逐字行同步剥首尾片段）；该行不继承主行的翻译/音译（TTML
`x-bg` 自带的译文仍保留并计入行高）、字号 ×0.7、透明度 ×0.4，以 `0.4 × 行距`
挂在上一行下方；下一行从其下方继续排（占位，避免与下一行重叠），主行滚动时
同步跟随。

> ⚠ 重建 `LyricGroup` 的地方必须一并保留 `isBG`。目前有两处：
> `parseLyricGroups` 内部（行结束时间后置计算）与
> `services/lyrics/engine/lyric_pipeline.dart` 的 `UncensorLyricProcessor`
> （脏话还原）。后者是 main 的歌词引擎流水线，新增字段时容易漏。

### 3.7 排版度量（间距）

AMLL 的行距不是「行高 + gap」，而是由 `.lyricLineWrapper` 的
`padding: .4em`（上下各一颗）+ `line-height: 1.2` 共同决定；主行、译文、音译
是 `.lyricLine` 内部的三个**块级** div，彼此直接堆叠，不参与 `gap`。
我们据此把度量统一为：

| 量 | 值 | AMLL 对应 |
|---|---|---|
| 主行行高 | `1.2 × 字号` | `.lyricLine` 继承 `line-height: 1.2` |
| 相邻行间距 | `1.0 × 字号` | wrapper 上下 `padding: .4em`（我们放宽到 1.0，见下） |
| 主行↔子行间距 | `0`（视觉间隔仅来自各自半行距） | `.lyricLine` 内块级子元素直接堆叠 |
| 子行字号 | `max(0.5 × 字号, 10px)` | `.lyricSubLine` `max(.5em, 10px)` |
| 子行行高 | `1.5 × 子字号` | `.lyricSubLine` `line-height: 1.5em` |

**测量与绘制必须用同一组度量**：`computeLineHeights`（`TextPainter` 的
`height`）与 painter（`ui.ParagraphStyle`/`ui.TextStyle` 的 `height`）都按上表，
否则行高会与实际渲染漂移。

> 旧实现是「自然行高 + 0.42em 间距 + 0.05em 主↔译间距」，明显比 AMLL 紧，
> 且译文与主行几乎贴在一起；本轮统一到上表。注意 `kMainTranslationGapEm` /
> `kTranslationFontScale` 两个旧常量仍被**简单引擎 `LyricsLegacy`** 使用，
> 不要混用。

> **2026-11-08 行距放宽**：`kLyricLineGapEm` 由 0.8 提到 1.0（+25%）。AMLL 的
> 0.8em 是「上下各 .4em 内边距」的等价物，密集排版下观感偏挤；1.0em 仍保持
> 整行块状滚动的节奏，只是行间呼吸感更足。
>
> **背景人声行「重字」修复**：`computeCenters` 原先把非主行（`isBG`）直接挂在
> 「最近主行」下方，而**下一主行仍从最近主行累计**，导致和声行与下一行在
> 纵向上重叠（带辅词的歌词，如《茫》，表现为上一行压住下一行）。现在一律以
> **紧邻的上一行**为基准累计：背景行用 `0.4 × 行距` 贴住上一行，下一行再按
> 完整行距排在背景行之后，因此背景行也会正常占位、不再被覆盖。
>
> **行块垂直锚定**：`heights[i]` 是「主行 + 译文/音译」的整块高度，但旧 painter
> 只把**主行**居中到 `cy`，译文/音译整体向下探出预留槽位；当下一行是只留
> `0.4 × 行距` 的辅词行时就会被压住（这才是「辅词和上一行重叠」的直接原因）。
> 现在主行从 `cy - heights[i]/2` 起排、子行顺次向下，离屏层范围也取
> `cy ± heights[i]/2`，与 `computeCenters` / AMLL 的整 wrapper 定位一致。
>
> **子行间距归零（2026-11-08）**：旧实现误把 AMLL `.lyricLineWrapper` 上的
> `gap: .3em` 当作「主行↔译文/音译」的间距，导致每个子行多档 0.3em（译文、
> 音译还叠加）。实际该 `gap` 作用于 wrapper 的 flex 子项（整行组 ↔ 背景行
> wrapper）；主行/译文/音译是 `.lyricLine` 内的块级兄弟，直接堆叠。因此
> `kLyricTranslationGapEm` 归零，主↔子视觉间隔只剩半行距（约 0.225em）。

### 3.8 换行弹簧（「高速换行不如 AMLL」的根因）

AMLL 正常播放**不用固定弹簧**，而是按当前行与上一行的时间差自适应
（`lyric-player/base/spring.ts`）：

- 间隔钳制 100~800ms → `ratio = 1 - (interval-100)/700` → `ratio^0.2`（五次方根，
  让 ratio 偏大 → 偏向更快）；
- `stiffness = 170 + ratio × 50`（间隔 100ms → 220，间隔 ≥800ms → 170）；
- `damping = √stiffness × 2.2` → **阻尼比 ζ≈1.1，略过阻尼、不过冲**；
- Seek / 间奏 → 慢速（90 / 15）；歌曲末尾 → 中速（140 / 22）；
- 质量固定 0.9。

我们原来的 `default` 预设是 `0.85 / 11 / 160`，**ζ≈0.47 的欠阻尼**：慢歌看着
「弹」，而高速换行（每行 300~500ms）时弹簧还没稳就换下一行，整墙一直在过冲
抖动——这正是「高速换行效果明显不如 AMLL」的原因。

因此 `default` 预设改为**自适应策略**（`kDefaultSpringPreset`），固定手感
（`smooth`/`responsive`/`jello`/`heavy`）保留给想手动覆盖的用户。

### 3.9 级联（stagger）与飞入
- **级联只在「播放推进换行」时启用**（对齐 `LayoutReason.PlaybackTick`）；
  Seek / 尺寸变化 / 首帧 / 重建一律不加延迟（`disableStagger`）。
- 级联累积规则对齐 AMLL：`if (y_i + height_i >= 0) { delay += 50ms; if (i >= anchor) delay /= 1.05 }`。
- 锚点跨屏跳转时仍然禁用级联（避免行距塌陷），这是我们的额外保护。
- **新歌/首帧整墙从视口下方飞入**（对齐 `RebuildView` 的 `resetPosition`），
  尺寸/字号变化则保留当前位置、由弹簧平滑过渡（对齐 `Resize`）。
- 触摸拖拽 `snapPosY`（1:1 跟手），滚轮走弹簧（对齐 `ContinuousScroll` / `DiscreteScroll`）。
- **高速换行不再吸附（2026-09-21 修正）**：原实现「间隔 ≤250ms 的单步换行直接吸附」
  已移除。AMLL 对换行**一律** `setTargetPosition`（保速弹簧 retarget），高速段靠
  「间隔越短刚度越高（→220）」追赶——不会硬切。我们改为同款：换行全部走弹簧
  （`_restart` 保留当前速度），仅 **seek / 拖拽 / 性能模式 / 禁用动画** 才硬切。
  （回归测试 `高速换行不硬切（降级为整墙刚性滚动）` / `正常速度换行同样走弹簧` 各一。）
- **高速换行降级为整墙刚性平滑滚动（2026-11-18）**：间隔 100~350ms 的密集段里，
  逐行弹簧还没安顿就要换下一条，50ms 级联会把多段未完成的弹簧叠成「按规则追赶」的
  抖动。此时改为**整墙共用一个偏移弹簧**（`_glideSpring`）：
  - 进入：当前行或下一行间隔 ≤ `kFastLineChangeEnterMs`（350ms），且只推进一行、
    位移 ≤ 0.4 屏、非 seek / 间奏 / 拖拽 / 性能模式；
  - 期间：取消逐行级联与逐行独立目标，所有行按同一偏移平移（`y_i = center_i + offset`），
    行距恒定；共享弹簧复用 AMLL 的自适应参数，观感是连续滚动而非瞬移；
  - 退出：带迟滞，当前行与下一行都 > `kFastLineChangeExitMs`（450ms）时才准备退出，
    并等共享弹簧收敛后再交回逐行弹簧（避免半途速度突变）；seek / 跨屏跳转 / 间奏 /
    用户接管立即交回。
  （回归测试 `高速换行降级为整墙刚性滚动` / `低速换行不进入刚性滚动` /
  `高速段结束后带回差退出刚性滚动`。）
  **与 500ms 逐字提前换行的解耦**：`kWordSwitchLeadMs` 只推进 `_c.active`
  （高亮 / 逐字渲染成本前置），布局锚点仍由 `_scrollActiveAt`（预滚）决定；
  密集段没有提前窗口，边界处预滚 600ms 也早于提前 500ms，两者不会互相改写。
  （回归测试 `高速刚性滚动退出时，500ms 逐字提前换行仍生效`。）
- **滚动预滚（对齐 AMLL `applyScrollPreroll`，2026-09-21）**：滚动锚点用**提前的**
  行起点——与前行无重叠提前 600ms（不早于上一组结束），对唱重叠提前 400ms
  （不早于前一行时长的 30%），背景行随主行。视野在开唱前先滚到位，高速换行时
  弹簧因此有提前量。**只影响滚动锚点**，高亮/逐字仍按原始行时间。
  注意间隔/重叠判定用**真实唱段结束**（逐字行取末字结束；AMLL 的 `endTime`
  即此语义），不能用我们的 `endMs`——管线把它统一置为「下一行起点」（覆盖
  窗口），曾导致预滚在生产数据下被整体钳没、滚动只能等行开始硬滚
  （2026-11-08 修复）。
- **逐字行提前换行（`kWordSwitchLeadMs = 500`，2026-11-08）**：换行瞬间的一次性
  成本集中——新激活行构建逐字渲染数据（整行排版 + 每字小段落）、旧行淡出/新行
  淡入、弹簧重定目标；若与逐字扫亮同帧开始（「一边换行一边逐字」）首帧即掉帧。
  因此下一行有真实字级时间轴且开启扫亮时，高亮提前切换（`_highlightIdxAt`）。
  切换点取**理想提前量 500ms 与上一行扫亮结束的较晚者**：间隙吃不满 500ms
  时退化为「上一行扫亮一完成就换行」（不打断正在进行的逐字，但仍把换行成本
  挪出扫亮起步帧）；仅当扫亮越过下一行起点（对唱）才不提前。普通逐行歌词没有
  这些成本，不提前；间奏末尾遇到逐字行时同样提前结束间奏。提前切换后、行正式
  开始前扫亮未起步，`_sweepActiveFor` 加了行开始守卫，不会空跑 60fps 重绘。

### 3.10 性能：只做视口内的工作（2026-09-20）
「屏幕只显示得下这么多行」是这一节所有优化的前提——不动的行不该参与每帧
计算，也不该为了一次字号/宽度变化就整首排版。

| 手段 | 做法 | 省掉的成本 |
|---|---|---|
| **行窗口** | 维持 `[_winStart, _winEnd)`：只有视口 ± 自适应余量（`max(视口高 × 0.6, 180px)`）内的行参与弹簧/过渡；边界按**行本体**（中心 ± 半高）判定，半可见的行也留在窗口内；窗口外 `Spring1D.park()`（**不重建求解器**，不参与每帧） | 换行时不再为全量行重建闭式解（原来每行 3 个闭包）；每帧循环从 O(歌长) 降到 O(视口) |
| **按需测量行高** | 视口外用 `estimateLineHeight()` 估算，进视口才 `computeLineHeight()` 实测；中心用 O(N) 纯算术重算 | 拖字号/改窗口宽度不再为整首逐行 `TextPainter.layout()` |
| **重绘抑制** | `_tick` 只在「弹簧在动 / 过渡在动 / 激活行有逐字片段（扫亮在推）」时才 `notify()` | 整行级歌词（无逐字）不再按 60fps 重绘整墙，只在位置事件（~20Hz）重绘 |
| **失焦（对齐上游）** | 除高亮行外**每一行**都失焦，两档：默认「整层一次 + 1/4 重采样」（运动/过渡帧 1 个离屏层、像素量 1/4，半径统一 σ=4；稳态转逐行烘焙，见下表）；可切「逐行 σ=`min(5,1+距离)`」（最贴上游梯度）；悬停时全部取消 | 逐行档是本机基准里最贵的一项（900×600 场景：无失焦 6.3ms → 逐行 28.5ms）；整层 1/4 重采样降到 16.2ms 且层数恒定。见 `docs/player-render-optimization.md` §4.2 |
| **失焦档位可选（用户决定）** | `amll.blurQuality`：自动 / 流畅（整层）/ 轻量（零高斯伪散焦）/ 画质（逐行）/ 关闭；**显式档位不吃自动降级** | 机器差异太大（独显/核显/无 GPU），把权衡交给用户；自动档才带兜底 |
| **失焦自动降级** | 帧预算守卫（`LyricsBlurBudget`）：歌词墙在动时若连续多帧「光栅超 14ms 且 UI 线程正常」，就 latch 成关闭失焦（只降不升） | 不同机器（独显/核显/软件光栅/Windows Impeller）差一个数量级，编译期猜不出来；宁可不糊也不要卡 |
| **字体上限** | 字号可调范围 14–**60px**（原 38px 上限偏小） | — |
| **整层档稳态烘焙**（D2a，2026-11-03） | 稳态时把每个非激活行烘焙成 1/4 逻辑分辨率小图（含 σ=4 失焦），每帧只贴图 + 画激活行；绘制路径**只查不烘**，缺行当帧回退逐行高斯、后续稳态帧每帧预取 1 张 | 稳态帧的整层 `saveLayer` 与全部非激活行段落重放一并消失；缓存与位置无关，换行只烘新进入视口的行。像素等价验收见 `docs/player-render-optimization.md` §4.2c |

> 前置条件是 `Spring1D.park()`：视口外的行停在目标位置但**不重建求解器**
> （`_settled = true`，`update()/arrived()` 直接返回），等它进视口时再由
> `setTarget/hardSet` 按当时位姿重建——否则「窗口外不参与」会在重新进入时跳变。
>
> ⚠ `park()` 只停驻、不重建解算器，旧轨迹的 `_pos/_vel` 成为残值。必须用
> `_solverValid` 标记把它挡掉（停驻态初速度按 0 处理）：否则「倒带」后重新
> 入窗的行会把停驻前的速度注入新运动，冲过目标、叠到当前行上（表现为
> 「下方展示过的歌词在后方叠层/换行」）。回归测试见
> `test/lyrics_amll_spring_test.dart`（park 后 setTarget 不继承速度）与
> `test/lyrics_amll_engine_test.dart`（倒带后继续播放不叠行）。

### 3.11 交互：悬停/手动浏览取消失焦、拖动进度条高亮跟随

- **悬停取消失焦**：`MouseRegion` 进入歌词区时把窗口内各行的失焦目标设为 0，
  整层档与逐行档都按 `kBlurTau`（~0.22s）**平滑过渡**到 0，移出后同样平滑恢复
  （原实现为瞬切，观感生硬）。对齐 AMLL `:hover … filter: unset` 的意图——方便
  用户悬停阅读/滚动，但不做生硬的即时跳变。
- **手动浏览态（`isUserScrolling`）**：拖拽/滚轮后的 5s 窗口内，除冻结自动
  滚动外还要保持「可读」——所有行失焦目标归 0，行透明度不再按离播放位置的距离
  压暗（背景行仍 ×0.4）。对齐 AMLL `computeLineBlur` 在 `isUserScrolling` 时直接
  返回 0、`computeGroupPresentation` 仍给 1.0 的行为。
- **高亮与布局解耦**：手动浏览期间只冻结**滚动锚点**，`active`（高亮行）与间奏
  锚点仍按播放位置推进，不会卡在开始浏览时的那一行；5s 回弹时按**当前**播放
  位置重新取锚点，避免「先弹回旧行再跳新行」。
- **拖动进度条时高亮跟随**：`PlayerLyricsBlock(dragMs:)` 在拖动期间用**拖动位置**
  驱动歌词（高亮与滚动跟手指），并冻结内部时钟（拖动位置是用户目标，不是播放
  推进，不能外推）。播放条那行当前歌词（`_ProgressLyric`）同样跟随。
  由于拖动位置是连续大跳变，会走 seek 路径（慢速弹簧、无级联）——
  高亮立刻跟上、整墙平滑滑过去，而不是瞬移。

### 3.12 隐藏已唱行（`amll.hidePassed`）

设置页「歌词 → 歌词墙 → 隐藏已唱行」（默认关）。开启后 painter 收集可见行时
直接跳过「激活行之前」的行：不绘制，也不参与失焦、烘焙与边缘渐隐。边界取
`active >= 0 ? active : anchor + 1`——前奏 / 间奏 / 已播完没有激活行时，当前
锚点行仍保留，不会把整墙清空。高亮与滚动锚点逻辑不变，关掉后画面与未开启时
完全一致。

### 3.13 多声部对唱分栏（`ttm:agent`，2026-12-20；Apple TTML 声部模型 + SPlayer-Next 视觉规则）

TTML 用 `ttm:agent` 标注演唱者。视觉规则参照 SPlayer-Next
（`parseTTML.ts` / `parseLyS.ts` / `renderer.css`，本地参考提交 `09e48eaa`；仅取
交互与视觉规则，Dart 侧独立实现），数据模型升级为 Apple TTML 的完整
agent 模型：

- **完整解析 agent 与元数据**：`parseTtmlDocument` 返回 `TtmlDocument`
  （`groups` + `agents` + `meta`）；`LyricAgentInfo` 保留 `id` / `type`
  （`person` / `group` / `other` / `unknown`）/ `ttm:name type="full"`；
  `amll:meta`（`isrc` / `ncmMusicId` / `qqMusicId` / `appleMusicId` /
  `musicName` / 可重复的 `artists`）按 key 保序存为值列表。`parseTtmlLyrics`
  保持只返回歌词行的既有签名。`LyricGroup` 新增 `agentId`（保留原始
  `ttm:agent`，多 agent 齐唱为空格分隔原值）、`agentType` 与
  `vocalSide`（`left` / `right` / `center`；null = 未标声部），`isDuet`
  保留为 `vocalSide == right` 的兼容 getter。
- **声部 → 水平轨道**：非 group 的声明按文档顺序交替分轨（`v1` → 左、
  `v2` → 右、`v3` → 左、`v4` → 右……）；`type="group"`、Apple / AMLL 约定
  的合唱 id `v1000`、多 id（空格分隔的齐唱）→ 居中（`center`）；无
  `ttm:agent` 的主行为 null。未声明的单个 id：主声部（第一个
  `type="person"`，缺省 `v1`）→ 左，其余 → 右（兼容只标 `v2` 的 TTML）。
  祖先元素（`<tt>` / `<body>` / `<div>`）上的 `ttm:agent` 会继承到 `<p>`；
  背景人声（`x-bg`）未单独标注时继承主行的 `agentId` / `agentType` /
  `vocalSide`，显式标注则按自身判定。`UncensorLyricProcessor` 与
  `parseLyricGroups` 的行结束重算都保留这三个字段。
- **词级 `ttm:agent` 换人（单行左右混排）**：`<span ttm:agent>` 优先于行 /
  祖先 agent；`LyricFragment` 保留片段级 `agentId` / `agentType` / `vocalSide`
  （后处理与平衡换行重建时保留）。一行内带内容的片段出现 ≥2 个不同轨道时，
  两墙不拆行，而是按有效轨道拆成最多三列（左 / 中 / 右）在同一垂直行块内并排
  绘制：左列贴左、右列贴右、居中列居中，列间留 6% 间隙、列宽等分；每列独立
  平衡换行与逐字扫亮，行高取各列最高者，译文 / 音译仍挂整个行块下方。只有
  同一声部 span 的行仍是普通单行逐字卡拉 OK；混排行在 `LyricsDuetPlan` 中保持
  整行宽度（内部列宽由 `lyrics_mixed.dart` 计算），不启用左右轨道缩进。
  混排由设置 `lyrics.duetMix`（设置页「歌词 → 歌词墙设置 → 词级对唱混排」，
  默认开）控制：关闭后忽略片段级声部，混排行按整行声部 / 普通单行回落。
- **三轨分栏布局**：整首出现任意右侧声部行即启用分栏——左侧行靠左、
  右侧行靠右、居中行保持 `TextAlign.center`；无右侧行时完全保持原版式。
  分栏开启后非背景、非居中的行在对侧让出 15%（视口 ≤600px 时 8%）宽度，
  长行不会横跨中线；背景行与居中合唱行保持整行宽度。排版宽度同步传给
  行高实测与平衡换行（`WallGeometry` / 引擎按需测量），避免绘制与占位不一致。
  第 3 个及以上个人声部不再被压到同一右侧，而是按 agent 顺序左右交替。
- **缩放锚点**：激活行缩放锚点逐行取对齐边（`lyricsScaleAnchorX`），右对齐
  与居中行放大时不会整体漂移；两墙主行 / 译文 / 音译 / 逐字片段统一按行
  分栏原点绘制，缓存键含 `textAlign` 与 `maxWidth`，不会串用。
- **非 TTML 来源的说话人标记（KRC / QRC / YRC / LRC 等）与 TTML 声部
  校准**：实测 NetEase / QQ / Kugou 的同曲歌词都用相同的独立 `说话人：`
  行（如《春娇与志明》的 `Jcool：` / `Vai：` / `欧阳：` / `留：` /
  `Garyu：`），这些名字只说明「换人」，不说明谁和谁同属一个声部，按首名
  当主唱、其余都放右侧会把同组男声成员全判成对唱。引擎改为：识别到 ≥2 个
  标记行且 ≥2 个不同说话人时，取 AMLL DB TTML 的 `ttm:agent` 逐行声部
  （不覆盖平台歌词；TTML 覆盖开关关闭也会为声部校准取元数据并共用缓存，
  仅当平台歌词带说话人标记才发请求，预算 4s；当前平台不支持或未命中时借
  来源顺序中的 NetEase / QQ 歌词匹配拿到跨源 id 再查对应 TTML）。用归一化
  文本 + 时间把平台歌词逐行对齐到 TTML，按每个说话人落在左 / 右 / 居中
  声部的票数决定其轨道，并回填对应 `agentId` / `agentType` / `vocalSide`
  到平台歌词（保留平台翻译 / 音译 / 逐字标签）；标记行本身从可见歌词移除。
  无 TTML 有效票时仅恰好两种说话人保留「先出现者左、另一人右」的二元兜底，
  3 人及以上不做名字推断（只隐藏标记行、不启用分栏）。仅认「整行短名字 +
  末尾冒号」，不做行内 `男：歌词` 前缀猜测。
- **`amll:meta` 校验与跨平台别名缓存**：声部校准取到 TTML 后，用
  `musicName` / `artists` 与当前曲目做保守校验——元数据缺失放行；歌名与
  歌手同时存在时任一维度相符即放行（包含或短文按序覆盖 ≥60%，兼容版本后缀
  / 夹字标题），两者都不符则拒绝并继续下一来源，避免搜错版本把声部标错。
  校验通过的文档把 `ncmMusicId` / `qqMusicId` 作为别名写入同一份 TTML 缓存
  （`netease` / `qqmusic` 键），后续同曲从任一平台可直接命中。
- **未纳入本轮**：SPlayer 的间奏圆点右对齐（我们的间奏三点动画已按产品要求
  移除）、其 LyS 格式属性码（当前歌词来源不产出 LyS）；`--lp-duet-color` 在
  SPlayer 默认也回落主色，暂不额外着色。

---

## 4. 与上游的刻意差异 / 简化

| 项 | 差异 | 原因 |
|---|---|---|
| 颜色模型 | 保留 `playedColor`/`unplayedColor` 双色（上游单一 `--amll-lp-color` + 蒙版 α） | 既有用户设置与主题色联动；扫亮段用 played 色的 0.4/1.0，语义等价 |
| 非激活行透明度 | 距离渐淡 + 下限 `inactiveAlpha`（上游：动态词 1.0、非动态 0.2）；**手动浏览期间恢复 1.0** | 双色模型下需要更明显的层次；仍可由设置调节 |
| 逐字变换粒度 | 以 `LyricFragment` 为单位（CJK 多为单字）；上游对强调词再拆 grapheme | 片段已经是字/词级，收益有限、复杂度显著 |
| 强调的作用范围 | 激活行内满足门槛的字符 | 与上游 `enable()` 只作用于高亮行一致 |
| 背景人声位置 | 恒在主行**下方**（上游按时间可上可下、带 80px 滑入） | 简化；滑入动画后续可加 |
| 上下边缘渐隐 | **已实现（2026-11-03）**：默认 `wall` 逐行 alpha（零离屏层），可切 `shader` / `off`（见 §5） | AMLL 无此效果，属我们的阅读增强；不改变主体观感 |
| 翻译显示 | 全屏播放器恒显示译文；设置项只作用于播放条迷你歌词 | 产品决策：避免全屏下误关后读不到译文 |
| 手动浏览回归 | 除「下一行开始时 ≥500ms 未滚动」外，另保留 5s 无操作兜底 | 长间奏里不会把用户永久留在浏览态 |
| 弹簧预设 | 保留 `smooth/responsive/jello/heavy` 固定手感供覆盖 | 上游没有预设概念；`default` 已与上游一致 |
| 轻量档（`lite`） | 用「放大 4% + 低透明重绘」近似散焦，不是高斯模糊 | 零离屏层、成本几乎为零；给连 1 层高斯都吃不住的核显留一个「有景深但不卡」的选项，观感差异在文档与设置文案里写明 |
| 失焦半径分布（整层档） | `auto`/`fast` 档用**统一** σ=4，而不是上游的逐行梯度（σ 2→5） | 整层一次 = 层数恒定、成本可预测；半径梯度是次要成分（「除高亮行外都糊」才是主要成分）。σ 取中值偏上让悬停「模糊↔清晰」对比更明显。要梯度可在设置里选 `quality`（或 `ARCHOERA_LYRICS_BLUR=perline`） |
| 换行平衡 / ruby / 对唱 | **换行平衡（2026-12-02）与多声部对唱分栏（2026-12-20）已实现**：换行平衡由 AMLL 墙主行 / 译文 / 音译共用 `lyrics_shared/lyrics_balance.dart`；对唱按 Apple TTML 多 agent 模型解析 `ttm:agent`（`agentId` / `agentType` / `vocalSide` 左·右·居中），经 `LyricsDuetPlan` 分栏（15% / 窄屏 8% 对侧缩进，group 与多 agent 齐唱居中），两墙共用（见 §3.13）。ruby 仍待专项 | 属数据模型/排版层，ruby 另立专项 |

---

## 5. 开关与成本

| 开关 | 默认 | 作用 |
|---|---|---|
| `lyrics.engine` | `legacy` | 歌词模式：`legacy` 默认列表 / `wall` 四层重写歌词墙 / `amll` 旧 AMLL 实现（设置页「引擎」三段切换） |
| `lyrics.fontSize` | `18`（14–**60**） | 字号上限提到 60px |
| `lyrics.adaptiveFontSize` | `true` | 字号随窗口高度缩放（三种模式共用；关闭后严格用 `lyrics.fontSize`） |
| `lyrics.fontWeight` | `600` | 激活行字重（非激活固定 w400，对齐上游层次） |
| `amll.blurQuality` | `auto` | 失焦档位：`auto` 自动（整层档起步 + 帧预算兜底）/ `fast` 流畅（固定整层档，1 层 + 1/4 重采样）/ `lite` 轻量（零高斯伪散焦，弱核显可用）/ `quality` 画质（固定逐行 σ=`min(5,1+距离)`，最贴上游、最吃 GPU）/ `off` 关闭。**显式档位不吃自动降级**（决定权交给用户）。旧键 `amll.enableBlur=false` 自动迁移为 `off` |
| `ARCHOERA_LYRICS_BLUR` | 未设 | 诊断/AB 用环境变量：`perline` / `panel` / `off`。显式指定时会**禁用自动降级**（便于对比真机手感） |
| `render.lyricsEdgeFade` | `wall` | 歌词区上下渐隐实现（设置页「性能 / 渲染 → 歌词边缘渐隐」）：`wall` 逐行 alpha（零离屏层）/ `shader` 遮罩层 / `off` |
| `ARCHOERA_LYRICS_FADE` | 未设 | 覆盖设置页「性能 / 渲染 → 歌词边缘渐隐」：`wall` / `shader` / `off`（优先级更高，便于现场 A/B） |
| `lyrics.duetMix` | `true` | 词级对唱混排：同一行内不同声部按左 / 中 / 右列并排；关闭后忽略片段级声部、整行回落显示 |
| `amll.enableScale` | `true` | 关掉非激活行缩放 |
| `amll.inactiveAlpha` | `0.45` | 非激活行透明度下限 |
| `amll.wordSweep` | `true` | 关掉后激活行走整行模式（无逐字） |
| `amll.hidePassed` | `false` | 隐藏已唱行：激活行之前的行不绘制（无激活行时边界取锚点 +1），见 §3.12 |
| `amll.alignFraction` | `0.5` | 激活行锚定位置 |
| `amll.springPreset` | `default` | 滚动弹簧手感 |
| `preset.performanceMode` | `false` | 吸附所有过渡、不推开时钟 |

**成本提醒**：本机（WSL、无 GPU、软件光栅）900×600 / 26 行 / 连续滚动的
headless 基准：无失焦 **6.3ms**、逐行失焦 **28.5ms**、整层 1/4 重采样 **16.2ms**
（明细见 `docs/player-render-optimization.md` §4.2）。也就是说**逐行档在弱机上
必然爆帧**——这正是默认改成整层档、并加「帧预算自动降级」的原因。
真机 GPU 上的绝对值会低很多，但「层数/像素量决定成本」这个排序不变；
`ARCHOERA_LYRICS_BLUR=perline|panel|off` 可在真机上直接对比。

---

## 6. 测试

- `test/lyrics_amll_engine_test.dart`：时钟外推/钳制/重锚、缓动曲线、
  间奏识别（不再绘制三点）、背景人声解析（含逐字剥括号）、逐字渲染几何与回退、
  **行纵向弹簧策略**（Seek/间奏/歌末/按间隔自适应/阻尼比 ζ≈1.1）、
  **排版度量**（间距常量、中心距、音译＋译文计入行高）、
  **罗马音与背景人声共存**（解析挂载、重建保留 `romaji`+`isBG`）、
  以及墙体行为（插值推进、淡入、缩放、按距离失焦、间奏期高亮清空、缓存有界、
  羽化扫亮像素级验证、音译行渲染、背景行只占 0.4× 行距（不占独立整行槽位）、
  **高速换行降级为整墙刚性滚动**（行距恒定 / 低速不降级 / 迟滞退出））。
- `test/lyrics_blur_budget_test.dart`：失焦档位解析（auto/fast/lite/quality/off 映射、
  显式档位不吃降级、环境变量覆盖优先级、`LyricsBlurQuality.parse`）与帧预算守卫
  （窗口未满不下结论、达阈值才降、UI 线程卡顿不计入）。
- `test/lyrics_bake_test.dart`：整层档稳态烘焙（稳态走贴图、换行/seek/浏览回退、
  换行只烘新进入视口的行、与逐行高斯路径的像素等价）。
- `test/amll_physics_wall_test.dart`：锚点/高亮分离、seek 与高速换行、左右对齐渲染。
- `test/lyrics_wall_test.dart`：四层重写引擎的时间轴（预滚/间奏/逐字提前/背景行）、
  几何（中心累计/可见窗口）、运动（逐行指数跟随的收敛、无过冲与刚性行距）、组件行为
  （seek、高速推进、悬停失焦归零、帧预算降级、拖拽有界、点击 seek）、
  稳态烘焙（稳态贴图生效、换行/悬停回退与恢复、开关关闭、销毁释放）。
- `test/lyrics_edge_fade_test.dart`：逐行渐隐曲线的停点/夹紧/单调性、`wall` 与
  `shader` 的差异只在上下边缘带、环境变量解析。
- `test/lyrics_track_switch_test.dart`：切歌时新歌词解析期间不得把上一首的结果
  当作当前曲目。
- `test/lyrics_duet_test.dart`：对唱分栏（无对唱不启用 / 左侧左对齐 / 右侧右对齐 /
  居中三轨、居中合唱保持整行宽度）、词级单行左右混排（列分组 / 槽位 / 整行宽 /
  长列换行测量 / 两墙像素验证左右并排 / 关闭 `duetMix` 后两墙回落居中）、
  说话人标记与 TTML 声部行对齐（多人
  合唱按真实声部分组、保留 `agentId` / `agentType` 与居中轨道、标记行移除、
  平台翻译保留、无 TTML 时两种说话人兜底 / 三人以上不推断）、15% 与窄屏 8%
  分栏缩进、`WallGeometry` 分栏宽度实测、水平缩放锚点、AMLL 墙与新歌词墙的
  左右分栏像素验证。
- `test/lyrics_ttml_parser_test.dart`：TTML `ttm:agent` 主唱/对唱判定、背景人声
  继承与显式覆盖、多 agent / `type="group"` 齐唱不算对唱、完整多 agent 模型
  （`agentId` / `agentType` / 左右交替 / group 与 `v1000` 居中）、祖先 `div`
  继承、词级 `span ttm:agent` 保留为单行混排片段与同声部逐字保持，以及
  `amll:meta` 元数据解析。
- `test/lyrics_engine_test.dart`：TTML 声部校准（开关关闭也取元数据、跨源 QQ
  mid）、`amll:meta` 校验通过后回写跨平台 id 别名、元数据不匹配时拒绝并继续
  跨源取正确声部。
- `test/lyrics_prefs_test.dart`：`amll.blurQuality` 默认/写入/非法值回落/
  旧键 `amll.enableBlur=false` 迁移；`lyrics.duetMix` 词级对唱混排开关默认开启
  与读写。
- `lyrics_amll_engine_test.dart` 另含：整层档为默认且强度收敛、悬停归零/恢复、
  强制逐行档仍按距离失焦、关闭档恒不失焦、轻量档伪散焦不抛异常、
  连续掉帧自动降级且只降不升、显式档位（流畅/轻量/画质）不吃降级。
- 既有回归：`test/lyrics_amll_engine_test.dart`（锚点 / seek / 换行弹簧（含高速刚性滚动降级）/
  滚动预滚 / 视口窗口 / 倒带）、`lyrics_amll_spring_test.dart`（含新度量下的行高断言）、
  `lyrics_paragraph_cache_test.dart`、`lyrics_legacy_test.dart`、
  `lyrics_engine_test.dart`（main 的引擎流水线 / 罗马音）全绿。

### 6.1 与 main 的合并注意（2026-09-20）

本工作最初基于 `ArchoeraOS` 分支（main 的下游、不回并 main），后发现
`origin/main` 已有「歌词引擎流水线 + 罗马音」改动，遂整体迁到
`feat/lyrics-amll-alignment`（基于 `origin/main`）并逐文件合并。要点：

- `LyricGroup.romaji`、`parseLyricGroups(romaji:)`、`LyricMatchResult.romaji`
  链路（`apis/lyric` → `engine/lyric_decoder`）、`showRomanization` 偏好
  （`prefs_player.dart`）全部保留；
- 排版/绘制顺序为 **译文在上、音译在下**，两者各自计入行高与离屏层范围；
- **新增 `LyricGroup` 字段时**，除了 `parseLyricGroups` 的行结束时间后置计算，
  还必须检查 `engine/lyric_pipeline.dart` 的 `UncensorLyricProcessor`
  （以及任何其它重建 `LyricGroup` 的位置）；
- 我们上一轮在旧 `stores/lyrics_provider.dart` 里加的 `isBG` 保留逻辑已失效
  （main 把后处理挪进了 `LyricPipeline`），改为在 `UncensorLyricProcessor` 中保留。

---

## 7. 解析格式补齐 + AMLL DB TTML 覆盖（2026-09-30；2026-11-15 补充行内 QRC / 流媒体源）

> 起因：部分歌词（尤其 QM 逐字）显示异常。对照 SPlayer-Next / AMLL 的
> `parseQRC` / `parseLRC` / `bg.ts` / `parseTTML` 补齐解析层。

### 7.1 QRC（QM 逐字）

云端 QRC 是 **XML 外壳**（`<Lyric_1 LyricContent="[0,2250]晴(0,160)天…"/>`），
且字级为 `字(绝对起始,时长)`（文字在前、时间为绝对毫秒）。此前
`parseLyricGroups` 只认 `[mm:ss.xxx]` + `<相对,时长>`，QRC 解析为 **0 行**，
引擎随即把 QM 当成「无歌词」回退到别的平台（或空）——即「部分歌词显示异常」。

- 新增 `convertQrcToYrc`：解 XML 外壳（含实体还原）→ 归一化为
  `[m:ss.xxx]<相对起始,时长>字`，复用既有逐字管线；对齐 AMLL `parseQRC`
  的字级切分（裸括号仅在 `(` 后紧跟数字时才算时间标记）。
- 归一化放在**解码器**（`parseLyricGroups`）而非抓取层：历史缓存里未解包的
  QRC 也能恢复。
- QM 的 **罗马音同样是 QRC**（`romajiFormat` 标为 qrc）：`_parseSubLines`
  按 `translationFormat` / `romajiFormat` 解析子行并剥残留字级标签。

### 7.2 增强 LRC / ESLRC

- **ESLRC**：`[mm:ss.xx]<mm:ss.xxx>字`（尖括号内为时间；末尾空标签 = 行尾）；
- **增强 LRC**：行内 `[mm:ss.xx]字[mm:ss.xx]字`（标签之间的文本归属前一个标签）；
  仅当「标签之间确有文本」才视为逐字，`[t1][t2]重复行` 这类纯多标签仍按重复行展开。
- **行内 QRC（混合行，2026-11-15）**：标准 LRC 行头 + 正文里的 `(起始,时长)`
  字级标记（服务端富歌词生成时会把 QRC 标记原样带进正文，如
  `[00:00.000]我只能离开 (3160,632)夏…`）。判定：至少 2 个标记且起始时间
  非递减、时长 1~60s，或单个标记位于行尾；首个标记前的文字归行首。

### 7.3 行内尾随和声（对齐 AMLL `splitTrailingBackground`）

`主歌词（和声）` 拆成主行 + 紧随的 `isBG` 子行：

- 整行括号包裹仍走原有整行 `isBG`；日文注音「漢字（かんじ）」不拆；
- 普通行：子行与主行**同时间**，引擎同时覆盖时优先高亮非背景行（主行不丢高亮）；
- 逐字行：子行取背景段首字时间为起点，片段重基到子行时间（可独立扫亮）；
- `endMs` 后置计算中，同时间背景子行不占用主行的「下一行」边界。

`lyrics_physics_wall_state.dart` 的 `_activeIdxAt` / `_scrollActiveAt` 改为
「同时覆盖时优先非背景行；仅无主行覆盖时（独立和声段）背景行才接管」。

### 7.4 AMLL DB 在线 TTML 覆盖

- 抓取：`apis/lyric/ttml.dart` 原已具备 `fetchTTML` + 缓存；补
  `fetchTTMLOverlay` 作为渲染端入口（与 `prefetchTTML` 共享 inflight）；
- 解析：新增 `services/lyrics/ttml_parser.dart`（自带容错 XML 扫描器，零新增
  依赖）→ `List<LyricGroup>`，支持逐词 `<span begin end>`、`x-translation` /
  `x-roman`（按语言择优）、`x-bg` 背景行；
- 引擎：`LyricsEngine.resolve(enableTtmlOverlay:)` 先试 TTML，命中即返回，
  否则照常平台来源回退（对齐 AMLL 把 `ttml` 排格式首位）；
- 设置：`lyric.enableOnlineTTMLLyric` / `lyric.amllDbServer`（默认关 / 默认
  官方模板），UI 在「设置 → 歌词」；
- **偏好实时读取**：`AppPrefs` 快照由根组件刷新，经 `setRuntime(getSetting:)`
  暴露给 apis 层（此前 `getRuntime().getSetting` 恒返回 null，TTML 开关永远
  不生效）；
- 修复 `_fetchOne` 的**自等待死锁**：`whenComplete` 回调此前返回
  `_inflight.remove(key)` 的结果（即该 Future 自身），会让完成回调等待自己而
  永久挂起。该 bug 因功能未接通从未暴露，接通后即触发。

### 7.5 流媒体逐字歌词归一化（2026-11-15）

`StreamingLyricSource`（Subsonic / Jellyfin / Songloft）只使用服务端自带的
歌词：`lyric` 整行、`tlyric` 翻译、`lxlyric` 逐字、`rlyric` 罗马音；逐字与
罗马音服务端没给就不展示，**客户端不主动在线抓取**（`preferRich` 只决定有多份
候选时是否优先逐字）。仅 ArchoeraMvsync 服务端 + 曲库无内嵌歌词时才返回
`fetchOnline`，由本机按用户来源顺序补全（标准 Subsonic 客户端不受影响）。

服务端逐字有四种形态，`detectStreamingLyricFormat` 按「新版 YRC →
YRC/KRC/ESLRC → QRC」识别，`normalizeStreamingWordLyric` 再归一化：

| 形态 | 处理 |
|---|---|
| 传统 YRC/KRC/ESLRC（`<rel,dur>字`、`<mm:ss>字`） | 原样交给引擎 |
| 新版 YRC（`[ms,dur](绝对起点,dur,flag)字`） | `convertNeteaseNewYrc` → 传统 YRC |
| QRC（`[ms,dur]字(start,dur)`） | 原样（引擎按 `qrc` 自行归一化） |
| 非标准 `[ms,dur]<rel,dur>字` | 只把行头改写成 `[mm:ss.xxx]` |

翻译 / 罗马音的同一套行头也归一到 LRC（新 YRC 走
`convertNeteaseNewYrcToLrc`，其余改写行头并剥字级标签）。

### 7.6 测试

- `lyrics_amll_engine_test.dart`：QRC（XML/纯文本/裸括号/罗马音）、增强 LRC /
  ESLRC、尾随和声（普通行 / 逐字行 / 日文注音保护）、同时间背景子行不抢高亮、
  独立和声段仍可高亮；
- `lyrics_ttml_parser_test.dart`：真实 62 行样例 + 角色 / 语言 / 背景 / 时间
  推断 / 容错；
- `lyrics_engine_test.dart`：TTML 覆盖优先 / 未启用回退 / 非 TTML 平台不请求；
  平台说话人标记的 TTML 声部校准（开关关闭仍取元数据、跨源 QQ mid 取声部）；
- `lyrics_prefs_test.dart`：TTML 偏好默认值 / 写入读回 / 非法模板回落；
- `streaming_lyrics_test.dart`：新版 YRC 不被误判为 QRC、传统 YRC 原样、
  新版 YRC 转换、`[ms,dur]` 行头改写、QRC 原样交引擎。

## 8. 普通逐行歌词不做逐字（2026-09-30 引入，2026-11-08 移除）

> 历史：曾用 `SyntheticSweepProcessor` 按行窗口把单行 LRC 切成「假逐字」，
> 让主行、翻译、音译都按估算时间连续扫亮。但推算出的时间轴并非源数据，
> 长行 / 快歌会出现与演唱不同步的假动画，翻译 / 音译逐字也反而干扰阅读。

现状：

- 逐字扫亮只在**真实字级时间轴**存在时启用（YRC/QRC/KRC、ESLRC、增强 LRC、
  TTML 等），判据为 `LyricGroup.fragments`（子行同理，看
  `translationFragments` / `romajiFragments`）非空。
- 普通单行 LRC（含其翻译 / 音译）整行切换点亮：主行走整行段落路径，子行同样
  整段点亮，不再逐字扫亮，也不触发长音强调。
- 相关代码已删除：`SyntheticSweepProcessor`、`synthesizeSweepFragments`、
  `LyricFragment.synthetic`、偏好键 `amll.syntheticSweep` 与设置开关。

## 9. 四层重写引擎（2026-11-22）

> 依据 §0 的维护原则：AMLL 仍是**观感参考**，不是实现基准。本轮把墙体
> 算法整体重写为独立模块 `app/lib/widgets/player/lyrics_wall/`，与
> 旧 `lyrics_amll` 并列。用户可在设置里通过歌词模式选择：
> `legacy`（默认）/ `wall`（新四层引擎）/ `amll`（旧实现，保留作对照）。

### 9.1 分层

| 层 | 文件 | 职责 |
|---|---|---|
| 时间轴 | `wall_timeline.dart` | 一次构建只读索引：覆盖行、逐字提前换行、预滚起点、间奏、锚点/未来行 |
| 几何 | `wall_geometry.dart` | 行高估算 + 窗口内实测、自然中心、可见窗口二分、锚点目标偏移 |
| 运动 | `wall_motion.dart` | **逐行指数跟随 + 锚点先行级联**（无过冲/回弹）、激活行放大/推开邻行 + 可见行淡入/失焦过渡 |
| 渲染 | `lyrics_wall_painter.dart` | 逐字扫亮、景深档位、上下渐隐、段落/片段缓存 |
| 烘焙 | `wall_bake.dart` | 整层档稳态逐行烘焙：1/4 逻辑分辨率贴图，缓存与位置无关 |

状态机 `lyrics_wall.dart` 只做三件事：把播放位置喂给时钟、把尺寸/手势
翻译成滚动目标与用户偏移、把结果写进 `WallFrame` 交给 painter。

### 9.1.1 两墙共用层（`lyrics_shared/`）

AMLL 墙与四层墙只在时间轴/运动/几何模型上分叉；以下组件由两墙共用，
避免同一套渲染逻辑各写一份：

| 组件 | 文件 | 职责 |
|---|---|---|
| 播放时钟 | `lyrics_clock.dart` | 事件位置 + vsync 外推（上限 150ms），暂停严格贴锚点 |
| 间奏 | `lyrics_interludes.dart` | 7s 空隙识别，支持传入行真实结束时间 |
| 烘焙缓存 | `lyrics_bake_cache.dart` | 物理分辨率栅格 → 1/4 降采样 → blur(σ·k)，逐行缓存/预取/淘汰 |
| 文本样式 | `lyrics_text_style.dart` | Paragraph/TextStyle/段落排版 |
| 行文本 | `lyrics_line_text.dart` | 平衡换行、整行段落、译文/音译小字、逐字渲染缓存 |
| 逐字绘制 | `lyrics_fragment_paint.dart` | 三态逐字绘制 + 羽化扫亮，位移/缩放由调用方注入 |
| 布局/换行 | `lyrics_layout.dart` / `lyrics_balance*.dart` | 实测行高、平衡换行与缓存 |
| 段落/逐字缓存 | `lyrics_paragraph_cache.dart` / `lyrics_fragment_render.dart` | 可见窗口内缓存，内存 O(视口) |
| 失焦预算 | `lyrics_blur_budget.dart` | 掉帧检测与自动降档 |

### 9.2 与旧实现的关键差异

- **锚点先行 + 逐行挤压 + 无回弹**：每行各自持有目标位置，换行时高亮行
  延迟 0，其余行按距锚点行数延迟（基准 24ms/行，最多 6 步），上下行再被
  带过去，过渡中锚点与邻行的行距被短暂压小，形成挤压感。步长不是固定值：
  按本轮换行位移与可见窗口内的最小视觉行距反解，保证挤压最多吃掉
  `kWallCascadeSqueezeRatio`（0.4）的行距；多行歌词 / 大字号时步长自动
  缩短，极端情况降为 0（整墙同步）。固定 24ms 在 60px 字号 + 4~5 行歌词
  时实测过渡中重叠约 70px（「歌词堆在一起」），自适应步长后最小行距始终
  为正。相邻行按距离指数衰减最多推开 2px，形成「高亮行占位、其它行让位」
  的挤压感；高亮行本身保留整行 6% 放大（随淡入平滑过渡），**逐词强调只
  在墙引擎移除**（不做放大/推挤/bob，只保留基础上浮，避免行尾单字突出；
  AMLL 引擎保持原样）。行缩放保留可选的未激活行缩小（0.97），其锚点跟随
  声明式对齐：水平左/中/右分别固定内容区左缘/中心/右缘；垂直以锚定位置
  （`alignFraction × 视口高`）为中心留一行高度的连续过渡带，近处锚行中心、
  远处锚向视口边缘，既避免贴边裁切，也不会在归位瞬间翻转锚点造成向下跳变。
  拖拽/seek 才全部同步、不加级联。
- **无回弹**：位置用指数衰减逼近目标（`resolveWallFollow` 只给时间常数），
  不引入速度量，因此**永远不会冲过目标再弹回来**；到达阈值即吸附。
  密集换行（≤350ms）、跨屏跳转、间奏、seek、歌末分别选择时间常数，
  与 AMLL 墙不同，本引擎**不切整墙刚性滚动**：密集段仍保留逐行级联，
  只收紧时间常数缩短追赶时间。
- **预滚只影响锚点**：`scrollAt` 用 `[scrollStart, coverEnd)` 判定，高亮仍按
  原始覆盖窗口；间奏期间锚点停在空隙前一行。
- **失焦档位**：`panel` 仍是一个离屏层统一高斯；`perLine` 逐行 σ；`lite`
  放大重绘；`off` 只留透明度。帧预算自动降级沿用旧 `LyricsBlurBudget`。
- **稳态烘焙已迁移**：`wall_bake.dart` 把每个非激活行按物理分辨率栅格、
  降采样到 1/4 逻辑网格后做 blur(σ·k)，缓存为 `ui.Image`。稳态帧只贴图 +
  重绘激活行；缺行当帧回退逐行高斯，后续稳态帧每帧预取一张。缓存键不含
  屏幕 y / 激活行 / 淡入权重，换行不会失效。
- **间奏三点动画不再需要**：产品决定不迁移；间奏期间保持不点亮任何行、
  锚点停在空隙前一行（与 §3.5 一致）。

### 9.3 验收

```bash
cd app
flutter test test/lyrics_wall_test.dart
```

设置页「歌词 → 引擎」切到「歌词墙」即可在真机 A/B；「默认」和「AMLL」
分别对应旧列表与旧 AMLL 实现。新引擎的 `dart analyze` 与单测必须保持全绿。
切换前至少确认：密集换行不抖、seek 不拖影、悬停后失焦能恢复、弱机
开启 `auto` 能降级到 `off`、点击/拖拽/滚轮浏览与旧引擎一致。

