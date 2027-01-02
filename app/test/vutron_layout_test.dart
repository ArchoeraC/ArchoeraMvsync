// ArchoeraMvsync UI
// Copyright (C) 2026 Archoera && BetaStudio2
// SPDX-License-Identifier: AGPL-3.0-or-later

/// Vutron 经典布局冒烟测试：
/// - 左栏封面/信息/进度/控制/音量与右栏歌词能在 1200×720 内正常排版；
/// - 歌词复用共享配色：已唱/未唱颜色来自偏好；
/// - legacy 引擎左对齐（含译文对齐），AMLL 引擎按偏好接入。
library;

import 'package:flutter/gestures.dart' show PointerDeviceKind;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'package:archoera_mvsync/l10n/generated/app_localizations.dart';
import 'package:archoera_mvsync/pages/player/layouts/player_layout.dart';
import 'package:archoera_mvsync/pages/player/layouts/vutron_layout.dart';
import 'package:archoera_mvsync/services/lyrics/lyric_line.dart';
import 'package:archoera_mvsync/services/playback/playback_notifier.dart';
import 'package:archoera_mvsync/services/playback/playback_state.dart';
import 'package:archoera_mvsync/stores/app_prefs.dart';
import 'package:archoera_mvsync/stores/lyrics_provider.dart';
import 'package:archoera_mvsync/widgets/player/lyrics_edge_fade.dart';
import 'package:archoera_mvsync/widgets/player/lyrics_legacy.dart';
import 'package:archoera_mvsync/widgets/player/lyrics_amll/lyrics_physics_wall.dart';
import 'package:archoera_mvsync/widgets/player/lyrics_wall/lyrics_wall.dart';
import 'package:archoera_mvsync/widgets/player/playback_progress_slider.dart';
import 'package:archoera_mvsync/widgets/player/playback_slider.dart';
import 'package:archoera_mvsync/widgets/player/player_lyrics_block.dart';
import 'package:archoera_mvsync/widgets/player/player_shared_elements.dart';
import 'package:archoera_mvsync/widgets/player/play_pause_button.dart';
import 'package:archoera_mvsync/widgets/player/spectrum_view.dart';

class _StubPrefs extends AppPrefsNotifier {
  _StubPrefs([this.data = const <String, dynamic>{}]);

  final Map<String, dynamic> data;

  @override
  AppPrefs build() => AppPrefs(initialData: data);
}

class _StubPlayback extends PlaybackNotifier {
  @override
  PlaybackState build() => const PlaybackState(
    source: 'test-source',
    title: '测试曲目',
    subtitle: '测试歌手',
    duration: Duration(minutes: 4),
  );
}

final List<LyricGroup> _groups = <LyricGroup>[
  LyricGroup(
    original: const LyricLine(timeMs: 0, text: '第一行歌词'),
    translation: '第一行翻译',
  ),
  LyricGroup(original: const LyricLine(timeMs: 2000, text: '第二行歌词')),
  LyricGroup(original: const LyricLine(timeMs: 4000, text: '第三行歌词')),
];

const int _played = 0xFFFF0000;
const int _unplayed = 0xFF00FF00;

Map<String, dynamic> _prefsData(String engine) => <String, dynamic>{
  // 验证 Vutron 预设复用统一取色逻辑：采用用户配置的已唱/未唱颜色。
  lyricEngineKey: engine,
  lyricPlayedColorKey: _played,
  lyricUnplayedColorKey: _unplayed,
  lyricFollowAccentKey: false,
  followCoverColorKey: false,
};

PlayerLayoutContext _ctx({
  required bool showLyrics,
  required AnimationController pulse,
  bool autoCenterCover = true,
  Size size = const Size(1200, 720),
}) => PlayerLayoutContext(
  current: null,
  coverKey: 'local:test',
  title: '测试曲目',
  subtitle: '测试歌手',
  playing: false,
  hasContent: true,
  hasLyrics: true,
  showLyrics: showLyrics,
  contentMounted: true,
  transitionStyle: 'scale',
  coverLyricRatio: 0.45,
  autoCenterCover: autoCenterCover,
  slideNext: true,
  coverPulse: pulse,
  beatStrength: 1,
  pageWidth: size.width,
  pageHeight: size.height,
  fullscreenCoverWidth: 0,
  chromeOpacity: 1,
  buffering: false,
  hasSource: true,
  onDragChanged: (_) {},
  onSeekEnd: (_) {},
  l10n: lookupAppLocalizations(const Locale('zh')),
  onSeekLyric: null,
  dragMs: null,
  sharedKeys: PlayerSharedElementKeys('test'),
);

Future<void> _pumpVutron(
  WidgetTester tester, {
  required Map<String, dynamic> prefs,
  bool showLyrics = true,
  bool autoCenterCover = true,
  ValueNotifier<bool>? showLyricsListenable,
  Size size = const Size(1200, 720),
}) async {
  final pulse = AnimationController(
    vsync: const TestVSync(),
    duration: const Duration(milliseconds: 100),
  );
  addTearDown(pulse.dispose);
  final ctx = _ctx(
    showLyrics: showLyrics,
    pulse: pulse,
    autoCenterCover: autoCenterCover,
    size: size,
  );
  final body = showLyricsListenable == null
      ? Builder(
          builder: (context) =>
              const VutronPlayerLayout().buildBody(context, ctx),
        )
      : ValueListenableBuilder<bool>(
          valueListenable: showLyricsListenable,
          builder: (context, value, _) => const VutronPlayerLayout().buildBody(
            context,
            _ctx(
              showLyrics: value,
              pulse: pulse,
              autoCenterCover: autoCenterCover,
              size: size,
            ),
          ),
        );
  await tester.pumpWidget(
    ProviderScope(
      key: UniqueKey(),
      overrides: [
        appPrefsProvider.overrideWith(() => _StubPrefs(prefs)),
        playbackProvider.overrideWith(_StubPlayback.new),
        currentLyricsProvider.overrideWith((ref) => AsyncData(_groups)),
      ],
      child: MaterialApp(
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        home: Scaffold(
          body: SizedBox(width: size.width, height: size.height, child: body),
        ),
      ),
    ),
  );
  await tester.pump();
  await tester.pump(const Duration(milliseconds: 120));
  expect(tester.takeException(), isNull);
}

void main() {
  testWidgets('legacy engine: left column controls + left aligned lyrics + shared palette', (tester) async {
    await _pumpVutron(tester, prefs: _prefsData('legacy'));
    expect(find.byType(PlaybackProgressSlider), findsOneWidget);
    expect(find.byType(LyricsLegacy), findsOneWidget);

    final view = tester.widget<LyricsLegacy>(find.byType(LyricsLegacy));
    expect(view.playedColor, const Color(_played));
    expect(view.unplayedColor, const Color(_unplayed));
    expect(view.textAlign, TextAlign.left);
    expect(view.inactiveScale, 0.95);
    // 默认逐行渐隐（零离屏层）：legacy 也由列表自身乘行透明度，不再套 ShaderMask。
    expect(view.fadeEdges, isTrue);
    expect(find.byType(LyricsEdgeFade), findsNothing);
    expect(view.currentFontSize, view.fontSize);

    // 播放键：暂停态插槽随形状收成方形宽（两侧控件跟随收紧）。
    final scheme = Theme.of(tester.element(find.byType(Scaffold))).colorScheme;
    final playButton = tester.widget<PlayPauseButton>(
      find.byType(PlayPauseButton),
    );
    expect(playButton.playing, isFalse);
    final slot = tester.getSize(find.byType(PlayPauseButton));
    expect(
      slot.width,
      closeTo(slot.height, 0.001),
      reason: 'the paused slot equals the square width (no longer an ellipse placeholder)',
    );
    final pillFinder = find.descendant(
      of: find.byType(PlayPauseButton),
      matching: find.byType(Container),
    );
    final body = tester.getSize(pillFinder.first);
    expect(body.width, closeTo(body.height, 0.001), reason: 'the paused state is a 1:1 square');
    expect(
      ((tester.widget<Container>(pillFinder.first).decoration! as BoxDecoration)
                  .borderRadius!
              as BorderRadius)
          .topLeft
          .x,
      closeTo(body.height * PlayPauseButton.radiusFactor, 0.001),
      reason: 'the paused state is a rounded square (not a circle or half circle)',
    );
    final fill =
        (tester.widget<Container>(pillFinder.first).decoration!
                as BoxDecoration)
            .color;
    expect(fill, scheme.primary);

    // 译文单行 textAlign 之外，行内 Column 的交叉轴也要左对齐。
    // 取**最近一层** Column（ancestor 按由近及远排列）：布局外层（如 vutron
    // 底部的频谱容器）也可能引入 Column，用 .last 会误取到外层容器。
    final translation = tester.widget<Text>(find.text('第一行翻译'));
    expect(translation.textAlign, TextAlign.left);
    final lineColumn = tester.widget<Column>(
      find
          .ancestor(of: find.text('第一行翻译'), matching: find.byType(Column))
          .first,
    );
    expect(lineColumn.crossAxisAlignment, CrossAxisAlignment.start);
  });

  testWidgets('AMLL engine: mounts the physics lyrics wall per prefs and shares the palette', (tester) async {
    await _pumpVutron(tester, prefs: _prefsData('amll'));
    final wall = tester.widget<AmllPhysicsWall>(find.byType(AmllPhysicsWall));
    expect(wall.playedColor, const Color(_played));
    expect(wall.unplayedColor, const Color(_unplayed));
    // 注册表声明的左对齐同样作用于 AMLL 物理墙。
    expect(wall.textAlign, TextAlign.left);
    // 上下渐隐默认走逐行 alpha（零离屏层）→ 墙体自身承担，不再套 ShaderMask。
    expect(wall.edgeFade, isTrue);
    expect(find.byType(LyricsEdgeFade), findsNothing);
    expect(find.byType(LyricsLegacy), findsNothing);
  });

  testWidgets('lyrics wall engine: mounts the four-layer rewrite wall and shares the palette', (tester) async {
    await _pumpVutron(tester, prefs: _prefsData('wall'));
    final wall = tester.widget<LyricsWall>(find.byType(LyricsWall));
    expect(wall.playedColor, const Color(_played));
    expect(wall.unplayedColor, const Color(_unplayed));
    expect(wall.textAlign, TextAlign.left);
    expect(wall.edgeFade, isTrue);
    expect(find.byType(AmllPhysicsWall), findsNothing);
    expect(find.byType(LyricsLegacy), findsNothing);
    expect(find.byType(LyricsEdgeFade), findsNothing);
  });

  testWidgets('lyrics off: the classic layout keeps only the centered artwork / controls', (tester) async {
    await _pumpVutron(tester, prefs: _prefsData('legacy'), showLyrics: false);
    expect(find.byType(LyricsLegacy), findsNothing);
    expect(find.byType(AmllPhysicsWall), findsNothing);
    expect(find.byType(PlaybackProgressSlider), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('toggling lyrics: the left column shifts to center and the lyrics slot slides out instead of being replaced', (tester) async {
    await tester.binding.setSurfaceSize(const Size(1200, 720));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    final showLyrics = ValueNotifier(true);
    addTearDown(showLyrics.dispose);
    await _pumpVutron(
      tester,
      prefs: _prefsData('legacy'),
      showLyricsListenable: showLyrics,
    );
    final before = tester.getCenter(find.byType(PlayPauseButton)).dx;
    expect(before, lessThan(400), reason: 'the left column sits in the left half when lyrics are shown');

    showLyrics.value = false;
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 180));
    final mid = tester.getCenter(find.byType(PlayPauseButton)).dx;
    expect(mid, greaterThan(before + 20), reason: 'the left column is mid-translation');
    expect(mid, lessThan(580), reason: 'does not jump to the page center immediately');
    expect(
      find.byType(PlayerLyricsBlock),
      findsOneWidget,
      reason: 'the lyrics slot is still sliding out and must not be replaced',
    );

    await tester.pump(const Duration(milliseconds: 800));
    final after = tester.getCenter(find.byType(PlayPauseButton)).dx;
    expect(after, greaterThan(mid + 20));
    expect(after, closeTo(600, 24), reason: 'ends at the page center');
    expect(find.byType(PlayerLyricsBlock), findsNothing);
  });

  testWidgets('bottom spectrum: 90 px at the bottom, overlaid outside the layout', (tester) async {
    // 关闭频谱时的控件位置作为基线。
    await _pumpVutron(
      tester,
      prefs: {..._prefsData('legacy'), enableSpectrumKey: false},
    );
    final yWithout = tester.getCenter(find.byType(PlayPauseButton)).dy;

    await _pumpVutron(
      tester,
      prefs: {..._prefsData('legacy'), enableSpectrumKey: true},
    );
    expect(find.byType(SpectrumView), findsOneWidget);
    final spectrum = tester.getRect(find.byType(SpectrumView));
    final page = tester.getRect(find.byType(Scaffold));
    // 与共享底栏同高，并贴住页面底边（不再被压缩/悬空）。
    expect(spectrum.height, 90);
    expect(spectrum.bottom, closeTo(page.bottom, 0.5));
    // 叠加层不占布局：左栏垂直位置与关闭频谱时一致。
    final yWith = tester.getCenter(find.byType(PlayPauseButton)).dy;
    expect(yWith, closeTo(yWithout, 0.5));
    expect(tester.takeException(), isNull);
  });

  testWidgets('bottom thin spectrum: zero height when off (not rendered, no layout space)', (tester) async {
    await _pumpVutron(
      tester,
      prefs: {..._prefsData('legacy'), enableSpectrumKey: false},
    );
    expect(find.byType(SpectrumView), findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets('portrait page: artwork / info on top, lyrics centered, controls fixed at the bottom', (tester) async {
    await tester.binding.setSurfaceSize(const Size(640, 960));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    await _pumpVutron(
      tester,
      prefs: _prefsData('legacy'),
      size: const Size(640, 960),
    );
    expect(find.byType(PlaybackProgressSlider), findsOneWidget);
    expect(find.byType(LyricsLegacy), findsOneWidget);
    final above = tester.getRect(find.byType(LyricsLegacy));
    final play = tester.getRect(find.byType(PlayPauseButton));
    // 控制区在歌词下方（竖向布局把经典控制组钉到底部）。
    expect(above.bottom, lessThanOrEqualTo(play.top));
    expect(play.center.dy, greaterThan(600));
    final view = tester.widget<LyricsLegacy>(find.byType(LyricsLegacy));
    expect(view.textAlign, TextAlign.left);
  });

  testWidgets('portrait page with lyrics off: the artwork / controls stay centered and nothing is lost', (tester) async {
    await tester.binding.setSurfaceSize(const Size(640, 960));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    await _pumpVutron(
      tester,
      prefs: _prefsData('legacy'),
      showLyrics: false,
      size: const Size(640, 960),
    );
    expect(find.byType(LyricsLegacy), findsNothing);
    expect(find.byType(PlaybackProgressSlider), findsOneWidget);
    expect(find.byType(PlayPauseButton), findsOneWidget);
  });

  testWidgets('progress and volume bars: shared slider with aligned left and right edges', (tester) async {
    await _pumpVutron(tester, prefs: _prefsData('legacy'));
    final sliders = find.byType(PlaybackSlider);
    expect(sliders, findsNWidgets(2), reason: 'both the progress and volume bars use PlaybackSlider');

    final progress = tester.getRect(sliders.at(0));
    final volume = tester.getRect(sliders.at(1));
    // 同一列里两条轨道必须共用栅格（PlayerSliderRow），左右边缘不漂移。
    expect(volume.left, closeTo(progress.left, 0.5));
    expect(volume.right, closeTo(progress.right, 0.5));

    // 进度条与音量条声明同一轨道粗细（4px）；不再常显高亮圆点。
    expect(tester.widget<PlaybackSlider>(sliders.at(0)).trackHeight, 4);
    expect(tester.widget<PlaybackSlider>(sliders.at(1)).trackHeight, 4);
    // 纯条声明：静止、悬停、拖动都不画圆点。
    expect(tester.widget<PlaybackSlider>(sliders.at(0)).showThumb, isFalse);
    expect(tester.widget<PlaybackSlider>(sliders.at(1)).showThumb, isFalse);

    // 音量条不是进度：不显示时间/歌词气泡，也不参与愚人节反向映射。
    final volumeSlider = tester.widget<PlaybackSlider>(sliders.at(1));
    expect(volumeSlider.showTooltip, isFalse);
    expect(volumeSlider.allowPrank, isFalse);
    expect(tester.takeException(), isNull);
  });

  testWidgets('hovering the progress bar does not expand the slider thumb (bar only)', (tester) async {
    await _pumpVutron(tester, prefs: _prefsData('legacy'));
    final progress = find.byType(PlaybackProgressSlider);
    final center = tester.getCenter(progress);
    final mouse = await tester.createGesture(kind: PointerDeviceKind.mouse);
    addTearDown(mouse.removePointer);
    await mouse.addPointer(location: center);
    await tester.pump();
    await mouse.moveTo(center);
    await tester.pumpAndSettle();

    // showThumb=false → 不会切换成 Material Slider，自然也没有悬停 thumb。
    expect(find.byType(Slider), findsNothing);
    expect(tester.takeException(), isNull);
  });
}
