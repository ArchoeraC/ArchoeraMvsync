// ArchoeraMvsync UI
// Copyright (C) 2026 Archoera && BetaStudio2
// SPDX-License-Identifier: AGPL-3.0-or-later

import 'package:flutter_test/flutter_test.dart';
import 'package:archoera_mvsync/apis/netease/api.dart';
import 'package:archoera_mvsync/apis/runtime.dart';

/// 回归（2026-10-14 实录）：**凭据库锁定期间的空会话被固化进缓存**，导致
/// m2a 用户用口令/恢复码解锁后 `loginStatus()` 仍读旧空缓存 → 登录态永远
/// 恢复不了（"恢复码解锁后没有读取登录态"）。
///
/// 根因：`_loadSession()` 无条件缓存 `sessionStore.get('netease')`，而启动阶段
/// （库仍锁定时）已有匿名注册/登录态查询调用过它。LEGACY 免密自动解锁故从未暴露。
class _FakeSessionStore implements SessionStore {
  final Map<String, Map<String, String>> data = {};
  bool locked = false;

  @override
  Map<String, String> get(String platform) => data[platform] ?? {};

  @override
  void save(String platform, Map<String, String> cookies) =>
      data[platform] = {...cookies};

  @override
  void clear(String platform) => data[platform] = {};

  @override
  bool get isLocked => locked;
}

void main() {
  late ApisRuntime prev;
  setUp(() {
    prev = getRuntime();
    invalidateNeteaseSessionCache(); // 模块级静态缓存：用例间显式复位
  });
  tearDown(() => setRuntime(runtime: prev));

  test('an empty session must not be cached while the vault is locked: the login state is readable after unlock (core regression)', () {
    final fake = _FakeSessionStore()..locked = true;
    setRuntime(runtime: ApisRuntime(sessionStore: fake));

    // 启动阶段（库锁定）读到空 —— 不得固化
    expect(debugLoadNeteaseSession(), isEmpty);

    // 用户解锁：库里出现会话
    fake.data['netease'] = {'MUSIC_U': 'logged-in-cookie'};
    fake.locked = false;

    expect(
      debugLoadNeteaseSession(),
      containsPair('MUSIC_U', 'logged-in-cookie'),
      reason: 'an empty result cached during the lock -> unreadable after unlock (the bug reproduced here)',
    );
  });

  test('the unlock entry point invalidates the cache explicitly (double safety)', () {
    final fake = _FakeSessionStore()..locked = false;
    setRuntime(runtime: ApisRuntime(sessionStore: fake));

    fake.data['netease'] = {'MUSIC_U': 'a'};
    expect(debugLoadNeteaseSession(), containsPair('MUSIC_U', 'a'));

    fake.data['netease'] = {'MUSIC_U': 'b'}; // 重新登录 / 会话轮换
    expect(
      debugLoadNeteaseSession(),
      containsPair('MUSIC_U', 'a'),
      reason: 'normal cache semantics: the old value is still read before invalidation',
    );

    invalidateNeteaseSessionCache();
    expect(
      debugLoadNeteaseSession(),
      containsPair('MUSIC_U', 'b'),
      reason: 'must re-read after invalidation (the unlock flow relies on this)',
    );
  });
}
