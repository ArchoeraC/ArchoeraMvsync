// ArchoeraMvsync UI
// Copyright (C) 2026 Archoera && BetaStudio2
// SPDX-License-Identifier: AGPL-3.0-or-later

/// 频谱渲染冒烟测试：三种样式在有 FFT 数据下均无异常。
///
/// 覆盖 P3：条形改单 Path 批量提交、横向渐隐由画笔 shader 承担（去掉
/// widget 侧 ShaderMask 离屏层）。
library;

import 'package:material_ui/material_ui.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:archoera_mvsync/services/playback/playback_notifier.dart';
import 'package:archoera_mvsync/services/playback/playback_state.dart';
import 'package:archoera_mvsync/stores/app_prefs.dart';
import 'package:archoera_mvsync/widgets/player/spectrum_view.dart';

/// 不读/写磁盘的偏好（测试用）。
class _NoSideEffectsPrefsNotifier extends AppPrefsNotifier {
  @override
  AppPrefs build() => AppPrefs();
}

/// 固定播放态（不启动引擎）。
class _FakePlayback extends PlaybackNotifier {
  _FakePlayback(this._s);
  final PlaybackState _s;
  @override
  PlaybackState build() => _s;
}

/// 可变播放态（用于验证「暂停即停表」）。
class _MutablePlayback extends PlaybackNotifier {
  _MutablePlayback(this._s);
  final PlaybackState _s;
  @override
  PlaybackState build() => _s;
  void set(PlaybackState s) => state = s;
}

FftFrame _frame() {
  final l = List<double>.generate(128, (i) => (i % 16) / 16);
  return FftFrame(ldata: l, rdata: l);
}

FftFrame _frameWithPeak() {
  final l = List<double>.generate(128, (i) => (i % 16) / 16);
  final p = List<double>.generate(128, (i) => ((i % 16) + 1) / 17);
  return FftFrame(ldata: l, rdata: l, lpeak: p, rpeak: p);
}

/// 峰值保持线偏好打开（验证描线路径不抛异常）。
class _PeakHoldPrefsNotifier extends AppPrefsNotifier {
  @override
  AppPrefs build() => AppPrefs().copyWithSpectrumPeakHold(true);
}

Widget _wrap(SpectrumStyle style) => ProviderScope(
  overrides: [
    appPrefsProvider.overrideWith(_NoSideEffectsPrefsNotifier.new),
    playbackProvider.overrideWith(
      () => _FakePlayback(PlaybackState(playing: true, fft: _frame())),
    ),
  ],
  child: MaterialApp(
    home: Scaffold(
      body: Center(
        child: SizedBox(
          width: 600,
          height: 90,
          child: SpectrumView(height: 80, style: style, enabled: true),
        ),
      ),
    ),
  ),
);

void main() {
  for (final style in SpectrumStyle.values) {
    testWidgets('spectrum style $style renders without throwing', (tester) async {
      await tester.pumpWidget(_wrap(style));
      for (var i = 0; i < 12; i++) {
        await tester.pump(const Duration(milliseconds: 16));
      }
      expect(tester.takeException(), isNull);
      expect(find.byType(SpectrumView), findsOneWidget);
      // P3：横向渐隐已并入画笔，不再有 ShaderMask 离屏层。
      expect(find.byType(ShaderMask), findsNothing);
    });
  }

  testWidgets('peak hold line: not drawn by default, drawing does not throw when enabled', (tester) async {
    for (final prefs in <AppPrefsNotifier Function()>[
      _NoSideEffectsPrefsNotifier.new,
      _PeakHoldPrefsNotifier.new,
    ]) {
      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            appPrefsProvider.overrideWith(prefs),
            playbackProvider.overrideWith(
              () => _FakePlayback(
                PlaybackState(playing: true, fft: _frameWithPeak()),
              ),
            ),
          ],
          child: MaterialApp(
            home: Scaffold(
              body: Center(
                child: SizedBox(
                  width: 600,
                  height: 90,
                  child: SpectrumView(height: 80, enabled: true),
                ),
              ),
            ),
          ),
        ),
      );
      for (var i = 0; i < 12; i++) {
        await tester.pump(const Duration(milliseconds: 16));
      }
      expect(tester.takeException(), isNull);
    }
  });

  testWidgets('legacy style: band resample + peak hold line + reverse render does not throw', (tester) async {
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          appPrefsProvider.overrideWith(_PeakHoldPrefsNotifier.new),
          playbackProvider.overrideWith(
            () => _FakePlayback(
              PlaybackState(playing: true, fft: _frameWithPeak()),
            ),
          ),
        ],
        child: MaterialApp(
          home: Scaffold(
            body: Center(
              child: SizedBox(
                width: 600,
                height: 90,
                child: SpectrumView(
                  height: 80,
                  style: SpectrumStyle.legacy,
                  reverse: true,
                  enabled: true,
                ),
              ),
            ),
          ),
        ),
      ),
    );
    for (var i = 0; i < 12; i++) {
      await tester.pump(const Duration(milliseconds: 16));
    }
    expect(tester.takeException(), isNull);
  });

  testWidgets('the spectrum stops with playback (no further frames)', (tester) async {
    final fake = _MutablePlayback(PlaybackState(playing: true, fft: _frame()));
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          appPrefsProvider.overrideWith(_NoSideEffectsPrefsNotifier.new),
          playbackProvider.overrideWith(() => fake),
        ],
        child: MaterialApp(
          home: Scaffold(
            body: Center(
              child: SizedBox(
                width: 600,
                height: 90,
                child: SpectrumView(height: 80, enabled: true),
              ),
            ),
          ),
        ),
      ),
    );
    await tester.pump(const Duration(milliseconds: 16));
    expect(tester.hasRunningAnimations, isTrue, reason: 'keeps ticking during playback');

    fake.set(PlaybackState(playing: false, fft: _frame()));
    // 越过 AnimatedOpacity 的 300ms 过渡后应无任何常驻动画。
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));
    expect(tester.hasRunningAnimations, isFalse, reason: 'the timer stops after pause');
  });
}
