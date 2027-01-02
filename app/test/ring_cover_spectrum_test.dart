// ArchoeraMvsync UI
// Copyright (C) 2026 Archoera && BetaStudio2
// SPDX-License-Identifier: AGPL-3.0-or-later

/// 频谱落点声明式架构与 `ring` 环绕封面回归：
/// - 频谱样式注册表声明 host（ring=cover，其余=band）；
/// - 布局注册表声明 supportsCoverSpectrum（整幅封面=false，其余=true）；
/// - 各封面样式声明 ringOutline（普通方卡 / 黑胶正圆 / 磁带横矩形）；
/// - 默认/Vutron 布局把 cover 宿主频谱挂在封面轮廓上，底栏不再叠小环；
/// - 整幅封面布局不支持封面环绕：ring 样式落点为 none（不环绕、也不退化
///   为底栏小环），而普通 band 样式仍正常渲染在底栏。
library;

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'package:archoera_mvsync/l10n/generated/app_localizations.dart';
import 'package:archoera_mvsync/pages/player/layouts/player_layout.dart';
import 'package:archoera_mvsync/pages/player_page.dart';
import 'package:archoera_mvsync/services/playback/playback_notifier.dart';
import 'package:archoera_mvsync/services/playback/playback_state.dart';
import 'package:archoera_mvsync/stores/app_prefs.dart';
import 'package:archoera_mvsync/stores/lyrics_provider.dart';
import 'package:archoera_mvsync/widgets/player/player_cover.dart';
import 'package:archoera_mvsync/widgets/player/player_cover/styles/cassette_cover_style.dart';
import 'package:archoera_mvsync/widgets/player/player_cover/styles/player_cover_style.dart';
import 'package:archoera_mvsync/widgets/player/player_cover/styles/vinyl_cover_style.dart';
import 'package:archoera_mvsync/widgets/player/spectrum_view.dart';
import 'package:archoera_mvsync/widgets/player/spectrum_view/styles/spectrum_style.dart';
import 'package:archoera_mvsync/widgets/player/spectrum_view/styles/spectrum_style_registry.dart';

class _StubPrefs extends AppPrefsNotifier {
  _StubPrefs(this.data);

  final Map<String, dynamic> data;

  @override
  AppPrefs build() => AppPrefs(initialData: data);
}

class _PlayingPlayback extends PlaybackNotifier {
  static FftFrame _frame() {
    final l = List<double>.generate(128, (i) => (i % 16) / 15);
    return FftFrame(ldata: l, rdata: l);
  }

  @override
  PlaybackState build() => PlaybackState(
    source: 'test-source',
    title: '测试曲目',
    subtitle: '测试歌手',
    duration: const Duration(minutes: 4),
    playing: true,
    fft: _frame(),
  );
}

Map<String, dynamic> _ringPrefs({
  String layout = 'default',
  String coverStyle = 'normal',
}) => <String, dynamic>{
  'player.enableSpectrum': true,
  'player.spectrumStyle': 'ring',
  'player.coverLayout': layout,
  'player.coverStyle': coverStyle,
};

Future<ProviderContainer> _pumpPage(
  WidgetTester tester, {
  required Map<String, dynamic> prefs,
  Size size = const Size(1200, 720),
}) async {
  tester.view.devicePixelRatio = 1;
  tester.view.physicalSize = size;
  addTearDown(tester.view.resetDevicePixelRatio);
  addTearDown(tester.view.resetPhysicalSize);
  final container = ProviderContainer(
    overrides: [
      appPrefsProvider.overrideWith(() => _StubPrefs(prefs)),
      playbackProvider.overrideWith(_PlayingPlayback.new),
      currentLyricsProvider.overrideWith((ref) => const AsyncData([])),
    ],
  );
  addTearDown(container.dispose);
  await tester.pumpWidget(
    UncontrolledProviderScope(
      container: container,
      child: MaterialApp(
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        home: const PlayerPage(),
      ),
    ),
  );
  for (var i = 0; i < 8; i++) {
    await tester.pump(const Duration(milliseconds: 120));
  }
  expect(tester.takeException(), isNull);
  return container;
}

void main() {
  test('registry declares: spectrum host and layout artwork-wrapping capability', () {
    expect(spectrumStyleRendererFor('ring').host, SpectrumHost.cover);
    for (final id in ['bars', 'legacy', 'wave', 'waveUp', 'mirrorBars']) {
      expect(spectrumStyleRendererFor(id).host, SpectrumHost.band, reason: id);
    }
    expect(playerLayoutFor('default').supportsCoverSpectrum, isTrue);
    expect(playerLayoutFor('vutron').supportsCoverSpectrum, isTrue);
    expect(playerLayoutFor('fullscreen').supportsCoverSpectrum, isFalse);
  });

  test('ring outline per cover style: square card / vinyl circle / cassette rectangle', () {
    const normal = NormalPlayerCoverStyle();
    final normalOutline = normal.ringOutline(100);
    expect(normalOutline.size, const Size(100, 100));
    expect(normalOutline.cornerRadius, 24);

    const vinyl = VinylPlayerCoverStyle();
    final vinylOutline = vinyl.ringOutline(100);
    expect(vinylOutline.size, const Size(108, 108));
    expect(vinylOutline.cornerRadius, 54);

    const cassette = CassettePlayerCoverStyle();
    final cassetteOutline = cassette.ringOutline(100);
    expect(cassetteOutline.size.width, closeTo(126, 0.001));
    expect(cassetteOutline.size.height, closeTo(126 / 1.58, 0.001));
    expect(
      cassetteOutline.size.width,
      greaterThan(cassetteOutline.size.height),
    );
    expect(cassetteOutline.cornerRadius, closeTo(126 * 0.045, 0.001));
  });

  testWidgets('default layout: ring wraps the artwork and the bottom bar no longer stacks a small ring', (tester) async {
    await _pumpPage(tester, prefs: _ringPrefs());
    expect(find.byType(CoverRingSpectrum), findsOneWidget);
    final views = find.byType(SpectrumView);
    expect(views, findsOneWidget);
    final view = tester.widget<SpectrumView>(views);
    expect(view.style, SpectrumStyle.ring);
    final geometry = view.ringGeometry;
    expect(geometry, isNotNull);
    final cover = tester.getRect(find.byType(PlayerCoverBlock));
    final ring = tester.getRect(views);
    // 环画布与封面格同宽，位于封面上半部而非页面底部中心。
    expect(ring.width, closeTo(cover.width, 1));
    expect(ring.width, greaterThan(180));
    expect(ring.center.dy, lessThan(cover.center.dy));
    expect(geometry!.outline.width, closeTo(geometry.outline.height, 0.001));
  });

  testWidgets('default layout: the vinyl/cassette ring outline follows the cover style', (tester) async {
    await _pumpPage(tester, prefs: _ringPrefs(coverStyle: 'vinyl'));
    final vinylGeometry = tester
        .widget<SpectrumView>(find.byType(SpectrumView))
        .ringGeometry!;
    expect(
      vinylGeometry.outline.width,
      closeTo(vinylGeometry.outline.height, 0.001),
    );
    expect(
      vinylGeometry.cornerRadius,
      closeTo(vinylGeometry.outline.width / 2, 0.001),
    );

    await tester.pumpWidget(const SizedBox.shrink());
    await _pumpPage(tester, prefs: _ringPrefs(coverStyle: 'cassette'));
    final cassetteGeometry = tester
        .widget<SpectrumView>(find.byType(SpectrumView))
        .ringGeometry!;
    expect(
      cassetteGeometry.outline.width,
      greaterThan(cassetteGeometry.outline.height),
    );
  });

  testWidgets('portrait default layout: ring wraps the artwork without overflow', (tester) async {
    await _pumpPage(tester, prefs: _ringPrefs(), size: const Size(640, 960));
    expect(find.byType(CoverRingSpectrum), findsOneWidget);
    expect(find.byType(SpectrumView), findsOneWidget);
    final geometry = tester
        .widget<SpectrumView>(find.byType(SpectrumView))
        .ringGeometry;
    expect(geometry, isNotNull);
  });

  testWidgets('Vutron layout: ring wraps the left column artwork, the bottom spectrum layer is not rendered', (tester) async {
    await _pumpPage(tester, prefs: _ringPrefs(layout: 'vutron'));
    expect(find.byType(CoverRingSpectrum), findsOneWidget);
    final views = find.byType(SpectrumView);
    expect(views, findsOneWidget);
    final view = tester.widget<SpectrumView>(views);
    expect(view.ringGeometry, isNotNull);
    expect(
      view.ringGeometry!.outline.width,
      closeTo(view.ringGeometry!.outline.height, 0.001),
    );
    final ringRect = tester.getRect(views);
    expect(ringRect.top, lessThan(720 * 0.7));
    expect(ringRect.width, greaterThan(150));
  });

  testWidgets('full artwork layout: does not host the artwork-wrapping spectrum (landscape)', (tester) async {
    await _pumpPage(tester, prefs: _ringPrefs(layout: 'fullscreen'));
    expect(find.byType(CoverRingSpectrum), findsNothing);
    expect(find.byType(PlayerFullscreenCover), findsOneWidget);
    // ring 声明 host=cover，而整幅封面布局不支持封面环绕 → 落点 none：
    // 既不环绕海报面板，也不退化回底栏中心小环。
    expect(find.byType(SpectrumView), findsNothing);
  });

  testWidgets('full artwork layout: does not host the artwork-wrapping spectrum (portrait)', (tester) async {
    await _pumpPage(
      tester,
      prefs: _ringPrefs(layout: 'fullscreen'),
      size: const Size(640, 960),
    );
    expect(find.byType(CoverRingSpectrum), findsNothing);
    expect(find.byType(PlayerFullscreenCover), findsOneWidget);
    expect(find.byType(SpectrumView), findsNothing);
  });

  testWidgets('full artwork layout: a plain band host still lands in the bottom bar', (tester) async {
    await _pumpPage(
      tester,
      prefs: <String, dynamic>{
        ..._ringPrefs(layout: 'fullscreen'),
        'player.spectrumStyle': 'bars',
      },
    );
    expect(find.byType(CoverRingSpectrum), findsNothing);
    final views = find.byType(SpectrumView);
    expect(views, findsOneWidget);
    expect(tester.widget<SpectrumView>(views).ringGeometry, isNull);
  });

  testWidgets('artwork returns to a ring-free layout when ring is off (spectrum master switch off)', (tester) async {
    await _pumpPage(
      tester,
      prefs: <String, dynamic>{..._ringPrefs(), 'player.enableSpectrum': false},
    );
    expect(find.byType(CoverRingSpectrum), findsNothing);
    // 落点 none：不挂封面环，也不渲染底栏频谱（仅保留同高占位）。
    expect(find.byType(SpectrumView), findsNothing);
  });
}
