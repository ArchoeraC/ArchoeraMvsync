// ArchoeraMvsync UI
// Copyright (C) 2026 Archoera && BetaStudio2
// SPDX-License-Identifier: AGPL-3.0-or-later

part of '../audio_engine_process.dart';

/// 引擎控制事件（事件驱动推送 / 回退轮询接收的 JSON 行）。
sealed class EngineEvent {
  const EngineEvent();
}

/// 引擎就绪（管线创建完成，开始转码）。
class EngineReady extends EngineEvent {
  const EngineReady({
    required this.version,
    required this.durationMs,
    required this.sampleRate,
    required this.outSampleRate,
    required this.channels,
    this.backend,
  });

  final String version;
  final int durationMs;

  /// 源采样率（诊断）。
  final int sampleRate;

  /// 管线实际输出采样率（player 模式跟随源时即源采样率；PCM/FFT 分析据此建频轴）。
  final int outSampleRate;
  final int channels;

  /// 实际解码后端（方向③ F5）：`'zig'` = 自研内核接管，`'ffmpeg'` = 兜底/未接管；
  /// 旧版引擎无该字段时为 null。
  final String? backend;
}

/// 引擎状态（get_status 响应；播放模式含 playing 字段）。
class EngineStatus extends EngineEvent {
  const EngineStatus({
    required this.positionMs,
    required this.durationMs,
    this.playing,
  });

  final int positionMs;
  final int durationMs;
  final bool? playing;
}

/// 内容完整解码到 EOF（引擎发 done；内存模式 = 块列表收全，文件模式 = WAV/PCM 完整）。
///
/// 流式起播下此事件在曲目末尾才到达，**不是**「播放已开始」信号——启动
/// 收敛请用 [AudioEngineProcess.started]（ready）。
class EngineDone extends EngineEvent {
  const EngineDone();
}

/// 播放已开始（**首块真实 PCM 已入环、设备随即启动**，即真正开始出声；
/// 不再在「设备打开、尚未喂入数据」时提前上报）。文件模式指 miniaudio 加载
/// WAV 后开始播放，duration_ms 为完整时长。
///
/// 语义要点：`playing` 到达 = 音频时间轴零点（首帧），UI 的「缓冲→播放」切换
/// 与进度/歌词时间基准必须以此为准；引擎随后立即补推一条起点 `position`。
class EnginePlaying extends EngineEvent {
  const EnginePlaying({required this.durationMs});

  final int durationMs;
}

/// 输出设备切换回执（set_sink 的引擎确认，含失败原因）。
class EngineSinkChanged extends EngineEvent {
  const EngineSinkChanged({required this.ok, this.err});

  final bool ok;
  final String? err;
}

/// 播放位置事件（播放模式，每 50ms 音频 1 帧；驱动进度/歌词/封面）。
class EnginePosition extends EngineEvent {
  const EnginePosition({required this.positionMs});

  final int positionMs;
}

/// 频谱帧事件（引擎 `EraSpectrumService` 每 `interval_ms` 推送一帧）。
///
/// 数据契约见 docs/spectrum-analyzer.md §6.1：`ldata`/`rdata` 各 128 个
/// [0,1]，对数频带覆盖 40~16000Hz；事件可丢，UI 以最新一帧为准。
class EngineFft extends EngineEvent {
  const EngineFft({
    required this.ldata,
    required this.rdata,
    required this.lpeak,
    required this.rpeak,
    required this.beat,
    required this.seq,
    required this.intervalMs,
    required this.minHz,
    required this.maxHz,
  });

  final List<double> ldata;
  final List<double> rdata;

  /// 峰值保持线（与 [ldata]/[rdata] 同长度，0~1）。
  final List<double> lpeak;
  final List<double> rpeak;

  /// 节拍/瞬态脉冲强度 0~1（无脉冲为 0）。
  final double beat;

  /// 单调递增的帧序号。
  final int seq;

  /// 生产端目标推送间隔（ms）。
  final int intervalMs;

  /// 频谱覆盖的最低频率（Hz）。
  final int minHz;

  /// 频谱覆盖的最高频率（Hz）。
  final int maxHz;
}

/// 降频协商回执（set_event_interval 的 C 侧确认，engine-event-push-plan §4.2）。
/// Dart 收到后确认档位生效，后续 position 事件按新间隔到达。
class EngineEventInterval extends EngineEvent {
  const EngineEventInterval({required this.intervalMs});

  final int intervalMs;
}

/// 播放自然结束（miniaudio EOF）。
class EnginePlayerEnded extends EngineEvent {
  const EnginePlayerEnded();
}

/// 引擎错误（pipeline error）。
class EngineError extends EngineEvent {
  const EngineError(this.message, {this.status = 0});

  final String message;

  /// 内核稳定状态码（0 = 未知；8 传输失败 / 9 证书被拒 / 10 无可用信任库）。
  /// 打开失败的 `error` 事件会带该字段，供上层区分「网络问题」与「TLS 信任问题」。
  final int status;
}

/// 引擎启动失败（ready 之前收到 error 事件）。
///
/// 继承 [StateError]（既有调用方/测试以 `throwsStateError` 收敛），并携带内核
/// 状态码，供播放链路选择降级策略（如 9/10 → 换信任源走整曲下载，而不是换
/// 解码引擎重试）。
class EngineStartError extends StateError {
  EngineStartError(super.message, {this.status = 0});

  /// 0 = 未知；8 传输失败 / 9 证书被拒 / 10 无可用信任库。
  final int status;

  @override
  String toString() => message;
}

/// 引擎线程退出（stop 主动销毁也触发，code 为退出码）。
class EngineExited extends EngineEvent {
  const EngineExited(this.code);

  final int code;
}

/// 暂存源就绪（`prepare_source` 已打开新源并可开始预解码）。
class EngineSourceReady extends EngineEvent {
  const EngineSourceReady();
}

/// 暂存源已接管（`commit_source` 完成，切换点 position_ms）。
class EngineSourceSwitched extends EngineEvent {
  const EngineSourceSwitched(this.positionMs);

  final int positionMs;
}

/// 暂存源失败（打开/切换失败；当前源不受影响）。
class EngineSourceError extends EngineEvent {
  const EngineSourceError(this.message);

  final String message;
}

/// 输出设备停摆（长时间无消费；典型：蓝牙 HFP 已连接但不可用 / 设备未就绪）。
/// 播放不会自行恢复，交由 UI 提示用户切换系统默认输出设备。
class EngineSinkStall extends EngineEvent {
  const EngineSinkStall(this.message);

  final String message;
}
