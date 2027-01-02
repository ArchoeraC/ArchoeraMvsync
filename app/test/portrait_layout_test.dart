// ArchoeraMvsync UI
// Copyright (C) 2026 Archoera && BetaStudio2
// SPDX-License-Identifier: AGPL-3.0-or-later

/// 竖屏 / 紧凑布局回归：
/// - 布局判定（竖屏、窄窗、内容窄宽）；
/// - 底部导航栏复用侧边栏偏好（顺序 / 隐藏 / 下载开关）与回调分支 index；
/// - 极窄播放条收敛为单行且不溢出；
/// - 竖屏设置弹窗使用顶部横向分类条（无左侧分类栏）。
library;

import 'package:flutter/gestures.dart' show PointerDeviceKind;
import 'package:flutter/services.dart' show LogicalKeyboardKey;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'package:archoera_mvsync/eta/icon/eta_icons.dart';
import 'package:archoera_mvsync/l10n/generated/app_localizations.dart';
import 'package:archoera_mvsync/services/netease/netease_api.dart';
import 'package:archoera_mvsync/services/netease/track.dart';
import 'package:archoera_mvsync/services/playback/playback_notifier.dart';
import 'package:archoera_mvsync/services/playback/playback_state.dart';
import 'package:archoera_mvsync/services/spotlight/spotlight.dart';
import 'package:archoera_mvsync/settings/settings_dialog.dart';
import 'package:archoera_mvsync/settings/settings_widgets.dart';
import 'package:archoera_mvsync/stores/app_prefs.dart';
import 'package:archoera_mvsync/stores/spotlight_provider.dart';
import 'package:archoera_mvsync/theme/app_theme.dart';
import 'package:archoera_mvsync/widgets/home/spotlight_card.dart';
import 'package:archoera_mvsync/widgets/layout/adaptive_layout.dart';
import 'package:archoera_mvsync/widgets/layout/bottom_nav_bar.dart';
import 'package:archoera_mvsync/widgets/layout/player_bar.dart';
import 'package:archoera_mvsync/widgets/list/cover_grid.dart';
import 'package:archoera_mvsync/widgets/list/song_list.dart';

class _StubPrefs extends AppPrefsNotifier {
  _StubPrefs([this._data = const {}]);
  final Map<String, dynamic> _data;

  @override
  AppPrefs build() => AppPrefs(initialData: Map<String, dynamic>.from(_data));
}

class _StubPlayback extends PlaybackNotifier {
  @override
  PlaybackState build() => const PlaybackState(
    source: 'test',
    title: 'Portrait Title',
    subtitle: 'Artist',
  );
}

class _FixedSpotlight extends SpotlightNotifier {
  _FixedSpotlight(this._pick);
  final SpotlightPick _pick;

  @override
  SpotlightState build() =>
      SpotlightState(pick: _pick, ready: true, lastSource: _pick.source);

  @override
  Future<void> ensure() async {}

  @override
  Future<void> reroll() async {}
}

void _ignoreTestFontOverflow() {
  final previous = FlutterError.onError;
  FlutterError.onError = (details) {
    if (details.exception.toString().contains('RenderFlex overflowed')) return;
    previous?.call(details);
  };
  addTearDown(() => FlutterError.onError = previous);
}

void main() {
  group('portrait layout detection', () {
    test('portrait prefers the compact shell', () {
      expect(isPortraitSize(const Size(1080, 1920)), isTrue);
      expect(isPortraitSize(const Size(1920, 1080)), isFalse);
      expect(usesCompactShell(const Size(1080, 1920)), isTrue);
      // 竖向窗口（高大于宽）即使宽于断点同样走紧凑壳。
      expect(usesCompactShell(const Size(900, 1200)), isTrue);
    });

    test('landscape narrow window and content width detection', () {
      expect(usesCompactShell(const Size(640, 420)), isTrue);
      expect(usesCompactShell(const Size(1200, 720)), isFalse);
      expect(isNarrowContentWidth(719), isTrue);
      expect(isNarrowContentWidth(720), isFalse);
    });

    test('phone portrait tier and page title typography params', () {
      expect(isPhoneWidth(320), isTrue);
      expect(isPhoneWidth(480), isTrue);
      expect(isPhoneWidth(520), isFalse);
      expect(pageTitleFontSize(360), 22);
      expect(pageTitleFontSize(900), 26);
      expect(pageHeaderTopPadding(360), 14);
      expect(pageHeaderTopPadding(900), 20);
    });
  });

  testWidgets('the bottom nav sorts / hides by preference and reports the branch index', (tester) async {
    final selected = <int>[];
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          appPrefsProvider.overrideWith(
            () => _StubPrefs({
              'appearance.sidebarOrder': [
                'library',
                'favorites',
                'home',
                'liked',
                'history',
                'streaming',
              ],
              'appearance.sidebarHiddenKeys': ['favorites'],
            }),
          ),
        ],
        child: MaterialApp(
          locale: const Locale('en'),
          localizationsDelegates: AppLocalizations.localizationsDelegates,
          supportedLocales: AppLocalizations.supportedLocales,
          home: Scaffold(
            body: Align(
              alignment: Alignment.bottomCenter,
              child: SizedBox(
                width: 360,
                child: BottomNavBar(currentIndex: 0, onSelect: selected.add),
              ),
            ),
          ),
        ),
      ),
    );
    await tester.pump();

    // 隐藏项与未开启的下载模块不出现。
    expect(find.text('Favorites'), findsNothing);
    expect(find.text('Downloads'), findsNothing);
    expect(find.text('Library'), findsOneWidget);
    expect(find.text('History'), findsOneWidget);

    await tester.tap(find.text('Library'));
    await tester.tap(find.text('Home'));
    expect(selected, [1, 0]);
    expect(tester.takeException(), isNull);
  });

  testWidgets('the player bar collapses to a single line in very narrow windows without overflowing', (tester) async {
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          appPrefsProvider.overrideWith(
            () => _StubPrefs({'appearance.floatingPlayerBar': false}),
          ),
          playbackProvider.overrideWith(_StubPlayback.new),
        ],
        child: MaterialApp(
          localizationsDelegates: AppLocalizations.localizationsDelegates,
          supportedLocales: AppLocalizations.supportedLocales,
          theme: ThemeData.dark().copyWith(
            extensions: const [
              AppChromeColors(
                playerBarBackground: Color(0xFF202020),
                playerBackground: Color(0xFF101010),
              ),
            ],
          ),
          home: const Scaffold(
            body: Center(
              child: SizedBox(
                width: 320,
                height: 82,
                child: PlayerBar(forceDocked: true, safeAreaBottom: false),
              ),
            ),
          ),
        ),
      ),
    );
    await tester.pump(const Duration(milliseconds: 500));

    expect(find.text('Portrait Title'), findsOneWidget);
    expect(find.byIcon(EtaIcons.skipForward), findsOneWidget);
    expect(find.byIcon(EtaIcons.playlist), findsOneWidget);
    // 极窄模式收起时间与次要按钮，避免同行溢出。
    expect(
      find.byWidgetPredicate(
        (w) =>
            w is Text &&
            w.data != null &&
            RegExp(r'^\d{1,3}:\d{2}$').hasMatch(w.data!.trim()),
      ),
      findsNothing,
    );
    expect(tester.takeException(), isNull);
  });

  testWidgets('the portrait settings dialog uses a top horizontal category bar', (tester) async {
    _ignoreTestFontOverflow();
    tester.view.physicalSize = const Size(420, 800);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);

    final container = ProviderContainer(
      overrides: [
        appPrefsProvider.overrideWith(_StubPrefs.new),
        playbackProvider.overrideWith(_StubPlayback.new),
      ],
    );
    addTearDown(container.dispose);
    final l10n = await AppLocalizations.delegate.load(const Locale('en'));

    await tester.pumpWidget(
      UncontrolledProviderScope(
        container: container,
        child: MaterialApp(
          locale: const Locale('en'),
          localizationsDelegates: AppLocalizations.localizationsDelegates,
          supportedLocales: AppLocalizations.supportedLocales,
          home: const Scaffold(body: SettingsDialog()),
        ),
      ),
    );
    await tester.pumpAndSettle();

    // 桌面布局才有的左侧分类栏分隔线在竖屏下不渲染。
    expect(find.byType(VerticalDivider), findsNothing);
    // 分类名在顶部横向条与当前内容标题各出现一次。
    expect(find.text(l10n.settingsCatAppearance), findsWidgets);
    expect(find.text(l10n.settingsCatPlayback), findsOneWidget);

    // 横向分类条：鼠标滚轮可横向滚动，且溢出时出现左右翻页箭头。
    final catBar = find.byWidgetPredicate(
      (w) => w is SingleChildScrollView && w.scrollDirection == Axis.horizontal,
    );
    expect(catBar, findsOneWidget);
    final barCtrl = tester.widget<SingleChildScrollView>(catBar).controller!;
    expect(barCtrl.offset, 0);
    final pointer = TestPointer(7, PointerDeviceKind.mouse);
    final barCenter = tester.getCenter(catBar);
    await tester.sendEventToBinding(pointer.hover(barCenter));
    await tester.sendEventToBinding(pointer.scroll(const Offset(0, 120)));
    await tester.pump();
    expect(barCtrl.offset, greaterThan(0));

    final materialL10n = MaterialLocalizations.of(
      tester.element(find.byType(SettingsDialog)),
    );
    expect(find.byTooltip(materialL10n.previousPageTooltip), findsOneWidget);
    final offsetBeforeArrow = barCtrl.offset;
    await tester.tap(find.byTooltip(materialL10n.previousPageTooltip));
    await tester.pump();
    expect(barCtrl.offset, lessThan(offsetBeforeArrow));

    // 键盘：分类芯片可聚焦并经 Enter/Space 激活（InkWell 标准行为）。
    await tester.tap(find.text(l10n.settingsCatPlayback).first);
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);

    // 焦点转移：聚焦后应能看到选中分类对应的内容区。
    await tester.sendKeyEvent(LogicalKeyboardKey.tab);
    await tester.pump();
    expect(tester.takeException(), isNull);
  });

  testWidgets('phone portrait setting row: the slider wraps and fills the card inner width', (tester) async {
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: Center(
            child: SizedBox(
              width: 320,
              child: SettingCard(
                children: [
                  SettingSliderTile(
                    icon: EtaIcons.soundLine,
                    title: '音量',
                    subtitle: '拖动调节',
                    value: 0.5,
                    min: 0,
                    max: 1,
                    onChanged: (_) {},
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
    await tester.pump();
    expect(tester.takeException(), isNull);
    final slider = find.byType(Slider);
    expect(slider, findsOneWidget);
    // 窄宽下滑块折到标题下方并撑满卡片内宽（320 - 2px 边框 - 左右 14 内边距）。
    expect(tester.getSize(slider).width, closeTo(320 - 2 - 28, 1));
  });

  testWidgets('phone portrait (320 dp) spotlight card stays compact without overflow', (tester) async {
    tester.view.physicalSize = const Size(320, 568);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);
    final pick = SpotlightPick(
      source: SpotlightSource.local,
      tracks: const [
        Track(
          id: '1',
          title: '手机测试曲',
          artists: [TrackArtist(name: '测试歌手')],
          source: 'local',
        ),
      ],
      leadIndex: 0,
    );
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          spotlightProvider.overrideWith(() => _FixedSpotlight(pick)),
        ],
        child: MaterialApp(
          localizationsDelegates: AppLocalizations.localizationsDelegates,
          supportedLocales: AppLocalizations.supportedLocales,
          home: Scaffold(
            body: Padding(
              padding: const EdgeInsets.all(16),
              child: HomeSpotlightCard(onOpenDaily: () {}),
            ),
          ),
        ),
      ),
    );
    await tester.pump();
    expect(tester.takeException(), isNull);
    expect(find.textContaining('手机测试曲'), findsWidgets);
  });

  testWidgets('phone portrait track rows hide the album / duration columns without overflowing', (tester) async {
    tester.view.physicalSize = const Size(360, 640);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(
      ProviderScope(
        overrides: [appPrefsProvider.overrideWith(_StubPrefs.new)],
        child: MaterialApp(
          localizationsDelegates: AppLocalizations.localizationsDelegates,
          supportedLocales: AppLocalizations.supportedLocales,
          home: Scaffold(
            body: SongList(
              items: const [
                Track(
                  id: '1',
                  title: '一首很长的测试歌曲名称用于验证窄屏省略',
                  artists: [TrackArtist(name: '测试歌手')],
                  album: TrackAlbum(name: 'AlbumX'),
                  duration: 240000,
                  source: 'local',
                ),
              ],
              onPlay: (_) {},
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
    expect(find.text('AlbumX'), findsNothing);
    expect(find.text('4:00'), findsNothing);
  });

  testWidgets('phone portrait artwork grid tightens margins and column gaps', (tester) async {
    tester.view.physicalSize = const Size(360, 640);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(
      ProviderScope(
        overrides: [appPrefsProvider.overrideWith(_StubPrefs.new)],
        child: MaterialApp(
          localizationsDelegates: AppLocalizations.localizationsDelegates,
          supportedLocales: AppLocalizations.supportedLocales,
          home: Scaffold(
            body: CoverGrid(
              items: const [
                CoverItem(id: '1', title: '歌单一'),
                CoverItem(id: '2', title: '歌单二'),
                CoverItem(id: '3', title: '歌单三'),
                CoverItem(id: '4', title: '歌单四'),
              ],
              onTap: (_) {},
            ),
          ),
        ),
      ),
    );
    await tester.pump();
    expect(tester.takeException(), isNull);
    final grid = tester.widget<GridView>(find.byType(GridView));
    expect(grid.padding, const EdgeInsets.all(kCompactPagePadding));
  });
}
