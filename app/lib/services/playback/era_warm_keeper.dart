// ArchoeraMvsync UI
// Copyright (C) 2026 Archoera && BetaStudio2
// SPDX-License-Identifier: AGPL-3.0-or-later

/// M7 试验 A：EraAudio 池空闲温存（warm retention）的 Dart 宿主侧接线。
///
/// 背景（docs/eraaudio-elastic-warm-runtime.md §2）：C 侧在最后一路播放归还
/// 且温存开启（`ARCHOERA_ERA_WARM_MS` 或 `native_decoder_pool_set_warm_ms`）
/// 时保留池并设置 idle deadline（`warm_info` state==2）。到期回收必须由
/// 「寿命覆盖空闲期的非池控制路径」驱动；宿主不新增常驻线程/协调器，也不
/// 主动开启温存（默认关闭，行为不变），只在播放结束后的空闲期挂**单个
/// 一次性 Timer** 到剩余时间；到点调用 `native_decoder_pool_reap_due`，由 C
/// 在锁内复核 gen/epoch/deadline 后锁外停池。
///
/// 库引用语义：媒体引擎的 Worker/池线程运行在库代码段上，温存期间若主
/// isolate 释放引用导致 dlclose 会 unmap 正在执行的代码。因此显式停止路径
/// 的 [EngineBindings.release] 经 [EraWarmKeeper.requestReleaseLibrary] 延迟到
/// 确认池已不存在（warm_info 为 null 或 state==0）后再执行；state==2（armed）
/// 与 state==3（expired_pending，仍有 C 侧临时借用）都保留延迟意图、绝不
/// dlclose（state==3 由 C 在最后一个借用归还时自行停机）。新播放开始
/// （[onPlaybackBegin]）取消延迟意图并沿用现有库引用（pin 幂等）。
///
/// 线程/isolate：Timer 回调只做一次短查询并按需发起**一次性**后台 isolate
/// 调 reap_due（C 的停池是锁外 join，避免阻塞 UI isolate）；状态查询走本
/// isolate 已打开的库句柄，不会为查询额外 open/acquire 库。
library;

import 'dart:async';
import 'dart:isolate';

import '../log/log.dart';
import 'engine_bindings.dart';

/// 单次定时器句柄（测试注入假实现；生产为 [Timer] 薄包装）。
abstract interface class EraWarmTimer {
  void cancel();
}

/// 定时器工厂：创建单个一次性定时器。
typedef EraWarmTimerFactory = EraWarmTimer Function(
  Duration delay,
  void Function() onFire,
);

/// 温存控制面（C 导出薄封装；测试可注入假实现）。
abstract interface class EraWarmControl {
  /// 查询当前温存轮次（库未加载/旧库缺符号返回 null；不建池、不续期）。
  EraWarmInfo? query();

  /// 请求到期回收：`native_decoder_pool_reap_due(gen, epoch, deadline_ns, 0)`。
  /// 返回 1 = 已摘除并锁外停池；0 = 未到期/旧通知/仍有临时借用/缺符号。
  Future<int> reapDue({
    required int gen,
    required int epoch,
    required int deadlineNs,
  });

  /// 释放本 isolate 持有的 mediaengine 库引用（延迟释放的最终动作）。
  void releaseLibrary();
}

/// 生产控制面：查询复用主 isolate 已打开的库；回收放一次性后台 isolate。
class _EngineWarmControl implements EraWarmControl {
  const _EngineWarmControl();

  @override
  EraWarmInfo? query() => EngineBindings.queryWarmInfo();

  @override
  Future<int> reapDue({
    required int gen,
    required int epoch,
    required int deadlineNs,
  }) {
    // 后台一次性 isolate：reap_due 会锁外 zk_engine_shutdown（join 线程），
    // 不在 UI isolate 同步等待。子 isolate 自行 open 并在退出前配对 release；
    // 主 isolate 的库引用由 keeper 延迟到本次回收完成后再释放，保证库映射
    // 在整个回收期间仍有效。
    return Isolate.run<int>(() {
      try {
        final bindings = EngineBindings.instance;
        return bindings.poolReapDue(
          gen: gen,
          epoch: epoch,
          deadlineNs: deadlineNs,
        );
      } catch (_) {
        return 0;
      } finally {
        // 配对本子 isolate 的 open（主 isolate 仍持有自己的引用）。
        EngineBindings.release();
      }
    });
  }

  @override
  void releaseLibrary() {
    try {
      EngineBindings.release();
    } catch (e) {
      Log.w('warm', 'release mediaengine library reference failed: $e');
    }
  }
}

class _DartWarmTimer implements EraWarmTimer {
  _DartWarmTimer(Duration delay, void Function() onFire) {
    _timer = Timer(delay, onFire);
  }

  late final Timer _timer;

  @override
  void cancel() => _timer.cancel();
}

EraWarmTimer _defaultTimerFactory(Duration delay, void Function() onFire) =>
    _DartWarmTimer(delay, onFire);

/// 温存宿主接线器（每 isolate 一份；无后台线程、无周期轮询）。
///
/// 不变量：
/// - 仅当 `warm_info` 显示 armed（state==2）时才持有定时器；
/// - 同一时刻至多一个待执行定时器；提前醒来按新的剩余时间重挂单个 Timer；
/// - 每次重挂/取消/新播放都递增轮次令牌，在途异步回收的旧结果一律丢弃；
/// - 延迟释放最多执行一次，重复请求安全。
class EraWarmKeeper {
  EraWarmKeeper({EraWarmControl? control, EraWarmTimerFactory? timerFactory})
    : _control = control ?? const _EngineWarmControl(),
      _timerFactory = timerFactory ?? _defaultTimerFactory;

  /// 宿主播放路径使用的全局单例。测试请直接构造独立实例注入假控制面。
  static final EraWarmKeeper instance = EraWarmKeeper();

  final EraWarmControl _control;
  final EraWarmTimerFactory _timerFactory;

  EraWarmTimer? _timer;

  /// 轮次令牌：新播放/重挂/取消/退出时递增；异步回收完成时令牌不符即丢弃。
  int _seq = 0;

  /// 当前已武装轮次身份（仅 armed 时非空；供 reap_due 代际校验）。
  int? _gen;
  int? _epoch;
  int? _deadlineNs;

  /// 本轮的后台回收在途（同轮次不重复派发）。
  bool _reapInFlight = false;
  /// 显式停止提出的库引用延迟释放意图（新播放开始即作废）。
  bool _releasePending = false;

  /// 诊断/测试：当前是否挂有待执行的单次定时器。
  bool get hasScheduledTimer => _timer != null;

  /// 诊断/测试：是否有待完成的库引用延迟释放。
  bool get releasePending => _releasePending;

  /// 诊断/测试：当前记录的已武装轮次代际（未武装为 null）。
  int? get armedGen => _gen;

  /// 新播放开始（[AudioEngineProcess.start] 顶部调用）：取消旧定时器与延迟
  /// 释放意图。新会话沿用主 isolate 现有库引用（pin 幂等）；旧温存由 C 侧
  /// `pool_begin` 同锁取消回收并复用，迟到通知另有 gen/epoch/deadline 校验。
  void onPlaybackBegin() {
    _seq++;
    _cancelTimer();
    _clearIdentity();
    _reapInFlight = false;
    _releasePending = false;
  }

  /// 引擎会话收尾完成后调用（C 引擎线程已执行 `pool_end_ex(1)`）。
  ///
  /// 仅当 `warm_info` 显示 armed 时挂单个一次性定时器；未开启温存/池已停/
  /// 旧库缺符号时清理本轮（保持默认行为不变）。
  void onEngineStopped() {
    final info = _safeQuery();
    if (info == null || !info.armed) {
      _cancelRound();
      _releaseIfAllowed(info);
      return;
    }
    // 已有同轮次回收在途：完成时会复核并重挂，不重复派发。
    if (_reapInFlight) return;
    _arm(info);
  }

  /// 显式停止路径请求释放本 isolate 的库引用。
  ///
  /// 池仍在温存 → 延迟到 reap 完成/已不 armed 后再释放（避免 dlclose 正在
  /// 运行池线程的库）；否则按既有语义立即释放。
  void requestReleaseLibrary() {
    final info = _safeQuery();
    if (info != null && info.armed) {
      _releasePending = true;
      // 已有定时器或在途回收：由它们负责最终释放，不重复挂载。
      if (_timer == null && !_reapInFlight) _arm(info);
      return;
    }
    _cancelRound();
    _releasePending = true;
    _releaseIfAllowed(info);
  }

  /// 应用退出前调用：取消未触发的定时器并作废在途轮次。
  ///
  /// 不在此同步调用 C 回收/释放库引用：退出路径不得阻塞，也不能在池线程仍
  /// 运行时 dlclose；进程退出由 OS 回收。
  void onAppExit() {
    _seq++;
    _cancelTimer();
    _clearIdentity();
    _reapInFlight = false;
    _releasePending = false;
  }

  EraWarmInfo? _safeQuery() {
    try {
      return _control.query();
    } catch (_) {
      return null;
    }
  }

  /// 以 [info] 的最新身份与剩余时间挂单个一次性定时器（保留延迟释放意图）。
  void _arm(EraWarmInfo info) {
    final remainingNs = info.deadlineNs > info.nowNs
        ? info.deadlineNs - info.nowNs
        : 0;
    _seq++;
    final token = _seq;
    _cancelTimer();
    _gen = info.gen;
    _epoch = info.epoch;
    _deadlineNs = info.deadlineNs;
    _reapInFlight = false;
    _timer = _timerFactory(_nsToDuration(remainingNs), () {
      // ignore: discarded_futures
      unawaited(_onTimer(token));
    });
  }

  Future<void> _onTimer(int token) async {
    if (token != _seq) return;
    _timer = null;
    final gen = _gen;
    final epoch = _epoch;
    final deadline = _deadlineNs;
    if (gen == null || epoch == null || deadline == null) return;
    if (_reapInFlight) return;
    _reapInFlight = true;
    var removed = 0;
    try {
      removed = await _control.reapDue(
        gen: gen,
        epoch: epoch,
        deadlineNs: deadline,
      );
    } catch (_) {
      removed = 0;
    }
    // 等待期间被新播放/新一轮/退出取代：旧通知结果丢弃（不触碰新状态）。
    if (token != _seq) return;
    _reapInFlight = false;
    if (removed != 0) {
      // 到期且无临时借用：C 已摘除并在锁外完成停池，温存轮次结束。
      _clearIdentity();
      _releaseIfAllowed(null);
      return;
    }
    // 未回收：复核当前状态（提前醒来 / 旧通知 / 仍有临时借用 / 库不可用）。
    final info = _safeQuery();
    if (info != null && info.armed) {
      // 仍 armed（提前醒来或轮次更新）：按新的剩余时间重挂单个 Timer，
      // 不是周期轮询。
      _arm(info);
      return;
    }
    // 非 armed 时结束本轮；仍有临时借用时只保留释放意图，等待后续事件。
    _cancelRound();
    _releaseIfAllowed(info);
  }

  /// 仅在确认池已不存在（[info] 为 null 或 state==0）时执行延迟的库引用释放。
  ///
  /// - state==2（armed）与 state==3（expired_pending，已到期但仍有 C 侧临时
  ///   借用）：池/线程仍在使用库代码，不得 dlclose；保留 [_releasePending]
  ///   等待后续机会（下一次 stop 请求、新播放取消或进程退出）。不引入周期
  ///   轮询定时器；state==3 的最终停机由 C 在最后一个借用归还时完成。
  /// - state==1（新业务活跃）：释放意图作废，引用留给新会话（其停止时会重新
  ///   提出），绝不在播放中 dlclose。
  void _releaseIfAllowed(EraWarmInfo? info) {
    if (!_releasePending) return;
    if (info != null && info.state != 0) {
      if (info.state == 1) _releasePending = false;
      // state==2 / state==3：仍在使用的池不得销毁，保留延迟释放意图。
      return;
    }
    _releasePending = false;
    try {
      _control.releaseLibrary();
    } catch (e) {
      Log.w('warm', 'delayed release of mediaengine library reference failed: $e');
    }
  }

  void _cancelRound() {
    _seq++;
    _cancelTimer();
    _clearIdentity();
    _reapInFlight = false;
  }

  void _cancelTimer() {
    final timer = _timer;
    _timer = null;
    timer?.cancel();
  }

  void _clearIdentity() {
    _gen = null;
    _epoch = null;
    _deadlineNs = null;
  }

  /// 纳秒剩余时间 → 定时器时长（向上取整到微秒，避免精度差造成零间隔重挂）。
  static Duration _nsToDuration(int ns) {
    if (ns <= 0) return Duration.zero;
    final us = (ns + 999) ~/ 1000;
    if (us <= 0) return Duration.zero;
    return Duration(microseconds: us);
  }
}
