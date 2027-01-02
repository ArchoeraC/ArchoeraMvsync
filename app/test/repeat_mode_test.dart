// ArchoeraMvsync UI
// Copyright (C) 2026 Archoera && BetaStudio2
// SPDX-License-Identifier: AGPL-3.0-or-later

/// 播放模式回归测试：新增的「顺序播放」（'off'，队列到尾自动暂停）、三态轮换、
/// 以及会话快照对播放模式的校验回落。
library;

import 'dart:math' as math;

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:archoera_mvsync/l10n/generated/app_localizations.dart';
import 'package:archoera_mvsync/services/netease/track.dart';
import 'package:archoera_mvsync/services/playback/playback_notifier.dart';
import 'package:archoera_mvsync/services/playback/playback_session.dart';
import 'package:archoera_mvsync/services/playback/playback_state.dart';
import 'package:archoera_mvsync/services/playback/shuffle_bag.dart';

/// 无引擎的假控制器：只验证播放模式状态机。
class _FakePlaybackNotifier extends PlaybackNotifier {
  _FakePlaybackNotifier([this.initial = const PlaybackState()]);

  final PlaybackState initial;

  @override
  PlaybackState build() => initial;
}

({ProviderContainer container, _FakePlaybackNotifier playback}) _setupPlayback([
  PlaybackState? initial,
]) {
  final fake = _FakePlaybackNotifier(initial ?? const PlaybackState());
  final c = ProviderContainer(
    overrides: [playbackProvider.overrideWith(() => fake)],
  );
  addTearDown(c.dispose);
  c.read(playbackProvider); // 初始化 notifier
  return (container: c, playback: fake);
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('playback mode constants', () {
    test('three states: sequential / list loop / single loop, each with its own label text', () {
      expect(repeatModeCycle, ['off', 'list', 'one']);
      for (final mode in repeatModeCycle) {
        expect(repeatModeLabels[mode], isNotNull, reason: '$mode is missing its label text');
      }
      expect(repeatModeLabels['off'], '顺序播放');
    });

    test('isSequentialQueueEnd: true only in sequential playback at the queue end', () {
      expect(isSequentialQueueEnd('off', 4, 5), isTrue);
      expect(isSequentialQueueEnd('off', 0, 1), isTrue);
      expect(isSequentialQueueEnd('off', 3, 5), isFalse, reason: 'not yet at the queue end');
      expect(isSequentialQueueEnd('list', 4, 5), isFalse, reason: 'list loop wraps around');
      expect(isSequentialQueueEnd('one', 4, 5), isFalse, reason: 'single track loop');
      expect(isSequentialQueueEnd('off', 0, 0), isFalse, reason: 'empty queue');
    });
  });

  group('cycleRepeatMode / setRepeatMode', () {
    test('list loop by default, cycling list -> single -> sequential -> list', () {
      final s = _setupPlayback();
      final pb = s.playback;
      expect(pb.state.repeatMode, 'list');
      pb.cycleRepeatMode();
      expect(pb.state.repeatMode, 'one');
      pb.cycleRepeatMode();
      expect(pb.state.repeatMode, 'off');
      pb.cycleRepeatMode();
      expect(pb.state.repeatMode, 'list');
    });

    test('setRepeatMode accepts three states and rejects unknown values', () {
      final s = _setupPlayback();
      final pb = s.playback;
      pb.setRepeatMode('off');
      expect(pb.state.repeatMode, 'off');
      pb.setRepeatMode('bogus');
      expect(pb.state.repeatMode, 'off', reason: 'illegal modes are ignored');
    });
  });

  group('shuffle playback', () {
    List<Track> tracks(int n) => [
      for (var i = 0; i < n; i++)
        Track(id: '$i', title: 'T$i', source: 'local'),
    ];

    test('the upcoming bag has no repeats in one round and is empty afterwards', () {
      final bag = ShuffleBag(math.Random(7))..reset(['a', 'b', 'c', 'd']);
      final seen = <String>{};
      while (!bag.isEmpty) {
        final key = bag.take();
        expect(key, isNotNull);
        expect(seen.add(key!), isTrue, reason: '$key is not drawn twice in one round');
      }
      expect(seen, {'a', 'b', 'c', 'd'});
      expect(bag.take(), isNull, reason: 'an empty bag returns null');
    });

    test('enabling shuffle keeps the queue order; next jumps randomly across the queue without repeats in one round', () {
      final queue = tracks(6);
      final s = _setupPlayback(PlaybackState(queue: queue, queueIndex: 2));
      final pb = s.playback;

      pb.setShuffle(true);
      expect(pb.state.shuffle, isTrue);
      expect(pb.state.queue, queue, reason: 'queue track positions must stay as they are');
      expect(pb.state.queueIndex, 2, reason: 'enabling shuffle does not change the current track');

      final seen = <int>{2};
      for (var i = 0; i < queue.length - 1; i++) {
        pb.debugAdvanceNext();
        expect(pb.state.queue, queue, reason: 'random skips must not reorder the queue');
        final idx = pb.state.queueIndex;
        expect(idx, inInclusiveRange(0, queue.length - 1));
        expect(seen.add(idx), isTrue, reason: 'the same position is not played twice in one round');
      }
      expect(seen.length, queue.length, reason: 'one round covers the whole queue');

      // 第二轮重新装填：仍不重排队列，且不立即重复当前曲。
      final before = pb.state.queueIndex;
      pb.debugAdvanceNext();
      expect(pb.state.queue, queue);
      expect(pb.state.queueIndex, isNot(before));

      final current = pb.state.queueIndex;
      pb.setShuffle(false);
      expect(pb.state.queue, queue, reason: 'turning shuffle off must not change the queue order');
      expect(pb.state.queueIndex, current);
    });
  });

  group('session snapshot validates the playback mode', () {
    test('keeps the three valid states', () {
      for (final mode in repeatModeCycle) {
        final snap = PlaybackSnapshot.fromJson({'repeatMode': mode});
        expect(snap.repeatMode, mode);
      }
    });

    test('missing/unknown always falls back to list', () {
      expect(PlaybackSnapshot.fromJson(const {}).repeatMode, 'list');
      expect(
        PlaybackSnapshot.fromJson({'repeatMode': 'bogus'}).repeatMode,
        'list',
      );
    });
  });

  group('the finished hint text', () {
    test('every locale has a non-empty queueFinished', () {
      for (final locale in AppLocalizations.supportedLocales) {
        final l = lookupAppLocalizations(locale);
        expect(
          l.queueFinished.trim(),
          isNotEmpty,
          reason: '$locale is missing queueFinished',
        );
      }
    });
  });
}
