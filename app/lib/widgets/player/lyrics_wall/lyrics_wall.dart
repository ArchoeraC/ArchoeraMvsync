// ArchoeraMvsync UI
// Copyright (C) 2026 Archoera && BetaStudio2
// SPDX-License-Identifier: AGPL-3.0-or-later

/// 新一代物理歌词墙（四层重写版）。
///
/// 分层：
/// - [WallTimeline]：预滚 / 间奏 / 高亮 / 锚点；
/// - [WallGeometry]：按需测量 / 自然中心 / 可见窗口；
/// - [WallSmoother]：整墙指数跟随，可见行独立做视觉过渡；
/// - [LyricsWallPainter]：逐字扫亮 / 景深 / 上下渐隐。
///
/// 与旧 `AmllPhysicsWall` 并列，通过歌词偏好 `lyrics.engine` 选择
/// （`legacy` / `wall` / `amll`，见 `PlayerLyricsBlock`）。
library;

import 'dart:async';
import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:flutter/gestures.dart' show PointerScrollEvent;
import 'package:flutter/scheduler.dart' show SchedulerBinding, Ticker;
import 'package:material_ui/material_ui.dart';

import '../../../l10n/l10n.dart';
import '../../../services/lyrics/lyric_line.dart';
import '../../common/press_feedback.dart';
import '../lyrics_shared/lyrics_blur_budget.dart';
import '../lyrics_shared/lyrics_duet.dart';
import 'lyrics_wall_painter.dart';
import '../lyrics_shared/lyrics_clock.dart';
import 'wall_frame.dart';
import 'wall_geometry.dart';
import 'wall_motion.dart';
import 'wall_timeline.dart';
import 'wall_tuning.dart';

export 'wall_tuning.dart' show WallBlurMode, WallBlurQuality, WallSpringPreset;

part 'state/lyrics_wall_state_style.dart';
part 'state/lyrics_wall_state_tick.dart';
part 'state/lyrics_wall_state_layout.dart';
part 'state/lyrics_wall_state_gestures.dart';

/// 新引擎入口。
class LyricsWall extends StatefulWidget {
  const LyricsWall({
    super.key,
    required this.groups,
    required this.positionMs,
    required this.onSeek,
    this.playing = false,
    this.fontSize = 18,
    this.fontFamily,
    this.fontWeight = FontWeight.w600,
    this.playedColor = const Color(0xFFD0D3DA),
    this.unplayedColor = const Color(0xFF9AA1B5),
    this.showTranslation = true,
    this.showRomanization = false,
    this.alignFraction = 0.5,
    this.inactiveAlpha = 0.45,
    this.wordSweep = true,
    this.hidePassed = false,
    this.enableScale = true,
    this.blurQuality = WallBlurQuality.auto,
    this.wordFadeWidth = 0.5,
    this.springPreset = 'default',
    this.textAlign = TextAlign.center,
    this.animate = true,
    this.edgeFade = false,
    this.duetMix = true,
  });

  final List<LyricGroup> groups;
  final int positionMs;
  final ValueChanged<int> onSeek;
  final bool playing;

  final double fontSize;
  final String? fontFamily;
  final FontWeight fontWeight;
  final Color playedColor;
  final Color unplayedColor;
  final bool showTranslation;
  final bool showRomanization;
  final double alignFraction;
  final double inactiveAlpha;
  final bool wordSweep;
  final bool hidePassed;
  final bool enableScale;
  final WallBlurQuality blurQuality;
  final double wordFadeWidth;
  final String springPreset;
  final TextAlign textAlign;
  final bool animate;
  final bool edgeFade;

  /// 词级对唱混排开关（关闭后忽略片段级声部，按整行 / 普通单行展示）。
  final bool duetMix;

  @override
  State<LyricsWall> createState() => LyricsWallState();
}

/// 状态机：只负责把「播放位置 + 尺寸 + 手势」翻译成 [WallFrame]。
class LyricsWallState extends State<LyricsWall>
    with SingleTickerProviderStateMixin {
  late final Ticker _ticker;
  final LyricsClock _clock = LyricsClock();
  final WallFrame _f = WallFrame();
  final WallRepaint _repaint = WallRepaint();
  final WallSmoother _motion = WallSmoother();
  final WallSmoother _blurStrength = WallSmoother();
  final LyricsBlurBudget _blurBudget = LyricsBlurBudget();

  WallTimeline? _timeline;
  WallGeometry? _geometry;
  WallFollowTuning _follow = const WallFollowTuning(
    tau: kWallFollowTauBalanced,
  );

  int _anchorIdx = -1;
  int _winStart = 0;
  int _winEnd = 0;
  int _lastUs = 0;
  int? _lastPosMs;

  double _width = 0;
  double _height = 0;
  double _user = 0;

  bool _ever = false;
  bool _seekSnap = false;
  bool _flyIn = true;
  bool _metricsDirty = true;
  bool _hovering = false;
  bool _dragging = false;
  bool _pressing = false;
  bool _blurDegraded = false;

  WallBlurMode? _debugModeOverride;
  WallSpringPreset _preset = WallSpringPreset.balanced;
  Timer? _userReset;

  bool get _wantsClock =>
      widget.playing && widget.animate && widget.groups.isNotEmpty;

  /// 交给 SchedulerBinding 的回调必须保持同一个 tear-off（移除时按引用比较），
  /// 因此留在 State 类体内，不能放到 part 的 extension（扩展 tear-off 不相等）。
  void _onTimings(List<ui.FrameTiming> timings) {
    for (final t in timings) {
      _noteFrame(
        rasterMs: t.rasterDuration.inMicroseconds / 1000.0,
        uiMs: t.buildDuration.inMicroseconds / 1000.0,
      );
    }
  }

  @override
  void initState() {
    super.initState();
    _ticker = createTicker(_tick);
    _clock.reset(widget.positionMs, playing: _wantsClock);
    _preset = wallSpringPresetFrom(widget.springPreset);
    _follow = resolveWallFollow(
      preset: _preset,
      seeking: false,
      interlude: false,
    );
    _syncStyle();
    SchedulerBinding.instance.addTimingsCallback(_onTimings);
  }

  @override
  void dispose() {
    SchedulerBinding.instance.removeTimingsCallback(_onTimings);
    _userReset?.cancel();
    _ticker.dispose();
    _repaint.dispose();
    _f.bake.dispose();
    super.dispose();
  }

  @override
  void didUpdateWidget(LyricsWall oldWidget) {
    super.didUpdateWidget(oldWidget);
    _preset = wallSpringPresetFrom(widget.springPreset);
    _syncStyle();
    _clock.reset(widget.positionMs, playing: _wantsClock);
    final groupsChanged = oldWidget.groups != widget.groups;
    if (groupsChanged) {
      _seekSnap = true;
      _anchorIdx = -1;
      _ever = false;
      _metricsDirty = true;
      _flyIn = true;
      _visualsClear();
      _user = 0;
      _dragging = false;
    } else {
      final last = _lastPosMs ?? widget.positionMs;
      final delta = widget.positionMs - last;
      // 小幅倒向也属于正常换行，必须保留整墙平滑过渡；只有明显的
      // 大跨度回退才按 seek 处理，避免倒向时硬切到上一行。
      if (delta > 2000 || delta < -2000) _seekSnap = true;
    }
    _lastPosMs = widget.positionMs;
    if (oldWidget.fontSize != widget.fontSize ||
        oldWidget.fontFamily != widget.fontFamily ||
        oldWidget.showTranslation != widget.showTranslation ||
        oldWidget.showRomanization != widget.showRomanization ||
        oldWidget.fontWeight != widget.fontWeight ||
        oldWidget.duetMix != widget.duetMix) {
      _metricsDirty = true;
    }
    if (!_metricsDirty) {
      _syncTimeline(force: groupsChanged);
      _ensureTicker();
    }
    _repaint.notify();
  }
  // ---- Build --------------------------------------------------------------

  @override
  Widget build(BuildContext context) {
    final groups = widget.groups;
    if (groups.isEmpty) {
      if (_ticker.isActive) _ticker.stop();
      _timeline = null;
      _geometry = null;
      _f.timeline = null;
      _f.geometry = null;
      return Center(
        child: Text(
          context.l10n.commonNoLyrics,
          style: TextStyle(
            color: Theme.of(context).colorScheme.onSurface
                .withValues(alpha: 0.35),
            fontSize: 16,
          ),
        ),
      );
    }
    _f.groups = groups;
    _f.dpr = MediaQuery.devicePixelRatioOf(context);
    return LayoutBuilder(
      builder: (context, constraints) {
        final rawW = constraints.maxWidth;
        final rawH = constraints.maxHeight;
        final w = (rawW.isFinite && rawW > 0) ? rawW : 400.0;
        final h = (rawH.isFinite && rawH > 0) ? rawH : 400.0;
        if (w != _width || h != _height || _metricsDirty) {
          _width = w;
          _height = h;
          _f.width = w;
          _f.height = h;
          _rebuildMetrics();
          _ever = false;
          // 尺寸/字号重算后旧运动状态不再对应新中心，立即按新几何对齐，
          // 避免压缩窗口时出现一帧或数帧的行距不一致。
          _syncTimeline(force: true, snapNow: true);
        }
        _f.positionMs = _clock.valueMs;
        _syncStyle();
        _syncTimeline();
        _syncWindow();
        if (_clock.isRunning) _ensureTicker();

        return MouseRegion(
          onEnter: (_) => _setHovering(true),
          onExit: (_) => _setHovering(false),
          child: Listener(
            onPointerSignal: (e) {
              if (e is PointerScrollEvent) {
                _beginUserScroll();
                _user = (_user - e.scrollDelta.dy).clamp(_userMin, _userMax);
                _pushUserTargets();
                _armUserReset();
              }
            },
            child: SStateOverlay(
              pressed: _pressing,
              stateColor: widget.playedColor,
              pressedColor: widget.playedColor.withValues(alpha: 0.06),
              hoverColor: Colors.transparent,
              child: GestureDetector(
                behavior: HitTestBehavior.opaque,
                onTapDown: (_) {
                  if (!_pressing) setState(() => _pressing = true);
                },
                onTapUp: (d) {
                  if (_pressing) setState(() => _pressing = false);
                  _seekAt(d.localPosition.dy);
                },
                onTapCancel: () {
                  if (_pressing) setState(() => _pressing = false);
                },
                onVerticalDragStart: (d) {
                  if (_pressing) setState(() => _pressing = false);
                  _beginUserScroll();
                  _pushUserTargets(snap: true);
                  _armUserReset();
                },
                onVerticalDragUpdate: (d) {
                  final delta = d.primaryDelta ?? d.delta.dy;
                  _user = (_user + delta).clamp(_userMin, _userMax);
                  _pushUserTargets(snap: true);
                  _armUserReset();
                },
                onVerticalDragEnd: (_) => _armUserReset(),
                onVerticalDragCancel: () => _armUserReset(),
                child: CustomPaint(
                  size: Size(w, h),
                  painter: LyricsWallPainter(_f, _repaint),
                ),
              ),
            ),
          ),
        );
      },
    );
  }

  // ---- 测试探针 -----------------------------------------------------------

  @visibleForTesting
  String debugEngine() => 'next';

  @visibleForTesting
  int debugAnchor() => _anchorIdx;

  @visibleForTesting
  int debugActive() => _f.active;

  @visibleForTesting
  double debugOffset() => _geometry == null ? 0 : _motion.value;

  @visibleForTesting
  double debugFrameOffset() => _f.offset;

  @visibleForTesting
  bool debugMoving() =>
      _geometry != null &&
      _anchorIdx >= 0 &&
      _motion.value != _targetOffsetFor(_anchorIdx);

  @visibleForTesting
  int debugClockMs() => _clock.valueMs;

  @visibleForTesting
  double debugUser() => _user;

  @visibleForTesting
  (double, double) debugUserBounds() => (_userMin, _userMax);

  @visibleForTesting
  bool debugUserScrolling() => _f.userScrolling;

  @visibleForTesting
  List<double> debugCenters() =>
      List.of(_geometry?.centers ?? const <double>[]);

  @visibleForTesting
  List<double> debugHeights() =>
      List.of(_geometry?.heights ?? const <double>[]);

  @visibleForTesting
  List<double> debugY() => List.generate(_geometry?.length ?? 0, _f.yAt);

  @visibleForTesting
  double debugFade(int index) => _f.visuals.fadeAt(index);

  @visibleForTesting
  double debugBlur(int index) => _f.visuals.blurAt(index);

  @visibleForTesting
  double debugScale(int index) =>
      _f.visuals.scaleAt(index, enableScale: widget.enableScale);

  @visibleForTesting
  WallBlurMode debugBlurMode() => _blurModeResolved;

  @visibleForTesting
  double debugPanelBlur() => _blurStrength.value;

  @visibleForTesting
  bool debugBlurDegraded() => _blurDegraded;

  @visibleForTesting
  void debugNoteFrame({required double rasterMs, double uiMs = 0}) =>
      _noteFrame(rasterMs: rasterMs, uiMs: uiMs);

  @visibleForTesting
  void debugForceBlurMode(WallBlurMode? mode) {
    _debugModeOverride = mode;
    _syncStyle();
    _ensureTicker();
    _repaint.notify();
  }

  @visibleForTesting
  int debugCacheEntries() => _f.cache.entryCount;

  @visibleForTesting
  int debugFragCacheEntries() => _f.fragCache.entryCount;

  @visibleForTesting
  int debugSubFragCacheEntries() =>
      _f.transFragCache.entryCount + _f.romaFragCache.entryCount;

  @visibleForTesting
  int debugMeasuredCount() => _geometry?.measured.where((m) => m).length ?? 0;

  @visibleForTesting
  int debugWindowStart() => _winStart;

  @visibleForTesting
  int debugWindowEnd() => _winEnd;

  @visibleForTesting
  bool debugBakeActive() => _f.lastFrameBaked;

  @visibleForTesting
  bool debugStaticIdle() => _f.staticIdle;

  @visibleForTesting
  int debugBakeCount() => _f.bake.bakedCount;

  @visibleForTesting
  int debugBakedLineCount() => _f.bake.cachedCount;

  @visibleForTesting
  void debugSetBakeEnabled(bool value) {
    _f.bakeEnabled = value;
    _ensureTicker();
    _repaint.notify();
  }

  @visibleForTesting
  bool debugFlyIn() => _flyIn;
}
