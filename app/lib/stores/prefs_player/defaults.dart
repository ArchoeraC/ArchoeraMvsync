// ArchoeraMvsync UI
// Copyright (C) 2026 Archoera && BetaStudio2
// SPDX-License-Identifier: AGPL-3.0-or-later

part of '../prefs_player.dart';

// ── 播放器域键（audio./player. 前缀）─────────────────────────────
const passthroughKey = 'audio.passthrough';
const engineKey = 'audio.engine';
const sinkKey = 'audio.sink';
const engineMemoryKey = 'audio.engineMemory';
const pcmMemPolicyKey = 'audio.pcmMemPolicy';
const pcmMemLimitMbKey = 'audio.pcmMemLimitMb';
const autoPlayOnLaunchKey = 'player.autoPlayOnLaunch';
const sessionMemoryKey = 'player.sessionMemory';
const sleepFinishTrackKey = 'player.sleepTimerFinishTrack';
const sleepTimerPresetsKey = 'player.sleepTimerPresets';
const sleepTimerCustomMinutesKey = 'player.sleepTimerCustomMinutes';
const enableSpectrumKey = 'player.enableSpectrum';
const spectrumPeakHoldKey = 'player.spectrumPeakHold';
const spectrumAgcKey = 'player.spectrumAgc';
const spectrumGammaKey = 'player.spectrumGamma';
const spectrumTiltKey = 'player.spectrumTilt';
const spectrumGammaValueKey = 'player.spectrumGammaValue';
const spectrumTiltValueKey = 'player.spectrumTiltValue';
const coverBeatScaleKey = 'player.coverBeatScale';
const spectrumBarWidthKey = 'player.spectrumBarWidth';
const spectrumStyleKey = 'player.spectrumStyle';
const transitionStyleKey = 'player.transitionStyle';

// ── 进度条 / 播放条细节（强迫症）─────────────
const showProgressTooltipKey = 'player.showProgressTooltip';

/// 播放条进度样式（`track` 顶部细条 / `fill` 整条背景填充）。
const barProgressStyleKey = 'player.barProgressStyle';
const showProgressLyricKey = 'player.showProgressLyric';
const snapToLyricKey = 'player.snapToLyric';
const timeFormatKey = 'player.timeFormat';
const showPlaybackSourceKey = 'player.showPlaybackSource';

// ── 播放页封面布局（强迫症）─────────────
const coverLayoutKey = 'player.coverLayout';
const coverLyricRatioKey = 'player.coverLyricRatio';
const autoCenterCoverKey = 'player.autoCenterCover';
const followCoverColorKey = 'player.followCoverColor';

// ── 播放体验（强迫症）─────────────
const reverseSpectrumKey = 'player.spectrumReverse';
const autoImmersiveKey = 'player.autoImmersive';
const mediaSessionKey = 'system.mediaSession';
const registerProtocolKey = 'system.registerProtocol';
const crossfadeEnabledKey = 'player.fade';
const crossfadeDurationMsKey = 'player.fadeDuration';

// ── 播放页背景 ─────────────
const playerBgTypeKey = 'player.bgType';
const playerBgRippleSpeedKey = 'player.bgRippleSpeed';

/// 流体背景（对齐上游 player.playerBg*）：流速 / 渲染比例 / 帧率上限 /
/// 暂停冻结 / 低频节拍脉动。
const playerBgFlowSpeedKey = 'player.bgFlowSpeed';
const playerBgRenderScaleKey = 'player.bgRenderScale';
const playerBgFpsKey = 'player.bgFps';
const playerBgFreezeOnPauseKey = 'player.bgFreezeOnPause';
const playerBgBeatKey = 'player.bgBeat';

/// 流沙背景（对齐上游 TitaniumRendererOptions）：取色算法 / 颗粒 / 闪粉 /
/// 金属高光 / 金属化 / 锋线迁移时长 / 抖动。
const playerBgTitaniumPaletteAlgorithmKey = 'player.bgTitaniumPaletteAlgorithm';
const playerBgTitaniumGrainKey = 'player.bgTitaniumGrain';
const playerBgTitaniumSparkleKey = 'player.bgTitaniumSparkle';
const playerBgTitaniumSheenKey = 'player.bgTitaniumSheen';
const playerBgTitaniumMetalnessKey = 'player.bgTitaniumMetalness';
const playerBgTitaniumCrestShiftMsKey = 'player.bgTitaniumCrestShiftMs';
const playerBgTitaniumDitheringKey = 'player.bgTitaniumDithering';

/// 背景参数细化 / 混合背景 / 交叉淡入 / 遮罩预设 / 封面样式。
const playerBgDimKey = 'player.bgDim';
const playerBgBlurRadiusKey = 'player.bgBlurRadius';
const playerBgSaturationKey = 'player.bgSaturation';
const playerBgCoverToneContrastKey = 'player.bgCoverToneContrast';
const playerBgHybridEffectKey = 'player.bgHybridEffect';
const playerBgHybridOpacityKey = 'player.bgHybridOpacity';
const playerBgFadeMsKey = 'player.bgFadeMs';
const playerBgFadeCurveKey = 'player.bgFadeCurve';
const playerBgFluidRendererKey = 'player.bgFluidRenderer';
const playerScrimPresetKey = 'player.scrimPreset';
const playerCoverStyleKey = 'player.coverStyle';

/// 自适应画质（依帧时间自动调整水纹渲染分辨率；默认关）。
const adaptiveRenderQualityKey = 'player.adaptiveRenderQuality';

// ── 音量与播放条显示 ─────────────
const volumeKey = 'player.volume';
const barLyricsKey = 'player.barLyrics';
const barSpectrumKey = 'player.barSpectrum';
const barEnhancedLyricsKey = 'lyrics.barEnhanced';
const showTranslationKey = 'lyrics.showTranslation';
const showRomanizationKey = 'lyrics.showRomanization';

/// 原音质直通（不转码）：开 = 引擎保持源采样率播放（Hi-Res/无损不降质，
/// 默认）；关 = 统一 48kHz 转码管线（与 Web/批量行为一致）。
const bool defaultPassthrough = true;

/// 解码引擎（'stable' = FFmpeg 默认 / 'eraudio' = 自研 Beta 内核）。
/// 引擎在应用启动时加载，切换仅持久化偏好，需冷启动后由引擎会话读取生效。
const String defaultEngine = 'stable';
const Set<String> engineModes = {'stable', 'eraudio'};

/// 内存播放（不落盘）：默认开启。PCM 驻留进程内内存（引擎块列表），
/// 不写 stream.wav/.pcm；频谱由引擎在内存块列表上直接取窗。见 docs/audio-memory-playback.md。
const bool defaultEngineMemory = true;

/// PCM 内存保留策略：'auto'（按可用内存均衡，0.8 GiB 硬上限）/
/// 'limit'（用户指定 MB 上限）/ 'unlimited'（无上限，须显式警告）。默认 auto。
const String defaultPcmMemPolicy = 'auto';
const Set<String> pcmMemPolicies = {'auto', 'limit', 'unlimited'};

/// 'limit' 策略的默认保留上限（MB）。
const int defaultPcmMemLimitMb = 512;

/// 输出设备偏好（'' = 系统默认，遵循系统默认输出、不自动改道）。
///
/// 引擎在会话内按 id 显式输出到指定设备；Dart 持久化本值并即时下发
/// `set_sink`，无会话时下次会话创建后读取补发，重启后同样保持。
const String defaultSink = '';

/// 启动时自动播放（恢复会话时是否自动续播；默认关——仅恢复现场，点播放继续）。
const bool defaultAutoPlayOnLaunch = false;

/// 会话记忆（记录关闭前的最后一次播放现场：队列/位置/模式/音质；默认开）。
/// 关闭后不再保存也不恢复现场；「启动时自动播放」仅在开启记忆时才有意义。
const bool defaultSessionMemory = true;

/// 睡眠定时到点后是否等当前曲播完再暂停（默认开）。
///
/// 关闭则恢复旧行为：倒计时归零立即暂停（可能停在曲中）。
const bool defaultSleepFinishTrack = true;

/// 睡眠定时的快捷预设（分钟；可在设置里编辑；默认 15/30/60/90）。
///
/// 存盘为 `List<int>`；用户删光后为空列表（只保留「自定义…/播完当前曲/关闭」）。
const List<int> defaultSleepTimerPresets = [15, 30, 60, 90];

/// 睡眠定时分钟数的合法范围（自定义输入 / 预设编辑共用）。
const int minSleepTimerMinutes = 1;
const int maxSleepTimerMinutes = 600;

/// 频谱可视化总开关（对齐原版 player.enableSpectrum，默认开）。
const bool defaultEnableSpectrum = true;

/// 频谱峰值保持线（引擎计算，UI 只绘制；默认关，避免默认画面过满）。
const bool defaultSpectrumPeakHold = false;

/// 频谱自动增益（AGC）：默认关，避免弱音被抬高后顶满。
const bool defaultSpectrumAgc = false;

/// 频谱小信号提亮（γ）：默认关，保持线性显示。
const bool defaultSpectrumGamma = false;

/// 频谱高频倾斜：默认关，保持平直频响。
const bool defaultSpectrumTilt = false;

/// γ 可调范围与默认值（<1 提亮，>1 压暗）。
const double minSpectrumGammaValue = 0.5;
const double maxSpectrumGammaValue = 1.5;
const double defaultSpectrumGammaValue = 0.9;

/// 高频倾斜可调范围与默认值（dB/oct，相对 1kHz）。
const double minSpectrumTiltValue = -3.0;
const double maxSpectrumTiltValue = 6.0;
const double defaultSpectrumTiltValue = 0.5;

/// 封面跟随节拍缩放（对齐原版 PlayerCover 播放/暂停缩放之上叠加的
/// 鼓点脉冲；依赖 FFT 频谱数据，性能模式下自动停用，默认关）。
const bool defaultCoverBeatScale = false;

/// 频谱柱宽（px，1~12，对齐原版 player.spectrumBarWidth 默认 4）。
const int defaultSpectrumBarWidth = 4;

/// 频谱可视化样式（'bars' 经典条形 / 'legacy' 旧版 80–2kHz 条形 /
/// 'wave' 双向波形 / 'waveUp' 单向波形 / 'mirrorBars' 镜像条形 / 'ring' 环形；
/// 默认 bars）。各样式为独立渲染效果，复用同一 FFT 数据缓冲，资源开销等同。
const String defaultSpectrumStyle = 'bars';
const Set<String> spectrumStyles = {
  'bars',
  'legacy',
  'wave',
  'waveUp',
  'mirrorBars',
  'ring',
};

/// 封面切换动效样式（'scale' 缩放 / 'slide' 侧边滑动 / 'fade' 淡入淡出）。
const Set<String> transitionStyles = {'scale', 'slide', 'fade', 'zoom', 'blur'};

/// 播放页背景样式（'gradient' 渐变 / 'blur' 模糊封面 / 'solid' 纯色 /
/// 'ripple' 水纹 / 'fluid' 流体 / 'titanium' 流沙；默认 'gradient'，保持原
/// 主题渐变观感）。
const String defaultPlayerBgType = 'gradient';
const Set<String> playerBgTypes = {
  'gradient',
  'blur',
  'solid',
  'ripple',
  'fluid',
  'coverTone',
  'titanium',
  'coverGradient',
  'hybrid',
};

/// 水纹流动速度（1~6，默认 3）。
const double defaultPlayerBgRippleSpeed = 3;

/// 流体流动速度（0.1~10，默认 4；对齐上游 player.playerBgFlowSpeed）。
const double defaultPlayerBgFlowSpeed = 4;

/// 流体渲染比例（0.5~2，默认 0.5；对齐上游 player.playerBgRenderScale，
/// 0.5 = 半分辨率离屏后放大，省填充率）。
const double defaultPlayerBgRenderScale = 0.5;

/// 流体帧率上限（24~120，默认 30；对齐上游 player.playerBgFps）。
const int defaultPlayerBgFps = 30;

/// 暂停时冻结流体流动（默认 false；对齐上游 player.playerBgFreezeOnPause，
/// 关闭时暂停后背景仍持续流动）。
const bool defaultPlayerBgFreezeOnPause = false;

/// 低频节拍脉动（默认 false；对齐上游 player.playerBgBeat，开启后按 80~180Hz
/// 低频脉冲调制流体旋转/缩放或流沙流速/亮度）。
const bool defaultPlayerBgBeat = false;

/// 流沙取色算法（'auto' 自动择优 / 'kmeans' / 'octtree'）。
const String defaultPlayerBgTitaniumPaletteAlgorithm = 'auto';
const Set<String> titaniumPaletteAlgorithms = {'auto', 'kmeans', 'octtree'};

/// 流沙细颗粒（粉末质感）强度 0~1（对齐上游 TitaniumRendererOptions.grain）。
const double defaultPlayerBgTitaniumGrain = 0.7;

/// 流沙金属闪粉强度 0~1（对齐上游 sparkle）。
const double defaultPlayerBgTitaniumSparkle = 0.75;

/// 流沙金属高光强度 0~1（对齐上游 sheen）。
const double defaultPlayerBgTitaniumSheen = 0.5;

/// 流沙金属化程度 0~1（向画面亮度去饱和，对齐上游 metalness）。
const double defaultPlayerBgTitaniumMetalness = 0.35;

/// 流沙换封面锋线迁移时长（300~6000ms，默认 2000）。
const int defaultPlayerBgTitaniumCrestShiftMs = 2000;

/// 流沙抖动开关（默认开，消除颗粒色带）。
const bool defaultPlayerBgTitaniumDithering = true;

/// 背景压暗强度（0~0.9，默认 0.5）。
const double defaultPlayerBgDim = 0.5;

/// 模糊背景高斯半径（0~80，默认 45）。
const double defaultPlayerBgBlurRadius = 45;

/// 模糊背景饱和度（0~2，默认 1.2）。
const double defaultPlayerBgSaturation = 1.2;

/// coverTone 对比度（0~1，默认 0.25；越大亮暗端差异越明显）。
const double defaultPlayerBgCoverToneContrast = 0.25;

/// 混合背景叠加效果（'titanium' / 'fluid' / 'ripple'）。
const String defaultPlayerBgHybridEffect = 'titanium';
const Set<String> playerBgHybridEffects = {'titanium', 'fluid', 'ripple'};

/// 混合背景叠加层不透明度（0.1~1，默认 0.65）。
const double defaultPlayerBgHybridOpacity = 0.65;

/// 背景样式切换交叉淡入时长（0~1000ms，默认 200）。
const int defaultPlayerBgFadeMs = 200;

/// 背景样式切换交叉淡入曲线（默认 ease）。
const String defaultPlayerBgFadeCurve = 'ease';
const Set<String> playerBgFadeCurves = {
  'ease',
  'linear',
  'easeIn',
  'easeOut',
  'easeInOut',
};

/// 流体渲染器（'mesh' 网格渐变 / 'isolation' 隔离渐变 / 'twist' 涡旋 /
/// 'aurora' 极光带 / 'metaball' 液态球 / 'marbling' 墨流）。
const String defaultPlayerBgFluidRenderer = 'mesh';
const Set<String> playerBgFluidRenderers = {
  'mesh',
  'isolation',
  'twist',
  'aurora',
  'metaball',
  'marbling',
};

/// 播放页遮罩预设（'auto' / 'none' / 'subtle' / 'strong'）。
const String defaultPlayerScrimPreset = 'auto';
const Set<String> playerScrimPresets = {'auto', 'none', 'subtle', 'strong'};

/// 播放页封面样式（'normal' 普通 / 'vinyl' 黑胶 / 'cassette' 磁带）。
const String defaultPlayerCoverStyle = 'normal';
const Set<String> playerCoverStyles = {'normal', 'vinyl', 'cassette'};

/// 自适应画质（默认关，保持旧行为）。开启后 [RenderQualityService] 依据
/// `FrameTiming` 在 full/balanced/performance 档位间切换，作为播放页水纹
/// 背景的 `renderScale`（见 docs/runtime-resource-optimization.md §4.5 / R4）。
/// 自适应画质（帧时间驱动降档：动态背景渲染比例 / 频谱重绘频率）。
///
/// 默认**开**（2026-11-03，推广「帧预算守卫」思路）：只在机器真的持续
/// 掉帧时降档（Governor 用 p90 总帧时间 > 20ms 判定，12ms 以下回升），
/// 正常机器不受影响；用户可在内部偏好里关闭。
const bool defaultAdaptiveRenderQuality = true;

/// 播放条进度样式（默认 `track`：顶部 22px 细进度条）。
///
/// - `track`：现有布局——顶部细进度条（可拖动 seek）+ 主体行；
/// - `fill`：去掉顶部细条，整条播放条背景从左向右按进度填充，整条可拖动
///   seek；播放条因此更矮（见 `playerBarContentHeight`）。
const String defaultBarProgressStyle = 'track';
const Set<String> barProgressStyles = {'track', 'fill'};

/// 进度条悬停提示（默认开；鼠标悬停显示对应时间）。
const bool defaultShowProgressTooltip = true;

/// 全屏播放器进度条上方显示当前歌词（默认关）。
const bool defaultShowProgressLyric = false;

/// 拖动进度条松手吸附最近歌词行（默认关）。
const bool defaultSnapToLyric = false;

/// 播放时间格式（对齐上游 player.timeFormat）：
/// `current-total` 已播/总时长 / `remaining-total` 剩余/总时长 /
/// `current-remaining` 已播/剩余。
const String defaultTimeFormat = 'current-total';
const Set<String> timeFormats = {
  'current-total',
  'remaining-total',
  'current-remaining',
};

/// 播放条显示来源平台（默认关）。
const bool defaultShowPlaybackSource = false;

/// 播放页封面布局（`default` 左右分栏 / `fullscreen` 整幅封面：
/// 左侧封面铺满整列并向右渐隐，曲目信息置于歌词上方 / `vutron` 经典：
/// 左封面 + 信息/进度/控制，右歌词，对齐 VutronMusic Classic 播放页）。
const String defaultCoverLayout = 'default';
const Set<String> coverLayouts = {'default', 'fullscreen', 'vutron'};

/// 封面/歌词宽度比例（0.3~0.6，默认 0.45；对齐上游 player.coverLyricRatio）。
const double defaultCoverLyricRatio = 0.45;

/// 无歌词时自动居中封面并隐藏歌词区（默认开；对齐上游 autoCenterCover）。
const bool defaultAutoCenterCover = true;

/// 歌词颜色跟随当前封面主色（默认关；对齐上游 followCoverColor）。
const bool defaultFollowCoverColor = false;

/// 反向频谱（水平翻转；默认关，对齐上游 reverseSpectrum）。
const bool defaultReverseSpectrum = false;

/// 自动沉浸（鼠标离开/静止时隐藏顶/底栏与鼠标；默认关，对齐上游 autoImmersive）。
const bool defaultAutoImmersive = false;

/// 同步到系统媒体会话（MPRIS/SMTC/Now Playing；默认开）。
const bool defaultMediaSession = true;

/// 注册 `archoera://` 协议处理程序（默认关；仅当前用户，免提权）。
const bool defaultRegisterProtocol = false;

/// 切歌淡入（新会话音量 0→目标；默认关，对齐上游 fadeEnabled）。
const bool defaultCrossfadeEnabled = false;

/// 切歌淡入时长（ms，100~2000，默认 400）。
const int defaultCrossfadeDurationMs = 400;
