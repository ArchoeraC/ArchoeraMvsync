// ArchoeraMvsync UI
// Copyright (C) 2026 Archoera && BetaStudio2
// SPDX-License-Identifier: AGPL-3.0-or-later

import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:isolate';
import 'dart:ffi';

import 'package:ffi/ffi.dart';
import 'package:flutter/foundation.dart' show visibleForTesting;

import '../../stores/app_prefs.dart';
import 'engine_bindings.dart';
import 'era_warm_keeper.dart';
import 'native_session_gate.dart';

part 'audio_engine_process/engine_events.dart';
part 'audio_engine_process/engine_parse.dart';
part 'audio_engine_process/engine_io.dart';
part 'audio_engine_process/engine_commands.dart';

/// 引擎会话共享底座：会话字段与只读视图。
///
/// 事件行解析、事件通道（事件泵/回退轮询）、命令与收尾三组方法分别落在
/// 各 part 的同库私有 mixin（`engine_parse.dart` / `engine_io.dart` /
/// `engine_commands.dart`），均以本类为约束；[AudioEngineProcess] 按顺序
/// 混入它们，对外的类名、构造与事件流不变。
abstract class _AudioEngineProcessBase {
  _AudioEngineProcessBase({
    required this.handle,
    required this.sockDir,
    required this.outSampleRate,
    this.memoryMode = false,
  });

  /// C 侧引擎句柄（ArchoeraMediaEngine* 地址）。
  final int handle;

  final Directory sockDir;

  /// 管线实际输出采样率（ready 事件回填前为 0/48000 兜底）。
  final int outSampleRate;

  /// 内存播放模式（EngineConfig.no_disk_cache=1）：PCM 驻留引擎内存块列表，
  /// 不写 stream.wav/.pcm（频谱由引擎事件推送，与文件模式一致）。
  final bool memoryMode;

  late final StreamController<EngineEvent> _eventsCtrl;
  Timer? _pollTimer;
  bool _stopped = false;

  /// 接收 isolate 事件泵（推模式）：
  ///   - [_eventPort]：主 isolate 收事件串的端口（isolate 首条为就绪握手）；
  ///   - [_eventIsolate]：接收 isolate 句柄（阻塞在 `wait_event(-1)`）；
  ///   - [_pumpReady]：握手完成信号（首条消息到达即就绪）；
  ///   - [_pumpExitPort]：接收 isolate 退出通知（stop 等待其自行退场）。
  ReceivePort? _eventPort;
  Isolate? _eventIsolate;
  Completer<void>? _pumpReady;
  ReceivePort? _pumpExitPort;
  Completer<void>? _pumpExited;

  final Completer<void> _doneCompleter = Completer<void>();

  /// 会话启动门槛：收到引擎 `ready`（管线建立、开始解码）即完成；
  /// 启动失败（error/exited 先于 ready 到达）或 [stop] 主动放弃则释放。
  ///
  /// 语义随流式起播收敛：首块 PCM 即出声后，`done` 只在曲尾 EOF 到达，
  /// 「会话已可播放」必须以 ready（其后紧跟 playing/出声）为界，而非等
  /// 整曲转码结束——否则启动/切歌流程会卡到曲目播完（playAll 等按钮
  /// 全程 loading、期间无法切换曲目）。
  final Completer<void> _startedCompleter = Completer<void>();

  /// 会话已就绪（收到引擎 ready）或已失败/被 [stop] 放弃。
  Future<void> get started => _startedCompleter.future;

  /// 引擎控制事件流（ready/status/done/playing/position/fft/player:ended/error/exited）。
  Stream<EngineEvent> get events => _eventsCtrl.stream;

  /// 播放器 WAV 文件路径（**仅文件模式**使用；内存模式下引擎不写盘，
  /// 此值仅为会话目录占位，见 [memoryMode] / audio-memory-playback.md）。
  String get wavFilePath => '${sockDir.path}/stream.wav';

  /// 原始 PCM 文件路径（**仅文件模式**：引擎直写，供引擎频谱线程按播放位置
  /// `pread`；内存模式无此文件）。
  String get pcmFilePath => '${sockDir.path}/stream.pcm';

  /// 内容完整解码到 EOF（引擎发 done；WAV/PCM 文件完整）。
  ///
  /// 注意：流式起播下该事件在曲目末尾才到达，**不是**「播放已开始」的信号，
  /// 请用 [started] 作为会话启动门槛。
  Future<void> get done => _doneCompleter.future;

  /// 会话标识（UI 显示用：socket 目录名）。
  String get sessionId => sockDir.uri.pathSegments.last;
}

/// 音频引擎会话（桌面端 FFI 直连 libarchoera_mediaengine，替代进程 spawn + UDS）。
///
/// 生命周期：start（FFI create + 引擎线程转码）→ [started]（收到 ready，管线
/// 建立、开始解码/出声）→ 播放 → stop（destroy，清理会话目录）。
///
/// 事件语义（与 C 侧 mediaengine_lib.c 时序对应）：
///   - [started]：`ready` 事件（管线建立）到达即完成——**会话启动门槛**。
///     流式起播下首块 PCM 即出声（playing 紧跟 ready），done 只在曲尾 EOF
///     才到达，因此启动收敛必须以 ready 为准，不能等 done；
///   - [done]：内容完整解码到 EOF（内存块列表收全 / 文件模式下 WAV/PCM 完整）。
///     流式下 ≈ 曲目末尾，仅作「整曲解码完成」标记，不再作为启动门槛。
///
/// 通信模型（2026-08-07 用户决策，摆脱 AF_UNIX/TCP 兼容问题；事件推送
/// 2026-09-05 落地，取代 50ms 轮询）：
///   - 引擎在库内自有线程全速转码 + 播放，FFI 调用均为短调用；
///   - 事件经线程安全 FIFO，Dart 侧用**独立接收 isolate 阻塞等待**
///     `wait_event(..., -1)` 推送到主 isolate（空闲零唤醒/零轮询开销）；
///   - 控制命令（play/pause/seek/...）经 [sendCommand] 入命令 FIFO；
///   - 频谱由引擎独立线程分析并经 [EngineFft] 事件推送（2026-11-04 起），
///     Dart 侧不再拉 PCM / 调 FFI（docs/spectrum-analyzer.md §3）。
///
/// 事件驱动失败/调试可用 `ARCHOERA_EVENT_POLL_FALLBACK=1` 切回旧的 50ms
/// `pollEvent` 轮询（[AudioEngineProcess.start] 时读取，需冷启动生效）。
class AudioEngineProcess extends _AudioEngineProcessBase
    with _EngineParseMixin, _EngineIoMixin, _EngineCommandsMixin {
  /// 会话目录序号：与微秒时间戳共同保证并发会话目录唯一（无缝切换会短时并存两会话）。
  static int _sessionSeq = 0;

  /// 原生会话生命周期闸门：create（[start]）与 destroy（[stop]）串行执行。
  ///
  /// 切歌会「先停旧、再建新」；两者都经 `Isolate.run` 落到不同原生线程，
  /// 若并发进入引擎库，输出后端（PipeWire ALSA 插件的进程级全局 context）
  /// 的关闭与打开就会互相踩踏 —— 崩溃报告里 `thread=data-loop.0` 即该全局
  /// 数据环线程。串行化只覆盖原生调用本身，不阻塞下载/UI。
  static final NativeSessionGate _nativeGate = NativeSessionGate();

  /// 在原生会话闸门内执行一次引擎 FFI（目前用于设置页枚举输出设备）。
  ///
  /// 枚举会临时 `ma_context_init` 并逐个探测设备（ALSA 插件会开 PCM），
  /// 与正在播放的会话并发时会踩到插件的进程级全局 context（同样表现为
  /// `data-loop.0` 崩溃）。与 [start]/[stop] 共用同一闸门即可避免。
  /// 调用本身很快，且调用方已是异步上下文，不再额外起 isolate。
  static Future<T> runGated<T>(Future<T> Function() op) => _nativeGate.run(op);

  AudioEngineProcess._({
    required super.handle,
    required super.sockDir,
    required super.outSampleRate,
    super.memoryMode = false,
    bool startPoller = true,
  }) {
    _eventsCtrl = StreamController<EngineEvent>.broadcast();
    if (startPoller) {
      if (_usePollFallback) {
        // 回退模式：旧 50ms Timer 轮询（调试/事件泵不可用时的降级路径）。
        _pollTimer = Timer.periodic(_pollInterval, (_) => _drainEvents());
      } else if (handle != 0) {
        // 推模式：接收 isolate 阻塞 wait_event → SendPort 事件 → 本类分发。
        _pumpReady = Completer<void>();
        _startEventPump();
      }
    }
    // 兜底吞掉无人 await 的异步错误：error/exited 事件会给 started/done 补
    // completeError（见 _onControlLine），若此刻调用方已越过该门槛（如会话
    // 播放中被新会话取代/自然收尾），错误无监听者会落成 zone 未处理异常。
    // catchError 派生 future 忽略即可——原 future 仍可被后续任何真实监听者
    // （await / .timeout）收到同一结果，不影响语义。
    // ignore: discarded_futures
    _startedCompleter.future.catchError((_) {});
    // ignore: discarded_futures
    _doneCompleter.future.catchError((_) {});
    // 转码在引擎线程进行，无需消费 stdout（无进程管道）
  }

  /// 事件轮询间隔（仅回退模式使用：引擎事件低频，position 每 100ms 音频
  /// 1 帧）。
  static const _pollInterval = Duration(milliseconds: 50);

  /// 事件接收推送模式开关：设 `ARCHOERA_EVENT_POLL_FALLBACK=1` 切回旧的
  /// 50ms 轮询（默认关，走接收 isolate 阻塞等待 push）。
  static bool get _usePollFallback =>
      Platform.environment['ARCHOERA_EVENT_POLL_FALLBACK'] == '1';

  /// 测试专用：构造不连真实引擎、可手工投喂控制行的会话实例（handle=0 →
  /// 轮询/销毁不触碰 FFI；事件解析与 started/done 完成语义与真实会话一致）。
  @visibleForTesting
  factory AudioEngineProcess.testHarness() {
    final sockDir = Directory(
      '${Directory.systemTemp.path}/archoera-test-$pid-${DateTime.now().microsecondsSinceEpoch}',
    )..createSync(recursive: true);
    return AudioEngineProcess._(
      handle: 0,
      sockDir: sockDir,
      outSampleRate: 48000,
      startPoller: false,
    );
  }

  /// 测试专用：以一条 C 侧原始控制行（JSON）驱动事件/门槛状态机。
  @visibleForTesting
  void feedControlLine(String line) => _onControlLine(line);

  /// 启动引擎会话（FFI；pipeline_create 可能阻塞于网络 IO，放后台 isolate）。
  ///
  /// 参数覆盖架构文档 §5.6：bitrate/EQ/preamp/normalization/tempo/offset。
  /// [passthrough] 原音质直通：true = 引擎保持源采样率（默认）；false = 统一 48kHz。
  ///
  /// store 内存源（M2，docs/audio-memory-source.md）：[store] 非 0 时走
  /// `archoera_mediaengine_create_store`（source 忽略，引擎 AVIO-mem 解码）；
  /// 为 0 时走 [source] 的 `create`（现状）。[memoryStore] 标记 store 会话为
  /// 纯内存源；EngineConfig.noDisk 仍由 prefs 注入。
  static Future<AudioEngineProcess> start({
    required String source,
    String? headers,
    SegStoreHandle store = 0,
    bool memoryStore = false,
    int offsetMs = 0,
    int bitrate = 128000,
    bool passthrough = true,
    List<double>? eqGains,
    double preamp = 0,
    bool normalization = false,
    double? tempoSpeed,
    double? tempoPitch,
    double initialVolume = 1.0,
  }) async {
    // M7：新播放开始取消旧温存回收定时器与延迟释放意图（在任何 await 之前，
    // 避免旧通知清退新池）。C 侧另有 gen/epoch/deadline 校验双重保险。
    EraWarmKeeper.instance.onPlaybackBegin();
    // 会话目录统一走系统临时目录（Windows %TEMP% / POSIX /tmp）。
    // 文件模式：引擎 WAV/PCM 落盘（引擎频谱线程按播放位置 pread）；
    // 内存模式：仅作会话句柄目录（引擎不落盘，频谱走内存块窗口）。
    // 无缝切换会短时并存两个会话，故目录名用「微秒 + 单调序号」保证唯一
    //（避免同毫秒并发导致互相删目录/写同一 stream.wav）。
    final sockDir = Directory(
      '${Directory.systemTemp.path}/archoera-${Platform.localHostname}-$pid-'
      '${DateTime.now().microsecondsSinceEpoch}-${_sessionSeq++}',
    )..createSync(recursive: true);
    final playerFile = '${sockDir.path}/stream.wav';

    // 内存播放偏好（每次新会话读取，对下一首生效；文档 audio-memory-playback.md）：
    //   engineMemoryPlay=true → no_disk=1；cap：auto=0 / 用户 limit=MB×1024 / unlimited=-1。
    final mp = AppPrefs.load();
    final memoryOn = mp.engineMemoryPlay;
    final int memCapKb;
    if (!memoryOn) {
      memCapKb = 0;
    } else if (mp.pcmMemPolicy == 'unlimited') {
      memCapKb = -1;
    } else if (mp.pcmMemPolicy == 'limit') {
      memCapKb = mp.pcmMemLimitMb.clamp(1, 1 << 18) * 1024; // KB
    } else {
      memCapKb = 0; // auto
    }

    // 会话开始前在本 isolate 保持对 mediaengine 的引用（会话存续期间不卸载；
    // stop() 收尾时 release）。create/destroy/事件泵 isolate 各自配对 release。
    EngineBindings.pin();
    // FFI create 在后台 isolate 执行：pipeline_create 打开解码器/网络 IO 可能
    // 耗时数百 ms，避免阻塞 UI isolate。config 参数以标量值跨 isolate 传递。
    // 经 [_nativeGate] 串行：必须等上一会话的 destroy（join + 关设备）真正
    // 返回后再创建，避免输出后端全局 context 被并发开/关。
    final handleAddr = await _nativeGate.run(
      () => Isolate.run<int>(() {
        // 解码引擎偏好（'eraudio' → engineMode 1；其余稳定 FFmpeg → 0）：
        // 引擎模式在会话创建时读取持久化偏好，不随会话热替换，改动需冷启动生效。
        final engineMode = AppPrefs.load().engine == 'eraudio' ? 1 : 0;
        final cfg = engineConfigFromParams(
          bitrate: bitrate,
          passthrough: passthrough,
          offsetMs: offsetMs,
          eqGains: eqGains,
          preamp: preamp,
          normalization: normalization,
          tempoSpeed: tempoSpeed,
          tempoPitch: tempoPitch,
          engineMode: engineMode,
          noDiskCache: memoryOn ? 1 : 0,
          pcmMemCapKb: memCapKb,
          initialVolume: initialVolume,
        );
        try {
          final h = store != 0
              ? EngineBindings.instance.createStore(
                  store: store,
                  sessionDir: sockDir.path,
                  playerFile: playerFile,
                  config: cfg,
                )
              : EngineBindings.instance.create(
                  source: source,
                  headers: headers,
                  sessionDir: sockDir.path,
                  playerFile: playerFile,
                  config: cfg,
                );
          return h.address;
        } finally {
          calloc.free(cfg);
          // 本 isolate 的 open 必须配对 close，否则引用计数不归零、引擎库不卸载。
          EngineBindings.release();
        }
      }),
    );

    final engine = AudioEngineProcess._(
      handle: handleAddr,
      sockDir: sockDir,
      outSampleRate: passthrough ? 0 : 48000,
      memoryMode: memoryOn || memoryStore,
    );
    // 事件泵就绪（接收 isolate 已进入阻塞等待）：返回前确认事件通道可用，
    // 失败自动回退 50ms 轮询。引擎事件在 C FIFO 中排队，晚几 ms 不丢失。
    await engine._ensureEventDelivery();
    return engine;
  }

  /// 事件缓冲容量（对齐 pollEvent；常规事件行上限 511，频谱事件含
  /// ldata/rdata/lpeak/rpeak 四组 8-bit 数组，预留 4KB）。
  static const _eventBufCap = 4096;

  /// 接收 isolate 就绪握手哨兵（主 isolate 收到的首条消息；其后均为事件串）。
  static const int _enginePumpHandshake = 0x50_4D_50_21; // 'PMP!'
}
