// ArchoeraMvsync UI
// Copyright (C) 2026 Archoera && BetaStudio2
// SPDX-License-Identifier: AGPL-3.0-or-later

part of '../../lyrics_physics_wall.dart';

/// 时间轴与几何窗口：高亮/锚点解析、行高测量、自然中心与可见行窗口。
///
/// 只含私有实现，字段仍由 [_AmllPhysicsWallState] 持有（同一 library 可见）。
extension _WallWindowParts on _AmllPhysicsWallState {
  /// 浏览偏移的锚点行（缺省回退首行）。
  int get _browseAnchor =>
      (_anchorIdx >= 0 && _anchorIdx < _c.centers.length) ? _anchorIdx : 0;

  /// 用户浏览偏移的上界：首行居中时的偏移。
  ///
  /// 再往正方向（内容继续下移）只会在顶部堆出空白，正是上游原版
  /// `userScrollOffset` 无界累加导致的「可无限上下滚动」——此处封顶。
  double get _userMax {
    final c = _c.centers;
    if (c.isEmpty) return 0;
    return c[_browseAnchor] - c.first;
  }

  /// 用户浏览偏移的下界：末行居中时的偏移（≤ 0）。
  double get _userMin {
    final c = _c.centers;
    if (c.isEmpty) return 0;
    return c[_browseAnchor] - c.last;
  }

  /// 播放位置严格覆盖的行索引（`start <= pos < end`）。
  ///
  /// 无行覆盖（前奏 / 行间空隙 / 末尾）时返回 -1，交由布局锚点单独处理：
  /// 普通推进保持上一锚点，仅 seek 越界才定位到最近边界行。
  int _activeIdxAt(int pos) {
    final g = _c.groups;
    if (g.isEmpty) return -1;
    // 同时覆盖时优先非背景行（同时间的背景子行挂在主行上，不应抢高亮）；
    // 仅当没有任何非背景行覆盖时（独立和声段），才让背景行成为激活行。
    var res = -1;
    var bgRes = -1;
    for (var i = 0; i < g.length; i++) {
      if (pos < g[i].original.timeMs) break;
      final end = g[i].endMs;
      if (end != null && pos >= end) continue;
      if (g[i].isBG) {
        bgRes = i;
      } else {
        res = i;
      }
    }
    return res >= 0 ? res : bgRes;
  }

  /// 高亮行索引：在 [_activeIdxAt] 的严格覆盖之上，为**逐字行**提前换行。
  ///
  /// 换行瞬间的一次性成本（新激活行构建逐字渲染数据、旧行淡出/新行淡入、
  /// 弹簧重定目标）若与逐字扫亮同帧开始会掉帧；提前切换让成本落在行开始
  /// 前的静止空隙里。仅逐字模式生效（开启扫亮且下一行有真实字级时间轴）；
  /// 普通逐行歌词没有这些成本，不提前。
  ///
  /// 切换点取「理想提前量 [kWordSwitchLeadMs]」与「上一行扫亮结束」的较晚者：
  /// 间隙吃不满 500ms 时，上一行扫亮一完成就换行（不打断正在进行的逐字，
  /// 但仍把换行成本挪出扫亮起步帧）；扫亮越过下一行起点（对唱）则不提前。
  int _highlightIdxAt(int pos) {
    final active = _activeIdxAt(pos);
    if (!_c.wordSweep) return active;
    final g = _c.groups;
    if (g.isEmpty) return active;
    // 即将到来的下一行：第一个开始时间晚于当前位置的非背景行。
    var next = active + 1;
    while (next < g.length &&
        (g[next].isBG || g[next].original.timeMs <= pos)) {
      next++;
    }
    if (next >= g.length) return active;
    final gNext = g[next];
    if (!_Painter._hasRealWordTiming(gNext.fragments)) return active;
    var switchAt = gNext.original.timeMs - kWordSwitchLeadMs;
    if (active >= 0) {
      final sweepEnd = _sweepEndMs(g[active]);
      if (sweepEnd != null && sweepEnd > switchAt) switchAt = sweepEnd;
    }
    if (pos < switchAt) return active;
    return next;
  }

  /// 该行逐字扫亮的结束时刻（绝对毫秒）；无字级时间轴返回 null（无需等待）。
  int? _sweepEndMs(LyricGroup g) {
    final frags = g.fragments;
    if (frags == null || frags.isEmpty) return null;
    var end = 0;
    for (final f in frags) {
      final e = f.startMs + (f.durationMs ?? 0);
      if (e > end) end = e;
    }
    return g.original.timeMs + end;
  }

  /// 播放位置是否落在某段间奏内；返回间奏下标，否则 -1。
  int _interludeIndexAt(int pos) {
    for (var i = 0; i < _interludes.length; i++) {
      final it = _interludes[i];
      if (pos >= it.startMs && pos < it.endMs) return i;
    }
    return -1;
  }

  /// 解析布局锚点：间奏 → 空隙前一行；激活行优先；无行覆盖时保持上一个
  /// 锚点，仅 seek 越界才定位到最近边界行（对齐 AMLL/SPlayer 的 handleSeek）。
  int _resolveAnchor(int active, bool seekSnap, int interludeIdx) {
    final n = _c.centers.length;
    if (n == 0) return -1;
    if (interludeIdx >= 0) {
      final ai = _interludes[interludeIdx].anchorIndex;
      return math.min(math.max(0, ai), n - 1);
    }
    if (active >= 0) return math.min(active, n - 1);
    if (!seekSnap && _anchorIdx >= 0 && _anchorIdx < n) return _anchorIdx;
    return math.min(_futureIndex(_clock.valueMs), n - 1);
  }

  /// 第一个起始时间 >= pos 的行；pos 在全部歌词之后则取末行。
  int _futureIndex(int pos) {
    final g = widget.groups;
    for (var i = 0; i < g.length; i++) {
      if (g[i].original.timeMs >= pos) return i;
    }
    return g.isEmpty ? 0 : g.length - 1;
  }

  void _rebuildMetrics() {
    final groups = widget.groups;
    final w = _c.w;
    if (w <= 0) return;
    // 切歌 / 字号 / 字体 / 宽度变化 → 段落缓存整体失效。
    _c.cache.clear();
    _c.fragCache.clear();
    _c.transFragCache.clear();
    _c.romaFragCache.clear();
    _maxWidth = math.max(40, w - 24);
    final n = groups.length;
    // 先全部用**估算**行高，只对进入视口的行做真实排版（见 _ensureMeasured）。
    // 这样拖字号/改窗口宽度不会为整首歌排一遍版。
    if (_heights.length != n) {
      _heights = List<double>.filled(n, 0);
      _measured = List<bool>.filled(n, false);
    } else {
      for (var i = 0; i < n; i++) {
        _measured[i] = false;
      }
    }
    for (var i = 0; i < n; i++) {
      _heights[i] = estimateLineHeight(
        groups[i],
        fontSize: widget.fontSize,
        showTranslation: widget.showTranslation,
        showRomanization: widget.showRomanization,
      );
    }
    _c.duet = LyricsDuetPlan.fromGroups(groups, enableMixed: widget.duetMix);
    _interludes = computeLyricsInterludes(groups);
    _recomputeCenters();
    final centers = _c.centers;
    if (_y.length != n) {
      _y = [
        for (final _ in groups)
          Spring1D(initialPosition: centers.isEmpty ? 0 : centers.first),
      ];
      _scale = List<double>.filled(n, 1);
      _fade = List<double>.filled(n, 0);
      _blur = List<double>.filled(n, 0);
    }
    _c.y = [for (final s in _y) s.current];
    _c.scale = _scale;
    _c.fade = _fade;
    _c.blur = _blur;
    // 窗口由 _updateWindow 在首次重排时收敛（此处先置空，避免把全量当窗口）。
    _winStart = 0;
    _winEnd = 0;
    // 新歌 / 首次布局：整墙从视口下方飞入（对齐 AMLL RebuildView 的
    // `resetPosition`）。已挂载过且只是尺寸/字号变化时保留当前位置，
    // 由弹簧平滑过渡到新布局。
    if (_flyIn) {
      final from = (_c.h > 0 ? _c.h : 400.0) * 1.5;
      for (var i = 0; i < _y.length; i++) {
        _y[i].hardSet(centers.isEmpty ? from : centers[i] + from);
        _c.y[i] = _y[i].current;
      }
      _flyIn = false;
    }
    _metricsDirty = false;
  }

  /// 由当前 [_heights] 重建自然中心。
  ///
  /// O(N) 纯算术（几百次加法），比逐行排版便宜几个数量级，可随按需测量
  /// 随时重算。间奏只影响锚点/高亮，不再为三点动画预留额外垂直空间。
  void _recomputeCenters() {
    final heights = _heights;
    final centers = computeCenters(
      heights,
      gapPx: widget.fontSize * kLyricLineGapEm,
      isBg: [for (final g in widget.groups) g.isBG],
    ); // 行间 0.8×（AMLL wrapper 上下 .4em 内边距）
    _c.heights = heights;
    _c.centers = centers;
  }

  /// 按需测量 `[from, to)` 内尚未测量的行（视口外的远行继续用估算值）。
  void _ensureMeasured(int from, int to) {
    final groups = widget.groups;
    if (groups.isEmpty) return;
    final s = math.max(0, from);
    final e = math.min(to, groups.length);
    var changed = false;
    for (var i = s; i < e; i++) {
      if (_measured[i]) continue;
      _measured[i] = true;
      final h = computeLineHeight(
        groups[i],
        fontSize: widget.fontSize,
        fontFamily: widget.fontFamily,
        maxWidth: _c.duet.lineWidth(groups[i], _maxWidth, _c.w),
        showTranslation: widget.showTranslation,
        showRomanization: widget.showRomanization,
        fontWeight: widget.fontWeight,
        enableMixed: _c.duet.mixedEnabled,
      );
      if ((h - _heights[i]).abs() > 0.01) {
        _heights[i] = h;
        changed = true;
      }
    }
    if (changed) _recomputeCenters();
  }

  double _targetFor(int i, int anchor) {
    final centers = _c.centers;
    if (centers.isEmpty) return 0;
    final h = _c.h > 0 ? _c.h : 400.0;
    return centers[i] - (centers[anchor] - h * _c.align);
  }

  /// 行的目标屏幕中心（含用户浏览偏移）。
  double _targetForUser(int i, int anchor) => _targetFor(i, anchor) + _user;

  /// 滚动预滚后的「激活行」：与 [AmllPhysicsWall] 的 AMLL `applyScrollPreroll` 对齐。
  ///
  /// 用预滚起点（[`_scrollStart`]）而非原始行起点判定，使视野在本行正式开唱前
  /// 先滚到位；高速换行时弹簧因此有提前量，无需硬切。高亮仍按原始时间。
  int _scrollActiveAt(int pos) {
    final g = _c.groups;
    if (g.isEmpty || _scrollStart.length != g.length) return _activeIdxAt(pos);
    // 与非滚动版一致：同时覆盖时优先非背景行，背景行只在独立时段接管。
    var res = -1;
    var bgRes = -1;
    for (var i = 0; i < g.length; i++) {
      if (pos < _scrollStart[i]) break;
      final end = g[i].endMs;
      if (end != null && pos >= end) continue;
      if (g[i].isBG) {
        bgRes = i;
      } else {
        res = i;
      }
    }
    return res >= 0 ? res : bgRes;
  }

  /// 计算各行「滚动起点」（预滚后的起始时间，单位 ms）。对齐 AMLL `applyScrollPreroll`：
  /// 与前行有间隙则提前 600ms（不早于上一组结束）；与前行重叠（对唱）则提前 400ms
  /// （不早于前一行时长的 30% 处）；背景行随主行。原始行时间不变。
  void _buildScrollStarts() {
    final g = widget.groups;
    final starts = List<int>.filled(g.length, 0);
    var prevStart = 0;
    var prevEnd = 0;
    var groupStart = 0;
    var groupEnd = 0;
    var hasPrev = false;
    for (var i = 0; i < g.length; i++) {
      final s = g[i].original.timeMs;
      // 真实唱段结束：逐字行取末字结束；普通行退化为覆盖窗口。
      // 不能用 endMs——管线把它置为「下一行起点」（见 lyric_line.dart 的行结束
      // 后置计算），用它判间隔会让 hadGap 恒真、boundary 恒为行起点，预滚被
      // 整体钳没（生产数据下滚动预滚从未生效，只剩换行瞬间硬滚）。
      final e = _sweepEndMs(g[i]) ?? (g[i].endMs ?? s);
      if (g[i].isBG) {
        starts[i] = i > 0 ? starts[i - 1] : s;
        continue;
      }
      int advance;
      int boundary;
      if (hasPrev) {
        final hadGap = s >= prevEnd;
        if (hadGap) {
          advance = kScrollPrerollNoOverlapMs;
          boundary = groupEnd;
        } else {
          advance = kScrollPrerollOverlapMs;
          boundary =
              prevStart +
              ((prevEnd - prevStart) * kScrollPrerollOverlapBoundary).round();
        }
      } else {
        advance = kScrollPrerollNoOverlapMs;
        boundary = 0;
      }
      final ns = math.max(boundary, s - advance);
      starts[i] = ns < s ? ns : s;
      if (hasPrev && s < groupEnd && e > groupStart) {
        groupStart = math.min(groupStart, s);
        groupEnd = math.max(groupEnd, e);
      } else {
        groupStart = s;
        groupEnd = e;
      }
      prevStart = s;
      prevEnd = e;
      hasPrev = true;
    }
    _scrollStart = starts;
  }

  /// 重算需要参与动画的行窗口（视口 ± 自适应余量）。
  ///
  /// 判定用**行本体**（中心 ± 半高）与视口的关系，而不是只看中心：行高可变
  /// （长行换行后可以很高），只看中心会让「只露出一半甚至一点」的行落到窗口外，
  /// 于是它不参与动画、整墙滚动时在屏幕上跳一下。从锚点向两侧扩张，遇到第一个
  /// 完全越过余量边界的行即停 —— O(窗口)，与歌长无关。
  void _updateWindow() {
    final n = _y.length;
    if (n == 0 || _c.centers.isEmpty || _anchorIdx < 0) {
      _winStart = 0;
      _winEnd = n;
      return;
    }
    final h = _c.h > 0 ? _c.h : 400.0;
    final margin = math.max(
      h * kViewportWindowMarginRatio,
      kViewportWindowMarginMinPx,
    );
    final a = _anchorIdx;
    var s = a;
    while (s > 0) {
      final top = _targetForUser(s - 1, a) - _heights[s - 1] / 2;
      if (top < -margin) break;
      s--;
    }
    var e = a + 1;
    while (e < n) {
      final bottom = _targetForUser(e, a) + _heights[e] / 2;
      if (bottom > h + margin) break;
      e++;
    }
    if (s == _winStart && e == _winEnd) return;
    final oldStart = _winStart;
    final oldEnd = _winEnd;
    _winStart = s;
    _winEnd = e;
    // 新进入窗口的行：把过渡态吸附到当前目标（窗口外的行不维护过渡态）。
    for (var i = s; i < e; i++) {
      if (i >= oldStart && i < oldEnd) continue;
      _snapVisuals(i);
    }
    // 掉出窗口的行：停驻到目标位置（不重建求解器），过渡态吸附到端点。
    for (var i = oldStart; i < oldEnd && i < n; i++) {
      if (i >= s && i < e) continue;
      _y[i].park(_targetForUser(i, _anchorIdx));
      _c.y[i] = _y[i].current;
      _snapVisuals(i);
    }
  }

  /// 把某行的过渡态直接设为「当前目标」（无动画）。
  void _snapVisuals(int i) {
    if (i < 0 || i >= _fade.length) return;
    final active = i == _c.active;
    _fade[i] = active ? 1.0 : 0.0;
    _scale[i] = !widget.enableScale ? 1.0 : (1.0 - (1.0 - _fade[i]) * 0.03);
    _blur[i] = _blurTargetFor(i);
  }
}
