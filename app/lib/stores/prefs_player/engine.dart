// ArchoeraMvsync UI
// Copyright (C) 2026 Archoera && BetaStudio2
// SPDX-License-Identifier: AGPL-3.0-or-later

part of '../prefs_player.dart';

extension PlayerPrefs on AppPrefs {
  bool get passthrough => data[passthroughKey] as bool? ?? defaultPassthrough;

  /// 解码引擎（'stable' FFmpeg 稳定默认 / 'eraudio' 自研实验性；非法值回退）。
  String get engine {
    final v = data[engineKey];
    if (engineModes.contains(v)) return v as String;
    return defaultEngine;
  }

  /// 输出设备（'' = 系统默认；其余为引擎 list_sinks 返回的设备 id）。
  String get sink => data[sinkKey] as String? ?? defaultSink;

  /// 内存播放（不落盘）开关（默认开；会话级生效）。
  bool get engineMemoryPlay =>
      data[engineMemoryKey] as bool? ?? defaultEngineMemory;

  /// PCM 内存保留策略（'auto' / 'limit' / 'unlimited'；非法值回退 auto）。
  String get pcmMemPolicy {
    final v = data[pcmMemPolicyKey];
    if (pcmMemPolicies.contains(v)) return v as String;
    return defaultPcmMemPolicy;
  }

  /// 'limit' 策略的保留上限（MB；1 ~ 262144 收敛）。
  int get pcmMemLimitMb =>
      ((data[pcmMemLimitMbKey] as num?)?.toInt() ?? defaultPcmMemLimitMb).clamp(
        1,
        1 << 18,
      );

  /// 启动时自动播放（恢复会话时自动续播）。
  bool get autoPlayOnLaunch =>
      data[autoPlayOnLaunchKey] as bool? ?? defaultAutoPlayOnLaunch;

  /// 会话记忆（记录/恢复上次播放现场）。
  bool get sessionMemory =>
      data[sessionMemoryKey] as bool? ?? defaultSessionMemory;

  /// 睡眠定时到点后是否等当前曲播完再暂停（默认开）。
  bool get sleepFinishTrack =>
      data[sleepFinishTrackKey] as bool? ?? defaultSleepFinishTrack;

  /// 睡眠定时快捷预设（分钟）：去重、clamp 到合法范围。
  ///
  /// 键缺失（旧数据）回退默认；键存在但为空列表表示用户删光了预设。
  List<int> get sleepTimerPresets {
    final raw = data[sleepTimerPresetsKey];
    if (raw is! List) return defaultSleepTimerPresets;
    final out = <int>[];
    for (final v in raw) {
      if (v is! num) continue;
      final m = v.round().clamp(minSleepTimerMinutes, maxSleepTimerMinutes);
      if (!out.contains(m)) out.add(m);
    }
    return out;
  }

  /// 最近一次自定义睡眠定时的分钟数；未设置/非法返回 null。
  int? get sleepTimerCustomMinutes {
    final v = data[sleepTimerCustomMinutesKey];
    if (v is! num) return null;
    final m = v.round();
    return (m < minSleepTimerMinutes || m > maxSleepTimerMinutes) ? null : m;
  }

  /// 播放音量（0~1，默认 1.0）。
  ///
  /// 退出确认弹窗临时降半（duck）不落盘：此处始终是用户设定的音量，
  /// 弹窗关闭后 [duckVolume]/[restoreVolume] 回到该值。
  double get volume =>
      ((data[volumeKey] as num?)?.toDouble() ?? 1.0).clamp(0.0, 1.0);

  /// 切歌淡入开关（默认关）。
  bool get crossfadeEnabled =>
      data[crossfadeEnabledKey] as bool? ?? defaultCrossfadeEnabled;

  /// 切歌淡入时长（ms，100~2000，默认 400）。
  int get crossfadeDurationMs {
    final v = data[crossfadeDurationMsKey] as num?;
    if (v == null) return defaultCrossfadeDurationMs;
    return v.toInt().clamp(100, 2000);
  }

  AppPrefs copyWithPassthrough(bool value) =>
      AppPrefs(initialData: {...data, passthroughKey: value});

  /// 设置解码引擎（非法值不写入，getter 回退默认 stable）。
  AppPrefs copyWithEngine(String value) => AppPrefs(
    initialData: {...data, if (engineModes.contains(value)) engineKey: value},
  );

  /// 设置输出设备 id（'' = 系统默认；不校验，值仅来自引擎 list_sinks）。
  AppPrefs copyWithSink(String value) =>
      AppPrefs(initialData: {...data, sinkKey: value});

  /// 设置内存播放（不落盘）：开关 / PCM 保留策略（'auto'|'limit'|'unlimited'）/
  /// 自定义上限 MB（'limit' 生效；非法策略不写入，getter 回退 auto）。
  AppPrefs copyWithEngineMemory({
    bool? enabled,
    String? policy,
    int? limitMb,
  }) => AppPrefs(
    initialData: {
      ...data,
      engineMemoryKey: ?enabled,
      if (pcmMemPolicies.contains(policy)) pcmMemPolicyKey: policy,
      pcmMemLimitMbKey: ?limitMb?.clamp(1, 1 << 18),
    },
  );

  AppPrefs copyWithAutoPlay(bool value) =>
      AppPrefs(initialData: {...data, autoPlayOnLaunchKey: value});

  AppPrefs copyWithMemory(bool value) =>
      AppPrefs(initialData: {...data, sessionMemoryKey: value});

  /// 设置睡眠定时「到时播完当前曲再暂停」。
  AppPrefs copyWithSleepFinishTrack(bool value) =>
      AppPrefs(initialData: {...data, sleepFinishTrackKey: value});

  /// 设置睡眠定时快捷预设（分钟）。
  AppPrefs copyWithSleepTimerPresets(List<int> presets) =>
      AppPrefs(initialData: {...data, sleepTimerPresetsKey: presets});

  /// 记忆最近一次自定义睡眠定时（分钟数 clamp 到合法范围）。
  AppPrefs copyWithSleepTimerCustomMinutes(int minutes) => AppPrefs(
    initialData: {
      ...data,
      sleepTimerCustomMinutesKey: minutes.clamp(
        minSleepTimerMinutes,
        maxSleepTimerMinutes,
      ),
    },
  );

  /// 播放音量（0~1 收敛；退出确认弹窗的 duck 不落盘，不经此方法）。
  AppPrefs copyWithVolume(double value) =>
      AppPrefs(initialData: {...data, volumeKey: value.clamp(0.0, 1.0)});

  /// 设置切歌淡入（开关 / 时长 ms）。
  AppPrefs copyWithCrossfade({bool? enabled, int? durationMs}) => AppPrefs(
    initialData: {
      ...data,
      crossfadeEnabledKey: ?enabled,
      crossfadeDurationMsKey: ?durationMs?.clamp(100, 2000),
    },
  );
}
