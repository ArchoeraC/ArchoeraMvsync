// ArchoeraMvsync UI
// Copyright (C) 2026 Archoera && BetaStudio2
// SPDX-License-Identifier: AGPL-3.0-or-later

/// M7 试验 A：Dart 宿主侧温存接线（[EraWarmKeeper]）回归测试。
///
/// 用注入的假控制面与假单次定时器确定性验证：
///   - 非 armed 不挂 Timer；仅 armed 时挂单个一次性定时器到剩余时间；
///   - 到期以正确 (gen, epoch, deadline_ns) 调用 reap_due；
///   - 提前醒来按新的剩余时间重挂单个 Timer（不是周期轮询）；
///   - 新播放开始取消定时器与延迟释放意图；
///   - 库引用延迟释放只执行一次且最终释放；新业务活跃（state==1）时不 dlclose；
///   - state==3（expired_pending，仍有临时借用）不释放且保留延迟释放意图；
///   - 旧通知/异常/退出路径安全；
///   - 状态查询不会为查询额外打开/引用 native 库。
library;

import 'dart:async';

import 'package:archoera_mvsync/services/native_lib_paths.dart';
import 'package:archoera_mvsync/services/native_library_registry.dart'
    as registry;
import 'package:archoera_mvsync/services/playback/engine_bindings.dart';
import 'package:archoera_mvsync/services/playback/era_warm_keeper.dart';
import 'package:flutter_test/flutter_test.dart';

/// 微任务冲排（Timer 回调内的异步回收完成为微任务）。
Future<void> _flush() => Future<void>.delayed(Duration.zero);

/// 假单次定时器：记录延迟，由测试手动触发/取消。
class _FakeTimer implements EraWarmTimer {
  _FakeTimer(this.delay, this.onFire);

  final Duration delay;
  final void Function() onFire;
  bool cancelled = false;
  bool fired = false;

  @override
  void cancel() => cancelled = true;

  void fire() {
    if (cancelled || fired) return;
    fired = true;
    onFire();
  }

  bool get active => !cancelled && !fired;
}

class _TimerHarness {
  final List<_FakeTimer> timers = <_FakeTimer>[];

  int get activeCount => timers.where((t) => t.active).length;

  EraWarmTimer create(Duration delay, void Function() onFire) {
    final t = _FakeTimer(delay, onFire);
    timers.add(t);
    return t;
  }
}

/// 假温存控制面：可编排 query 返回值、reap 结果与在途门闩。
class _FakeControl implements EraWarmControl {
  EraWarmInfo? info;
  int queries = 0;
  int releases = 0;
  final List<({int gen, int epoch, int deadlineNs})> reaps = [];
  int reapResult = 0;
  bool throwOnReap = false;
  Completer<int>? reapGate;

  @override
  EraWarmInfo? query() {
    queries++;
    return info;
  }

  @override
  Future<int> reapDue({
    required int gen,
    required int epoch,
    required int deadlineNs,
  }) async {
    reaps.add((gen: gen, epoch: epoch, deadlineNs: deadlineNs));
    if (throwOnReap) throw StateError('reap boom');
    final gate = reapGate;
    if (gate != null) return gate.future;
    return reapResult;
  }

  @override
  void releaseLibrary() => releases++;
}

EraWarmInfo _info({
  int gen = 7,
  int epoch = 3,
  int nowNs = 1000000000,
  int deadlineNs = 2000000000,
  int state = 2,
}) => EraWarmInfo(
  gen: gen,
  epoch: epoch,
  deadlineNs: deadlineNs,
  nowNs: nowNs,
  state: state,
);

({EraWarmKeeper keeper, _FakeControl control, _TimerHarness timers})
_newKeeper() {
  final control = _FakeControl();
  final timers = _TimerHarness();
  final keeper = EraWarmKeeper(control: control, timerFactory: timers.create);
  return (keeper: keeper, control: control, timers: timers);
}

void main() {
  test('非 armed 不挂 Timer（无池 / active / expired_pending / 库缺失）', () {
    for (final info in <EraWarmInfo?>[
      null,
      _info(state: 0, gen: 0, epoch: 0, deadlineNs: 0),
      _info(state: 1),
      _info(state: 3),
    ]) {
      final env = _newKeeper();
      env.control.info = info;
      env.keeper.onEngineStopped();
      expect(
        env.timers.timers,
        isEmpty,
        reason: 'state=${info?.state} 不应挂 Timer',
      );
      expect(env.keeper.hasScheduledTimer, isFalse);
      expect(env.keeper.armedGen, isNull);
    }
  });

  test('armed：按剩余时间挂单个 Timer，到期以正确身份调用 reap_due', () async {
    final env = _newKeeper();
    env.control.info = _info();
    env.keeper.onEngineStopped();
    expect(env.timers.timers, hasLength(1));
    expect(env.timers.timers.single.delay, const Duration(seconds: 1));
    expect(env.keeper.hasScheduledTimer, isTrue);

    env.control.reapResult = 1;
    env.timers.timers.single.fire();
    await _flush();

    expect(env.control.reaps, hasLength(1));
    expect(env.control.reaps.single.gen, 7);
    expect(env.control.reaps.single.epoch, 3);
    expect(env.control.reaps.single.deadlineNs, 2000000000);
    expect(env.keeper.hasScheduledTimer, isFalse);
    expect(env.keeper.armedGen, isNull);
    // 未请求释放：不主动动库引用。
    expect(env.control.releases, 0);
    expect(env.timers.timers, hasLength(1), reason: '回收成功后不再挂新 Timer');
  });

  test('提前醒来且仍 armed：按新的剩余时间重挂单个 Timer（非轮询）', () async {
    final env = _newKeeper();
    env.control.info = _info();
    env.keeper.onEngineStopped();

    // 提前醒来：reap_due 未到期返回 0；查询显示同一轮次、剩余 500ms。
    env.control.reapResult = 0;
    env.control.info = _info(nowNs: 1500000000);
    env.timers.timers.single.fire();
    await _flush();

    expect(env.control.reaps, hasLength(1));
    expect(env.timers.activeCount, 1, reason: '任一时刻至多一个待执行定时器');
    expect(env.timers.timers, hasLength(2));
    expect(env.timers.timers.last.delay, const Duration(milliseconds: 500));

    // 第二次到期：成功回收。
    env.control.reapResult = 1;
    env.control.info = _info(state: 0, gen: 0, epoch: 0, deadlineNs: 0);
    env.timers.timers.last.fire();
    await _flush();

    expect(env.control.reaps, hasLength(2));
    expect(env.control.reaps.last.gen, 7);
    expect(env.control.reaps.last.epoch, 3);
    expect(env.timers.activeCount, 0);
    expect(env.keeper.hasScheduledTimer, isFalse);
  });

  test('旧通知迟到：reap 返回 0 且查询为新一轮 → 用新身份重挂', () async {
    final env = _newKeeper();
    env.control.info = _info();
    env.keeper.onEngineStopped();

    env.control.reapResult = 0;
    env.control.info = _info(
      gen: 9,
      epoch: 5,
      nowNs: 5000000000,
      deadlineNs: 7000000000,
    );
    env.timers.timers.single.fire();
    await _flush();

    expect(env.timers.timers, hasLength(2));
    expect(env.timers.timers.last.delay, const Duration(seconds: 2));
    expect(env.keeper.armedGen, 9);

    env.control.reapResult = 1;
    env.timers.timers.last.fire();
    await _flush();
    expect(env.control.reaps.last.gen, 9);
    expect(env.control.reaps.last.epoch, 5);
    expect(env.control.reaps.last.deadlineNs, 7000000000);
  });

  test('新播放开始：取消待执行 Timer 与延迟释放意图，旧通知不再清退', () async {
    final env = _newKeeper();
    env.control.info = _info();
    env.keeper.onEngineStopped();
    env.keeper.requestReleaseLibrary();
    expect(env.keeper.releasePending, isTrue);
    expect(env.control.releases, 0);

    env.keeper.onPlaybackBegin();
    expect(env.keeper.hasScheduledTimer, isFalse);
    expect(env.keeper.releasePending, isFalse);
    expect(env.keeper.armedGen, isNull);
    expect(env.timers.activeCount, 0);

    // 被取消的旧定时器即使被驱动也不会调用 reap / 释放。
    env.timers.timers.single.fire();
    await _flush();
    expect(env.control.reaps, isEmpty);
    expect(env.control.releases, 0);
  });

  test('库引用延迟释放：只延迟一次，最终在 reap 完成后释放一次', () async {
    final env = _newKeeper();
    env.control.info = _info();
    env.keeper.onEngineStopped();

    // 显式停止提出释放请求（重复请求安全，不重复挂 Timer）。
    env.keeper.requestReleaseLibrary();
    env.keeper.requestReleaseLibrary();
    expect(env.control.releases, 0);
    expect(env.keeper.releasePending, isTrue);
    expect(env.timers.timers, hasLength(1));

    env.control.reapResult = 1;
    env.control.info = _info(state: 0, gen: 0, epoch: 0, deadlineNs: 0);
    env.timers.timers.single.fire();
    await _flush();

    expect(env.control.releases, 1);
    expect(env.keeper.releasePending, isFalse);
    expect(env.keeper.hasScheduledTimer, isFalse);

    // 再次收尾（池已停）：无待释放意图 → 不重复释放。
    env.keeper.onEngineStopped();
    expect(env.control.releases, 1);
    expect(env.timers.timers, hasLength(1));
  });

  test('提前醒来重挂时保留延迟释放意图，最终仍释放一次', () async {
    final env = _newKeeper();
    env.control.info = _info();
    env.keeper.onEngineStopped();
    env.keeper.requestReleaseLibrary();

    env.control.reapResult = 0;
    env.control.info = _info(nowNs: 1800000000);
    env.timers.timers.single.fire();
    await _flush();
    expect(env.timers.timers, hasLength(2));
    expect(env.keeper.releasePending, isTrue);
    expect(env.control.releases, 0);

    env.control.reapResult = 1;
    env.timers.timers.last.fire();
    await _flush();
    expect(env.control.releases, 1);
    expect(env.keeper.releasePending, isFalse);
  });

  test('未 armed 的停止路径：立即释放库引用（既有语义不变）', () {
    final env = _newKeeper();
    env.control.info = _info(state: 0, gen: 0, epoch: 0, deadlineNs: 0);
    env.keeper.requestReleaseLibrary();
    expect(env.control.releases, 1);
    expect(env.timers.timers, isEmpty);
    expect(env.control.reaps, isEmpty);
    expect(env.keeper.releasePending, isFalse);
  });

  test('在途回收被新播放取代：旧完成结果被丢弃，不释放库引用', () async {
    final env = _newKeeper();
    env.control.info = _info();
    env.keeper.onEngineStopped();
    env.keeper.requestReleaseLibrary();

    final gate = Completer<int>();
    env.control.reapGate = gate;
    env.timers.timers.single.fire();
    await _flush();
    expect(env.control.reaps, hasLength(1));

    // 回收尚未完成时开始新播放（新会话在同一个库上建池）。
    env.keeper.onPlaybackBegin();
    gate.complete(1);
    await _flush();
    expect(env.control.releases, 0, reason: '旧通知不得释放新会话仍在用的库');
    expect(env.keeper.hasScheduledTimer, isFalse);
    expect(env.keeper.armedGen, isNull);
  });

  test('回收复核时若新业务活跃（state==1）：不 dlclose，释放意图作废', () async {
    final env = _newKeeper();
    env.control.info = _info();
    env.keeper.onEngineStopped();
    env.keeper.requestReleaseLibrary();

    env.control.reapResult = 0;
    env.control.info = _info(state: 1, gen: 8, epoch: 4, deadlineNs: 0);
    env.timers.timers.single.fire();
    await _flush();

    expect(env.control.releases, 0);
    expect(env.keeper.releasePending, isFalse);
    expect(env.keeper.hasScheduledTimer, isFalse);
  });

  test('state==3（expired_pending，仍有临时借用）：请求释放不 dlclose，待无池后释放一次', () {
    final env = _newKeeper();
    env.control.info = _info(state: 3);
    env.keeper.requestReleaseLibrary();
    expect(env.control.releases, 0, reason: 'state==3 时池仍在用库，不得释放');
    expect(env.keeper.releasePending, isTrue, reason: '延迟释放意图必须保留');
    expect(env.timers.timers, isEmpty, reason: 'state==3 不挂 Timer / 不轮询');

    // 临时借用归还、C 侧自行停机后（state==0）：下一次请求只释放一次。
    env.control.info = _info(state: 0, gen: 0, epoch: 0, deadlineNs: 0);
    env.keeper.requestReleaseLibrary();
    expect(env.control.releases, 1);
    expect(env.keeper.releasePending, isFalse);
  });

  test('到期复核进入 state==3：不释放且不挂轮询 Timer，保留意图待后续释放', () async {
    final env = _newKeeper();
    env.control.info = _info();
    env.keeper.onEngineStopped();
    env.keeper.requestReleaseLibrary();

    // 到期但仍有临时借用：reap_due 返回 0，查询为 state==3。
    env.control.reapResult = 0;
    env.control.info = _info(state: 3, deadlineNs: 0);
    env.timers.timers.single.fire();
    await _flush();

    expect(env.control.releases, 0, reason: 'state==3 不得 dlclose');
    expect(env.keeper.releasePending, isTrue);
    expect(env.keeper.hasScheduledTimer, isFalse, reason: '不引入周期轮询定时器');

    // 借用归还、池停机后：下一次 stop/收尾流程释放一次，不重复释放。
    env.control.info = _info(state: 0, gen: 0, epoch: 0, deadlineNs: 0);
    env.keeper.requestReleaseLibrary();
    expect(env.control.releases, 1);
    expect(env.keeper.releasePending, isFalse);
    env.keeper.onEngineStopped();
    expect(env.control.releases, 1);
  });

  test('reap_due 异常安全：按未回收复核，必要时重挂/释放', () async {
    final env = _newKeeper();
    env.control.info = _info();
    env.keeper.onEngineStopped();
    env.keeper.requestReleaseLibrary();

    // 异常后查询仍 armed → 重挂，不释放。
    env.control.throwOnReap = true;
    env.timers.timers.single.fire();
    await _flush();
    expect(env.timers.timers, hasLength(2));
    expect(env.timers.activeCount, 1);
    expect(env.control.releases, 0);

    // 异常后查询已不 armed（无池）→ 清理并完成延迟释放。
    env.control.info = _info(state: 0, gen: 0, epoch: 0, deadlineNs: 0);
    env.timers.timers.last.fire();
    await _flush();
    expect(env.control.releases, 1);
    expect(env.keeper.hasScheduledTimer, isFalse);
  });

  test('应用退出：取消定时器并作废在途轮次，不触发回收/释放', () async {
    final env = _newKeeper();
    env.control.info = _info();
    env.keeper.onEngineStopped();
    env.keeper.requestReleaseLibrary();

    env.keeper.onAppExit();
    expect(env.keeper.hasScheduledTimer, isFalse);
    expect(env.keeper.releasePending, isFalse);
    expect(env.keeper.armedGen, isNull);
    env.timers.timers.single.fire();
    await _flush();
    expect(env.control.reaps, isEmpty);
    expect(env.control.releases, 0);
  });

  test('状态查询不额外打开库（未加载时返回 null，引用计数保持 0）', () {
    expect(registry.isOpen(NativeModule.mediaEngine), isFalse);
    expect(registry.refsOf(NativeModule.mediaEngine), 0);
    expect(EngineBindings.queryWarmInfo(), isNull);
    expect(registry.isOpen(NativeModule.mediaEngine), isFalse);
    expect(registry.refsOf(NativeModule.mediaEngine), 0);
  });
}
