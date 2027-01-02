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
  test('no timer when not armed (no pool / active / expired_pending / library missing)', () {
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
        reason: 'state=${info?.state} must not schedule a timer',
      );
      expect(env.keeper.hasScheduledTimer, isFalse);
      expect(env.keeper.armedGen, isNull);
    }
  });

  test('armed: schedules a single timer for the remaining time and calls reap_due with the right identity', () async {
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
    expect(env.timers.timers, hasLength(1), reason: 'no new timer after a successful reap');
  });

  test('waking early while still armed reschedules a single timer for the new remainder (no polling)', () async {
    final env = _newKeeper();
    env.control.info = _info();
    env.keeper.onEngineStopped();

    // 提前醒来：reap_due 未到期返回 0；查询显示同一轮次、剩余 500ms。
    env.control.reapResult = 0;
    env.control.info = _info(nowNs: 1500000000);
    env.timers.timers.single.fire();
    await _flush();

    expect(env.control.reaps, hasLength(1));
    expect(env.timers.activeCount, 1, reason: 'at most one pending timer at any time');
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

  test('a late old notification: reap returns 0 and the query is a new round -> reschedules with the new identity', () async {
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

  test('new playback starts: cancels the pending timer and the delayed release intent, so old notifications no longer reap', () async {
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

  test('delayed library release: delayed once and finally released once after reap completes', () async {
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

  test('rescheduling after an early wake keeps the delayed release intent and still releases once', () async {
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

  test('the stop path when not armed releases the library reference immediately (legacy semantics unchanged)', () {
    final env = _newKeeper();
    env.control.info = _info(state: 0, gen: 0, epoch: 0, deadlineNs: 0);
    env.keeper.requestReleaseLibrary();
    expect(env.control.releases, 1);
    expect(env.timers.timers, isEmpty);
    expect(env.control.reaps, isEmpty);
    expect(env.keeper.releasePending, isFalse);
  });

  test('an in-flight reap superseded by new playback drops the old result and releases no reference', () async {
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
    expect(env.control.releases, 0, reason: 'an old notification must not release the library the new session still uses');
    expect(env.keeper.hasScheduledTimer, isFalse);
    expect(env.keeper.armedGen, isNull);
  });

  test('if new business is active on the reap recheck (state==1): no dlclose and the release intent is voided', () async {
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

  test('state==3 (expired_pending with temporary borrows): a release request does no dlclose and it releases once after the pool empties', () {
    final env = _newKeeper();
    env.control.info = _info(state: 3);
    env.keeper.requestReleaseLibrary();
    expect(env.control.releases, 0, reason: 'state==3 means the pool still uses the library, so it must not be released');
    expect(env.keeper.releasePending, isTrue, reason: 'the delayed release intent must be kept');
    expect(env.timers.timers, isEmpty, reason: 'state==3 schedules no timer / no polling');

    // 临时借用归还、C 侧自行停机后（state==0）：下一次请求只释放一次。
    env.control.info = _info(state: 0, gen: 0, epoch: 0, deadlineNs: 0);
    env.keeper.requestReleaseLibrary();
    expect(env.control.releases, 1);
    expect(env.keeper.releasePending, isFalse);
  });

  test('the recheck at expiry reaching state==3 releases nothing and schedules no polling timer, keeping the intent for a later release', () async {
    final env = _newKeeper();
    env.control.info = _info();
    env.keeper.onEngineStopped();
    env.keeper.requestReleaseLibrary();

    // 到期但仍有临时借用：reap_due 返回 0，查询为 state==3。
    env.control.reapResult = 0;
    env.control.info = _info(state: 3, deadlineNs: 0);
    env.timers.timers.single.fire();
    await _flush();

    expect(env.control.releases, 0, reason: 'state==3 must not dlclose');
    expect(env.keeper.releasePending, isTrue);
    expect(env.keeper.hasScheduledTimer, isFalse, reason: 'no periodic polling timer is introduced');

    // 借用归还、池停机后：下一次 stop/收尾流程释放一次，不重复释放。
    env.control.info = _info(state: 0, gen: 0, epoch: 0, deadlineNs: 0);
    env.keeper.requestReleaseLibrary();
    expect(env.control.releases, 1);
    expect(env.keeper.releasePending, isFalse);
    env.keeper.onEngineStopped();
    expect(env.control.releases, 1);
  });

  test('reap_due exception safety: rechecks as not reaped and reschedules/releases when needed', () async {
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

  test('app exit: cancels timers and voids in-flight rounds without reaping/releasing', () async {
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

  test('a state query opens no extra library handle (null when unloaded and the reference count stays 0)', () {
    expect(registry.isOpen(NativeModule.mediaEngine), isFalse);
    expect(registry.refsOf(NativeModule.mediaEngine), 0);
    expect(EngineBindings.queryWarmInfo(), isNull);
    expect(registry.isOpen(NativeModule.mediaEngine), isFalse);
    expect(registry.refsOf(NativeModule.mediaEngine), 0);
  });
}
