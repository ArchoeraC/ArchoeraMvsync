// ArchoeraMvsync UI
// Copyright (C) 2026 Archoera && BetaStudio2
// SPDX-License-Identifier: AGPL-3.0-or-later

part of '../audio_engine_process.dart';

/// 引擎事件行解析与分发（JSON 行 → [EngineEvent]）。
///
/// 只负责协议行到事件的映射与 [started]/[done] 门槛收敛；事件通道的建立
/// （事件泵/回退轮询）见 `engine_io.dart`，会话生命周期见
/// `engine_commands.dart`。
mixin _EngineParseMixin on _AudioEngineProcessBase {
  void _onControlLine(String line) {
    if (line.trim().isEmpty) return;
    try {
      final map = jsonDecode(line) as Map<String, dynamic>;
      switch (map['type']) {
        case 'ready':
          final outRate =
              (map['out_sample_rate'] as num?)?.toInt() ??
              (map['sample_rate'] as num?)?.toInt() ??
              0;
          _emit(
            EngineReady(
              version: map['version'] as String? ?? '',
              durationMs: (map['duration_ms'] as num?)?.toInt() ?? 0,
              sampleRate: (map['sample_rate'] as num?)?.toInt() ?? 0,
              outSampleRate: outRate,
              channels: (map['channels'] as num?)?.toInt() ?? 0,
              backend: map['backend'] as String?,
            ),
          );
          // 会话启动门槛：ready（管线建立、开始解码/出声）即放行。流式起播
          // 下此处后紧跟 playing（首块 PCM），done 仍在曲尾；启动收敛必须
          // 以 ready 为准（_startSession 由 `await done` 改为 `await started`）。
          if (!_startedCompleter.isCompleted) {
            _startedCompleter.complete();
          }
        case 'status':
          _emit(
            EngineStatus(
              positionMs: (map['position_ms'] as num?)?.toInt() ?? 0,
              durationMs: (map['duration_ms'] as num?)?.toInt() ?? 0,
              playing:
                  (map['playing'] as bool?) ?? (map['playing'] as num?) == 1,
            ),
          );
        case 'playing':
          _emit(
            EnginePlaying(
              durationMs: (map['duration_ms'] as num?)?.toInt() ?? 0,
            ),
          );
        case 'position':
          _emit(
            EnginePosition(
              positionMs: (map['position_ms'] as num?)?.toInt() ?? 0,
            ),
          );
        case 'fft':
          // 引擎推送的频谱帧（docs/spectrum-analyzer.md §6.1）。缺字段按
          // 契约默认值兜底（128 个 0 / 50ms / 40–16kHz / seq 0），单条坏帧
          // 不得影响播放。
          _emit(
            EngineFft(
              ldata: _bands(map['ldata']),
              rdata: _bands(map['rdata']),
              lpeak: _bands(map['lpeak']),
              rpeak: _bands(map['rpeak']),
              beat: _unitValue(map['beat']),
              seq: (map['seq'] as num?)?.toInt() ?? 0,
              intervalMs: (map['interval_ms'] as num?)?.toInt() ?? 50,
              minHz: (map['min_hz'] as num?)?.toInt() ?? 40,
              maxHz: (map['max_hz'] as num?)?.toInt() ?? 16000,
            ),
          );
        case 'event_interval':
          _emit(
            EngineEventInterval(
              intervalMs: (map['interval_ms'] as num?)?.toInt() ?? 0,
            ),
          );
        case 'player:ended':
          _emit(const EnginePlayerEnded());
        case 'sink_changed':
          _emit(
            EngineSinkChanged(
              ok: (map['ok'] as bool?) ?? (map['ok'] as num?) == 1,
              err: map['err'] as String?,
            ),
          );
        case 'source_ready':
          _emit(const EngineSourceReady());
        case 'source_switched':
          _emit(
            EngineSourceSwitched((map['position_ms'] as num?)?.toInt() ?? 0),
          );
        case 'source_error':
          _emit(EngineSourceError(map['message'] as String? ?? 'unknown'));
        case 'sink_stall':
          _emit(EngineSinkStall(map['message'] as String? ?? '输出设备无消费'));
        case 'done':
          if (!_doneCompleter.isCompleted) {
            _doneCompleter.complete();
          }
          _emit(const EngineDone());
        case 'error':
          final msg = map['message'] as String? ?? 'unknown';
          final status = (map['status'] as num?)?.toInt() ?? 0;
          // done 兼容语义保留：引擎错误也终结「整曲转码」等待（done 仅在
          // 内容 EOF 完成；错误提前到达即失败）。
          if (!_doneCompleter.isCompleted) {
            _doneCompleter.completeError(StateError('引擎错误: $msg'));
          }
          // started 门槛：错误若先于 ready 到达（如管线创建失败）→ 启动失败；
          // ready 已到达后的运行期错误不重放门槛（由 EngineError 事件通知）。
          if (!_startedCompleter.isCompleted) {
            _startedCompleter.completeError(
              EngineStartError('引擎错误: $msg', status: status),
            );
          }
          _emit(EngineError(msg, status: status));
        case 'exited':
          // 引擎线程退出：正常收尾时 done 已完成；若 ready/done 尚未到达就
          // 退出——如启动失败 / 解码异常 / 被 destroy 抢占（此时 _stopEngine
          // 已先经 stop() 放行门槛，这里不重复）——补失败结果，否则启动/切歌
          // 流程会永久挂等（buffering 卡死、表现为「启动后无法播放」）。
          final code = (map['code'] as num?)?.toInt() ?? 0;
          if (!_doneCompleter.isCompleted) {
            _doneCompleter.completeError(StateError('引擎异常退出（code=$code）'));
          }
          if (!_startedCompleter.isCompleted) {
            _startedCompleter.completeError(StateError('引擎异常退出（code=$code）'));
          }
          _emit(EngineExited(code));
      }
    } catch (_) {
      // 非协议行忽略
    }
  }

  /// 解析 `fft` 事件的 0..1 标量（如 `beat`）：整数按 0..255 编码还原，
  /// 浮点按契约原值；缺失/非法项按 0 兜底。
  static double _unitValue(Object? raw) {
    if (raw is int) return (raw / 255.0).clamp(0.0, 1.0).toDouble();
    if (raw is num) return raw.toDouble().clamp(0.0, 1.0).toDouble();
    return 0;
  }

  /// 解析 `fft` 事件的频带数组：固定 128 个 `[0,1]`，缺失/非法项按 0 兜底。
  ///
  /// 引擎为压缩事件体积用 0..255 整数编码（mediaengine_lib.c `spec_emit_cb`），
  /// 这里按元素类型还原：整数 / 255，浮点按契约原值。每次事件新建 List
  /// （不复用跨事件缓冲），避免 UI 持有被下一帧覆盖的数据。
  static List<double> _bands(Object? raw, {int bins = 128}) {
    final out = List<double>.filled(bins, 0);
    if (raw is List) {
      final n = raw.length < bins ? raw.length : bins;
      for (var i = 0; i < n; i++) {
        final v = raw[i];
        if (v is int) {
          out[i] = (v / 255.0).clamp(0.0, 1.0).toDouble();
        } else if (v is num) {
          out[i] = v.toDouble().clamp(0.0, 1.0).toDouble();
        }
      }
    }
    return out;
  }

  void _emit(EngineEvent event) {
    if (!_eventsCtrl.isClosed) {
      _eventsCtrl.add(event);
    }
  }
}
