// ArchoeraMvsync UI
// Copyright (C) 2026 Archoera && BetaStudio2
// SPDX-License-Identifier: AGPL-3.0-or-later

part of '../app_prefs.dart';

mixin _AppPrefsPlaybackActions on Notifier<AppPrefs> {
  /// 设置「原音质直通（不转码）」开关。
  void setPassthrough(bool value) {
    state = state.copyWithPassthrough(value);
    state.save();
  }

  /// 设置解码引擎（'stable' = FFmpeg 稳定默认 / 'eraudio' = 自研实验性）。
  ///
  /// 只持久化偏好，**不热替换引擎**——引擎在应用启动时加载，需冷启动后
  /// 由引擎会话创建处（[AudioEngineProcess.start]）读取本偏好生效。
  void setEngine(String value) {
    state = state.copyWithEngine(value);
    state.save();
  }

  /// 设置内存播放（不落盘）：开关 / PCM 保留策略（'auto'|'limit'|'unlimited'）/
  /// 自定义上限 MB（'limit' 生效）。会话级生效（下一首）。
  void setEngineMemory({bool? enabled, String? policy, int? limitMb}) {
    state = state.copyWithEngineMemory(
      enabled: enabled,
      policy: policy,
      limitMb: limitMb,
    );
    state.save();
  }

  /// 设置输出设备（'' = 系统默认；其余为引擎 list_sinks 返回的设备 id）。
  ///
  /// 只持久化偏好；是否即时下发由调用方决定（当前会话存在 → 发 set_sink，
  /// 无会话 → 下次会话创建后由引擎会话流程读取本偏好自动下发）。
  void setOutputSink(String id) {
    state = state.copyWithSink(id);
    state.save();
  }

  /// 设置「启动时自动播放」开关。
  void setAutoPlayOnLaunch(bool value) {
    state = state.copyWithAutoPlay(value);
    state.save();
  }

  /// 设置「会话记忆」开关。
  ///
  /// 关闭记忆时**直接删除已落盘的快照**（数据层保证，不依赖调用方）：
  /// 避免残留旧现场，重新开启后从空开始，不会恢复过期数据。
  void setMemoryEnabled(bool value) {
    state = state.copyWithMemory(value);
    state.save();
    if (!value) {
      const PlaybackSessionStore().clear();
    }
  }

  /// 设置睡眠定时「到时播完当前曲再暂停」开关。
  void setSleepFinishTrack(bool value) {
    state = state.copyWithSleepFinishTrack(value);
    state.save();
  }

  /// 设置睡眠定时快捷预设（分钟）。
  void setSleepTimerPresets(List<int> presets) {
    state = state.copyWithSleepTimerPresets(presets);
    state.save();
  }

  /// 记忆最近一次自定义睡眠定时（分钟）。
  void setSleepTimerCustomMinutes(int minutes) {
    state = state.copyWithSleepTimerCustomMinutes(minutes);
    state.save();
  }

  /// 设置播放音量（0~1；退出确认弹窗的 duck 不落盘）。
  void setVolume(double value) {
    state = state.copyWithVolume(value);
    state.save();
  }

  /// 设置切歌淡入（开关 / 时长 ms）。
  void setCrossfade({bool? enabled, int? durationMs}) {
    state = state.copyWithCrossfade(enabled: enabled, durationMs: durationMs);
    state.save();
  }

  /// 设置均衡器（开关 / 10 段增益 / 预增益 / 预设 / 限幅器）。
  void setEq({
    bool? enabled,
    List<double>? gains,
    double? preampDb,
    String? preset,
    bool? limiter,
  }) {
    state = state.copyWithEq(
      enabled: enabled,
      gains: gains,
      preampDb: preampDb,
      preset: preset,
      limiter: limiter,
    );
    state.save();
  }

  /// 设置响度归一化开关 / ReplayGain 取用口径（album）。
  void setNormalization(bool value, {bool? album}) {
    state = state.copyWithNormalization(value, album: album);
    state.save();
  }

  /// 设置参数化 EQ（开关 / 段列表 / 预增益；方向① D1）。
  void setPeq({bool? enabled, List<ParametricBand>? bands, double? preampDb}) {
    state = state.copyWithPeq(
      enabled: enabled,
      bands: bands,
      preampDb: preampDb,
    );
    state.save();
  }

  /// 设置次声/低频管理（方向① D2）。
  void setLowFreq({
    bool? enabled,
    double? hpfFreq,
    int? hpfOrder,
    double? bassGainDb,
    double? bassFreq,
  }) {
    state = state.copyWithLowFreq(
      enabled: enabled,
      hpfFreq: hpfFreq,
      hpfOrder: hpfOrder,
      bassGainDb: bassGainDb,
      bassFreq: bassFreq,
    );
    state.save();
  }

  /// 设置多声道合并（单侧设备兜底；默认关）。
  void setChannelMerge(bool value) {
    state = state.copyWithChannelMerge(value);
    state.save();
  }

  /// 设置多重奏（同一首歌 N 份并行 + 每份极小起始错开；仅内存播放模式）。
  void setChorus({bool? enabled, int? voices, double? stepMs}) {
    state = state.copyWithChorus(
      enabled: enabled,
      voices: voices,
      stepMs: stepMs,
    );
    state.save();
  }

  /// 设置卷积混响（开关 / 预设 / 湿比 / 预延迟 / 质量档位 / 用户 IR 路径）。
  void setReverb({
    bool? enabled,
    String? preset,
    double? wet,
    double? predelayMs,
    String? quality,
    String? irPath,
  }) {
    state = state.copyWithReverb(
      enabled: enabled,
      preset: preset,
      wet: wet,
      predelayMs: predelayMs,
      quality: quality,
      irPath: irPath,
    );
    state.save();
  }

  /// 设置播放速度（0.5~2.0；变速不变调）。
  void setPlaybackSpeed(double value) {
    state = state.copyWithPlaybackSpeed(value);
    state.save();
  }

  /// 设置变调（-12~+12 半音；独立于播放速度，0 = 原调）。
  void setPitch(double value) {
    state = state.copyWithPitch(value);
    state.save();
  }
}
