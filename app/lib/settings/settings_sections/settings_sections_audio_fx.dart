// ArchoeraMvsync UI
// Copyright (C) 2026 Archoera && BetaStudio2
// SPDX-License-Identifier: AGPL-3.0-or-later

part of '../settings_sections.dart';

// ── 音频效果 ──────────────────────────────────────────────────────────

/// 音频效果分类：10 段均衡器 / 参数化 EQ / 低频管理 / 多声道合并 /
/// 多重奏 / 响度归一化 / 播放速度。
///
/// 引擎支持运行时命令，改动即时下发（无需重启会话）；滑块用本地草稿值
/// 保证拖动顺滑，松手才落盘并下发。
class AudioEffectsSection extends ConsumerStatefulWidget {
  const AudioEffectsSection({super.key});

  @override
  ConsumerState<AudioEffectsSection> createState() =>
      _AudioEffectsSectionState();
}

class _AudioEffectsSectionState extends ConsumerState<AudioEffectsSection> {
  /// 拖动中的 10 段增益草稿；null = 跟随偏好。
  List<double>? _draftGains;

  /// 拖动中的预增益草稿。
  double? _draftPreamp;

  /// 拖动中的播放速度草稿。
  double? _draftSpeed;

  /// 拖动中的变调草稿（半音）。
  double? _draftPitch;

  /// 拖动中的多重奏草稿：并行份数 / 每份错开（ms）。
  int? _draftChorusVoices;
  double? _draftChorusStep;

  /// 编辑中的参数化段草稿（方向① D1）；null = 跟随偏好。
  List<ParametricBand>? _draftPeqBands;

  /// 拖动中的参数化预增益草稿。
  double? _draftPeqPreamp;

  /// 拖动中的低频管理草稿（方向① D2）。
  double? _draftHpfFreq;
  int? _draftHpfOrder;
  double? _draftBassGain;
  double? _draftBassFreq;

  /// 拖动中的卷积混响草稿（湿比 / 预延迟）。
  double? _draftReverbWet;
  double? _draftReverbPredelay;

  List<double> get _gains => _draftGains ?? ref.read(appPrefsProvider).eqGains;

  double get _preamp => _draftPreamp ?? ref.read(appPrefsProvider).eqPreampDb;

  double get _speed => _draftSpeed ?? ref.read(appPrefsProvider).playbackSpeed;

  double get _pitch => _draftPitch ?? ref.read(appPrefsProvider).pitchSemitones;

  int get _chorusVoices =>
      _draftChorusVoices ?? ref.read(appPrefsProvider).chorusVoices;

  /// 当前份数下错开滑块的上限（受 60s 总跨度约束，整数 ms）。
  double get _chorusStepMax => chorusMaxStepMsFor(_chorusVoices);

  double get _chorusStep =>
      (_draftChorusStep ?? ref.read(appPrefsProvider).chorusStepMs).clamp(
        chorusStepMinMs,
        _chorusStepMax,
      );

  int get _chorusSpanMs => (_chorusVoices - 1) * _chorusStep.round();

  bool get _chorusWarning =>
      _chorusVoices > Platform.numberOfProcessors ||
      _chorusVoices >= chorusWarnVoices ||
      _chorusSpanMs >= chorusWarnSpanMs;

  List<ParametricBand> get _peqBands =>
      _draftPeqBands ?? ref.read(appPrefsProvider).peqBands;

  double get _peqPreamp =>
      _draftPeqPreamp ?? ref.read(appPrefsProvider).peqPreampDb;

  double get _hpfFreq =>
      _draftHpfFreq ?? ref.read(appPrefsProvider).lowfreqHpfFreq;

  int get _hpfOrder =>
      _draftHpfOrder ?? ref.read(appPrefsProvider).lowfreqHpfOrder;

  double get _bassGain =>
      _draftBassGain ?? ref.read(appPrefsProvider).lowfreqBassGainDb;

  double get _bassFreq =>
      _draftBassFreq ?? ref.read(appPrefsProvider).lowfreqBassFreq;

  double get _reverbWet =>
      _draftReverbWet ?? ref.read(appPrefsProvider).reverbWet;

  double get _reverbPredelay =>
      _draftReverbPredelay ?? ref.read(appPrefsProvider).reverbPredelayMs;

  /// 高湿比资源提示（对齐多重奏的高负载提示做法）。
  bool get _reverbWarning => _reverbWet >= 0.7;

  /// 供拆分到 part 的扩展方法触发重建（扩展不能直接调用受保护的 `setState`）。
  void _rebuild(VoidCallback fn) => setState(fn);

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final prefs = ref.watch(appPrefsProvider);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        // 1) 均衡器
        _buildEqualizerSection(l10n, prefs),
        const SizedBox(height: 20),
        // 1.5) 参数化均衡器（方向① D1）
        _buildPeqSection(l10n, prefs),
        const SizedBox(height: 20),
        // 1.6) 次声 / 低频管理（方向① D2）
        _buildLowfreqSection(l10n, prefs),
        const SizedBox(height: 20),
        // 1.65) 卷积混响（脉冲响应卷积；默认旁通）
        _buildReverbSection(l10n, prefs),
        const SizedBox(height: 20),
        // 1.7) 多声道合并（单侧设备兜底）
        _buildChannelsSection(l10n, prefs),
        const SizedBox(height: 20),
        // 1.8) 多重奏（同一首歌 N 份并行 + 极小起始错开；仅内存播放模式）
        _buildChorusSection(l10n, prefs),
        const SizedBox(height: 20),
        // 2) 响度归一化
        _buildNormalizationSection(l10n, prefs),
        const SizedBox(height: 20),
        // 3) 播放速度
        _buildSpeedSection(l10n),
        const SizedBox(height: 20),
        // 4) 变调（独立于播放速度；引擎 tempo pitch_sync=true，变速保音调）
        _buildPitchSection(l10n),
      ],
    );
  }
}
