// ArchoeraMvsync UI
// Copyright (C) 2026 Archoera && BetaStudio2
// SPDX-License-Identifier: AGPL-3.0-or-later

part of '../lyrics_physics_wall.dart';

class _AmllPhysicsWallState extends State<AmllPhysicsWall>
    with SingleTickerProviderStateMixin {
  final _PaintCtx _c = _PaintCtx();
  late final Ticker _ticker;
  final _Repaint _repaint = _Repaint();
  int _lastUs = 0;
  List<Spring1D> _y = const [];

  /// 各行「滚动起点」（预滚后，ms；长度同 [AmllPhysicsWall.groups]）。
  List<int> _scrollStart = const [];
  List<double> _scale = const [];
  List<double> _fade = const [];
  List<double> _blur = const [];
  bool _metricsDirty = true;

  /// 间奏区间（只影响锚点/高亮，不再预留三点空间）。
  List<LyricsInterlude> _interludes = const [];

  /// 需要参与弹簧/过渡动画的行窗口 `[_winStart, _winEnd)`。
  ///
  /// 屏幕只显示得下有限几行：换行时窗口外的行直接停驻到目标，不重建求解器、
  /// 不参与每帧循环。见 `kViewportWindowMarginRatio`。
  int _winStart = 0;
  int _winEnd = 0;

  /// 每行高度（实测或估算）与「是否已实测」标记。
  ///
  /// 视口外的远行先用 [estimateLineHeight] 估算、进视口时再实测（按需测量），
  /// 避免拖字号/改宽度时为整首歌逐行排版。
  List<double> _heights = const [];

  List<bool> _measured = const [];

  /// 鼠标是否悬停在歌词区（悬停时取消失焦，对齐 AMLL）。
  bool _hovering = false;

  /// 失焦帧预算守卫：本会话内一旦判定这台机器「吃不住」就 latch 成 off
  /// （只降不升，避免画质来回抖动）。见 [LyricsBlurBudget]。
  final LyricsBlurBudget _blurBudget = LyricsBlurBudget();
  bool _blurDegraded = false;

  /// 测试用：强制档位（等价于环境变量覆盖，但可在用例内切换）。
  LyricsBlurMode? _debugModeOverride;

  /// 整层/轻量档的失焦强度 0~1（平滑；悬停/关闭/降级时归零）。
  double _blurStrength = 0;

  /// 文本可用宽度（按需测量用）。
  double _maxWidth = 0;

  /// 播放时钟：把 ~20Hz 的位置事件插值到 vsync。
  final LyricsClock _clock = LyricsClock();

  /// 当前布局锚点（激活行；无行覆盖时保持上一个锚点）。
  int _anchorIdx = -1;
  bool _ever = false;
  int? _lastPosMs;
  bool _seekSnap = false;
  double _user = 0; // 用户浏览偏移（并入行弹簧目标，停滚后回弹）
  Timer? _userReset;
  bool _dragging = false;
  bool _pressing = false;

  /// 高速换行降级：整墙共用一个滚动偏移平滑上移（不再逐行级联）。
  bool _glide = false;

  /// 已满足退出条件、等共享弹簧收敛后再交回逐行弹簧。
  bool _glideExitPending = false;

  /// 刚性滚动共用的偏移弹簧（只有一条，所有行按同一偏移平移）。
  final Spring1D _glideSpring = Spring1D();

  /// 新歌 / 首次布局时让整墙从下方飞入（对齐 AMLL RebuildView 的
  /// `resetPosition`：行初始位置放在视口下方，再由弹簧归位）。
  bool _flyIn = true;

  /// 行纵向弹簧参数（由 [resolvePosYSpringPolicy] 或用户预设决定；
  /// 用户浏览时沿用上一次播放期的取值，对齐 AMLL 只在行/间奏变化时更新）。
  SpringParams _posYParams = resolvePosYSpringPolicy();

  /// 是否按 vsync 推进时钟（播放中且允许动画）。
  bool get _wantsClock =>
      widget.playing && widget.animate && widget.groups.isNotEmpty;

  @override
  void initState() {
    super.initState();
    _ticker = createTicker(_tick);
    _clock.reset(widget.positionMs, playing: _wantsClock);
    _syncStyle();
    SchedulerBinding.instance.addTimingsCallback(_onTimings);
  }

  @override
  void dispose() {
    SchedulerBinding.instance.removeTimingsCallback(_onTimings);
    _userReset?.cancel();
    _ticker.dispose();
    _repaint.dispose();
    _c.bake.dispose();
    super.dispose();
  }

  void _syncStyle() {
    _c.fontSize = widget.fontSize;
    _c.fontFamily = widget.fontFamily;
    _c.played = widget.playedColor;
    _c.unplayed = widget.unplayedColor;
    _c.inactiveAlpha = widget.inactiveAlpha;
    _c.align = widget.alignFraction;
    _c.wordSweep = widget.wordSweep;
    _c.hidePassed = widget.hidePassed;
    _c.showTranslation = widget.showTranslation;
    _c.showRomanization = widget.showRomanization;
    _c.fontWeight = widget.fontWeight;
    _c.enableScale = widget.enableScale;
    _c.textAlign = widget.textAlign;
    _c.edgeFade = widget.edgeFade;
    _syncBlurMode();
    _c.wordFadeWidth = widget.wordFadeWidth;
  }

  /// 帧耗时采样：判定「这台机器是否吃得住失焦」（见 [LyricsBlurBudget]）。
  ///
  /// 保留在类内（而非 [_WallTickParts]）：它与 initState/dispose 的
  /// `addTimingsCallback` / `removeTimingsCallback` 配对，方法 tear-off 在
  /// 类成员间才按「同一接收者 + 同一方法」相等；扩展方法 tear-off 不等，
  /// 会让注销失败。
  void _onTimings(List<ui.FrameTiming> timings) {
    for (final t in timings) {
      _noteFrame(
        rasterMs: t.rasterDuration.inMicroseconds / 1000.0,
        uiMs: t.buildDuration.inMicroseconds / 1000.0,
      );
    }
  }

  @override
  void didUpdateWidget(AmllPhysicsWall old) {
    super.didUpdateWidget(old);
    _syncStyle();
    _clock.anchor(widget.positionMs, playing: _wantsClock);
    final groupsChanged = old.groups != widget.groups;
    _c.groups = widget.groups;
    if (groupsChanged) _buildScrollStarts();
    _c.positionMs = _clock.valueMs;
    if (groupsChanged) {
      _seekSnap = true;
      _anchorIdx = -1;
      _metricsDirty = true;
      _flyIn = true; // 新歌整墙从下方飞入（对齐 AMLL RebuildView）
      _resetVisuals();
    } else {
      final last = _lastPosMs ?? widget.positionMs;
      final delta = widget.positionMs - last;
      // 倒向时仍走正常的墙体过渡；仅明显的大跨度回退才视为 seek。
      if (delta > 2000 || delta < -2000) _seekSnap = true;
    }
    _lastPosMs = widget.positionMs;
    if (old.fontSize != widget.fontSize ||
        old.fontFamily != widget.fontFamily ||
        old.showTranslation != widget.showTranslation ||
        old.showRomanization != widget.showRomanization ||
        old.fontWeight != widget.fontWeight ||
        old.duetMix != widget.duetMix) {
      _metricsDirty = true;
    }
    // 位置事件驱动的换行：走级联（对齐 AMLL PlaybackTick）；seek 不带级联。
    if (!_metricsDirty) _maybeRetarget(stagger: !_seekSnap);
    _ensureTicker();
    _repaint.notify();
  }

  /// 重新计算各行弹簧目标。
  ///
  /// [stagger] 是否启用级联延迟——仅「播放推进换行」用（对齐 AMLL
  /// `LayoutReason.PlaybackTick` 之外的场景都 `disableStagger`）。
  /// [force] 目标未变也重新下发（尺寸/字号变化后用）。
  /// [snapNow] 直接瞬移（触摸拖拽跟随、性能模式）。
  void _maybeRetarget({
    bool force = false,
    bool stagger = false,
    bool snapNow = false,
  }) {
    final pos = _clock.valueMs;
    var interludeIdx = _interludeIndexAt(pos);
    // 间奏期间不点亮任何行（对齐 AMLL：间奏会清空高亮集合），但不再绘制
    // 三点等待动画；布局锚点仍停在间奏前一行。
    var active = interludeIdx >= 0 ? -1 : _highlightIdxAt(pos);
    // 逐字提前换行同样作用于间奏末尾：间奏的下一行是逐字行且已到提前换行
    // 点时，间奏提前结束——换行的一次性成本在行开始前完成，不与扫亮同帧。
    if (interludeIdx >= 0) {
      final early = _highlightIdxAt(pos);
      if (early >= 0) {
        interludeIdx = -1;
        active = early;
      }
    }
    _c.active = active; // 高亮：严格覆盖播放位置 + 逐字提前换行（预滚只影响滚动锚点）
    _c.userScrolling = _dragging;
    if (_dragging) {
      // 用户浏览期间只冻结**自动滚动**（布局锚点），高亮/间奏锚点仍按播放
      // 位置推进——对齐 AMLL：`isUserScrolling` 不改变 `isActive`。
      _repaint.notify();
      return;
    }
    final seekSnap = _seekSnap;
    _seekSnap = false;
    if (_c.centers.isEmpty) {
      _repaint.notify();
      return;
    }
    // 滚动锚点用「预滚位置」——对齐 AMLL applyScrollPreroll：与前行无间隙提前 600ms、
    // 对唱重叠提前 400ms 起滚，让视野在开唱前先滚到位，高速换行时弹簧有提前量。
    final scrollActive = interludeIdx >= 0 ? -1 : _scrollActiveAt(pos);
    final anchor = _resolveAnchor(scrollActive, seekSnap, interludeIdx);
    if (anchor < 0) {
      _repaint.notify();
      return;
    }
    _c.anchor = anchor;
    final oldAnchor = (_anchorIdx >= 0 && _anchorIdx < _c.centers.length)
        ? _anchorIdx
        : anchor;
    final changed = anchor != _anchorIdx || !_ever;
    _anchorIdx = anchor;
    if (!changed && !force) {
      _repaint.notify();
      return;
    }
    // 弹簧参数：按 AMLL 策略（Seek/间奏慢速、正常播放按行间隔自适应）。
    _posYParams = _resolveSpringParams(
      seeking: seekSnap,
      interludeActive: interludeIdx >= 0,
    );
    // 重定目标 → 非激活外观即将变化，烘焙暂停重建，
    // 由后续 ticker 帧在静止时恢复（D2a）。
    _c.staticIdle = false;
    // 锚点位移超过一屏视作跨屏跳转：所有行同步位移（无级联），
    // 保证行距不塌陷、不产生“炸动画”或重叠伪影。跨屏跳转也保留平滑过渡。
    final shift = (_c.centers[anchor] - _c.centers[oldAnchor]).abs();
    final h = _c.h > 0 ? _c.h : 400.0;
    final multiStep = (anchor - oldAnchor).abs() != 1;
    final bigShift = shift > h * kFastLineChangeMaxShiftRatio;
    // 只保留「拖拽/性能模式」与「禁用动画」的硬切；高速换行和长时跳转都
    // 使用平滑的整墙/逐行弹簧路径。
    final snap = snapNow || !widget.animate;
    final noCascade = !stagger || (oldAnchor != anchor && shift > _c.h);
    _ever = true;
    final n = _y.length;
    // 先定窗口：只有窗口内的行参与动画，窗口外直接停驻到目标。
    // 窗口内的行按需实测（窗口外的行继续用估算行高，不排版）。
    _updateWindow();
    _ensureMeasured(_winStart, _winEnd);
    _updateWindow();

    // 高速换行降级：取消逐行级联，整墙共用一条偏移弹簧平滑上移。
    // 正常推进和长时跳转都不硬切；跨屏/多行跳转由后面的逐行弹簧平滑追赶。
    final oldAligned =
        (_c.y[oldAnchor] - _targetForUser(oldAnchor, oldAnchor)).abs() <=
        kFastLineChangeSettlePx;
    final fast =
        !snap &&
        !force &&
        !seekSnap &&
        interludeIdx < 0 &&
        !multiStep &&
        !bigShift &&
        (_glide || oldAligned) &&
        _isFastLineChange(anchor);
    if (fast) {
      _enterGlide(anchor, oldAnchor, initial: !_glide);
      _repaint.notify();
      return;
    }
    if (_glide) {
      // 退出条件已满足：交互/跳转立即交回；正常段落等共享弹簧收敛后再交回，
      // 避免在半途硬切速度。
      final immediate =
          snap || force || interludeIdx >= 0 || multiStep || bigShift;
      if (immediate) {
        _finishGlide();
      } else {
        _glideExitPending = true;
        _glideSpring.params = _resolveSpringParams(
          seeking: false,
          interludeActive: false,
        );
        _glideSpring.setTarget(_glideTargetOffset(anchor));
        _applyGlide(_glideSpring.current);
        _ensureTicker();
        _repaint.notify();
        return;
      }
    }

    final ws = _winStart;
    final we = _winEnd;
    if (snap) {
      // 仅拖拽跟手/性能模式瞬移；大跨度跳转不走这里。
      for (var i = 0; i < n; i++) {
        final spring = _y[i];
        if (i >= ws && i < we) {
          spring.params = _posYParams;
          spring.hardSet(_targetForUser(i, anchor));
        } else {
          spring.park(_targetForUser(i, anchor));
        }
        _c.y[i] = spring.current;
      }
      _repaint.notify();
      return;
    }
    // 级联延迟（对齐 AMLL calculateLayout）：自「底部仍在视口内」的第一行
    // 向下累积 50ms，锚点及其之后按 1.05 衰减；上方行先动、越往下越晚，
    // 形成整墙一起「推上去」的观感。延迟只在窗口内累积（窗口外不参与动画）。
    var moving = false;
    var cascadeDelay = 0.0;
    var baseDelay = noCascade ? 0.0 : kCascadeStepMs;
    for (var i = 0; i < n; i++) {
      final spring = _y[i];
      final target = _targetForUser(i, anchor);
      if (i < ws || i >= we) {
        spring.park(target);
        _c.y[i] = spring.current;
        continue;
      }
      spring.params = _posYParams;
      spring.setTarget(target, delayMs: cascadeDelay);
      _c.y[i] = spring.current;
      if (!spring.arrived()) moving = true;
      if (target + _c.heights[i] >= 0) {
        cascadeDelay += baseDelay;
        if (i >= anchor) baseDelay /= 1.05;
      }
    }
    if (moving) _ensureTicker();
    _repaint.notify();
  }

  @override
  Widget build(BuildContext context) {
    final groups = widget.groups;
    if (groups.isEmpty) {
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
    // 首帧同步：_c.groups 平时由 didUpdateWidget 维护，但首次挂载时
    // LayoutBuilder/_rebuildMetrics 已按 widget.groups 算好 _c.y/_c.heights，
    // 若不同步这里，painter 会在 _c.groups 仍为空时按 _c.y.length 索引越界。
    _c.groups = groups;
    if (_scrollStart.length != groups.length) _buildScrollStarts();
    return LayoutBuilder(
      builder: (context, constraints) {
        final rawW = constraints.maxWidth;
        final rawH = constraints.maxHeight;
        final w = (rawW.isFinite && rawW > 0) ? rawW : 400.0;
        final h = (rawH.isFinite && rawH > 0) ? rawH : 400.0;
        // 烘焙采样用（见 _PaintCtx.dpr）。
        _c.dpr = MediaQuery.devicePixelRatioOf(context);
        if (w != _c.w || h != _c.h || _metricsDirty) {
          _c.w = w;
          _c.h = h;
          final entering = _flyIn;
          _finishGlide();
          _rebuildMetrics();
          // 新尺寸会生成一套新的行高/中心，不能让旧弹簧位置跨着两套
          // 几何追赶，否则压缩窗口时会短暂出现行距不一致。
          if (_dragging) {
            _pushUserTargets(snap: true);
          } else {
            _maybeRetarget(force: true, snapNow: !entering);
          }
        }
        _c.positionMs = _clock.valueMs;
        _syncStyle();
        _maybeRetarget();
        _ensureTicker();

        return MouseRegion(
          // 悬停取消失焦（对齐 AMLL `.amll-lyric-player:hover … filter: unset`）。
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
                  // 触摸按下即与目标对齐，避免第一帧跳变。
                  _pushUserTargets(snap: true);
                  _armUserReset();
                },
                onVerticalDragUpdate: (d) {
                  // 累积每次移动的增量（primaryDelta 是「相对上一帧」的增量），
                  // 不能用起点 + 单次增量，否则多事件拖拽几乎不动。
                  // 触摸拖拽直接跟手（对齐 AMLL ContinuousScroll 的 snapPosY）。
                  final delta = d.primaryDelta ?? d.delta.dy;
                  _user = (_user + delta).clamp(_userMin, _userMax);
                  _pushUserTargets(snap: true);
                  _armUserReset();
                },
                onVerticalDragEnd: (_) {
                  _armUserReset();
                },
                onVerticalDragCancel: () {
                  _armUserReset();
                },
                child: CustomPaint(
                  size: Size(w, h),
                  painter: _Painter(_c, _repaint),
                ),
              ),
            ),
          ),
        );
      },
    );
  }

  // ---- 测试探针（仅用于回归测试，不参与运行逻辑）----

  /// 当前布局锚点索引。
  @visibleForTesting
  int debugAnchor() => _anchorIdx;

  /// 是否处于「高速换行 → 整墙刚性平滑滚动」降级模式。
  @visibleForTesting
  bool debugGlide() => _glide;

  /// 刚性滚动的共享偏移（测试用）。
  @visibleForTesting
  double debugGlideOffset() => _glideSpring.current;

  /// 当前用户浏览偏移（0 = 未浏览，回弹后归零）。
  @visibleForTesting
  double debugUser() => _user;

  /// 当前浏览偏移的允许范围（下界, 上界）。
  @visibleForTesting
  (double, double) debugUserBounds() => (_userMin, _userMax);

  /// 当前高亮行索引（无覆盖为 -1）。
  @visibleForTesting
  int debugActive() => _c.active;

  /// 是否处于「用户手动浏览」态（对齐 AMLL `isUserScrolling`）。
  @visibleForTesting
  bool debugUserScrolling() => _c.userScrolling;

  /// 插值后的渲染位置（毫秒）。
  @visibleForTesting
  int debugClockMs() => _clock.valueMs;

  /// 每行当前屏幕中心。
  @visibleForTesting
  List<double> debugY() => List.of(_c.y);

  /// 每行自然中心。
  @visibleForTesting
  List<double> debugCenters() => List.of(_c.centers);

  /// 每行高度。
  @visibleForTesting
  List<double> debugHeights() => List.of(_c.heights);

  /// 每行激活外观权重（0 = 未激活外观，1 = 激活外观）。
  @visibleForTesting
  List<double> debugFade() => List.of(_fade);

  /// 每行当前缩放。
  @visibleForTesting
  List<double> debugScale() => List.of(_scale);

  /// 每行当前失焦半径（px）。
  @visibleForTesting
  List<double> debugBlur() => List.of(_blur);

  /// 当前生效的失焦档位（含窗口/悬停/降级判定后的结果）。
  @visibleForTesting
  LyricsBlurMode debugBlurMode() => _blurModeResolved;

  /// 整层/轻量档的失焦强度（0~1）。
  @visibleForTesting
  double debugPanelBlur() => _blurStrength;

  /// 是否已因帧预算自动降级。
  @visibleForTesting
  bool debugBlurDegraded() => _blurDegraded;

  /// 直接喂一帧耗时（[ui.FrameTiming] 没有公开构造器，测试只能走这里）。
  @visibleForTesting
  void debugNoteFrame({required double rasterMs, double uiMs = 0}) =>
      _noteFrame(rasterMs: rasterMs, uiMs: uiMs);

  /// 强制失焦档位（null = 回到自动解析）。
  @visibleForTesting
  void debugForceBlurMode(LyricsBlurMode? mode) {
    _debugModeOverride = mode;
    _syncBlurMode();
    _repaint.notify();
  }

  /// 当前段落缓存条目数（应随可见窗口有界，不随歌长增长）。
  @visibleForTesting
  int debugCacheEntries() => _c.cache.entryCount;

  /// 当前参与动画的行窗口起点（测试用）。
  @visibleForTesting
  int debugWindowStart() => _winStart;

  /// 当前参与动画的行窗口终点（不含，测试用）。
  @visibleForTesting
  int debugWindowEnd() => _winEnd;

  /// 已实测行高的行数（其余为估算；测试用）。
  @visibleForTesting
  int debugMeasuredCount() => _measured.where((m) => m).length;

  /// 当前逐字渲染缓存条目数（有界）。
  @visibleForTesting
  int debugFragCacheEntries() => _c.fragCache.entryCount;

  /// 翻译 / 音译逐字渲染缓存的条目数（测试用）。
  @visibleForTesting
  int debugSubFragCacheEntries() =>
      _c.transFragCache.entryCount + _c.romaFragCache.entryCount;

  /// 上一帧是否走了整层档稳态烘焙贴图路径（D2a）。
  @visibleForTesting
  bool debugBakeActive() => _c.lastFrameBaked;

  /// 累计烘焙行数（换行不应使其大幅增长；新行首次进入视口才 +1）。
  @visibleForTesting
  int debugBakeCount() => _c.bake.bakedCount;

  /// 当前缓存的烘焙图数量。
  @visibleForTesting
  int debugBakedLineCount() => _c.bake.cachedCount;

  /// 开/关烘焙（A/B 对比用；默认开）。
  @visibleForTesting
  void debugSetBakeEnabled(bool value) {
    _c.bakeEnabled = value;
    _repaint.notify();
  }
}
