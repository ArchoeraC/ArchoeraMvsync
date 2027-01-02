// ArchoeraMvsync UI
// Copyright (C) 2026 Archoera && BetaStudio2
// SPDX-License-Identifier: AGPL-3.0-or-later

part of '../lyrics_legacy.dart';

extension _LyricsLegacyBuild on _LyricsLegacyState {
  Widget _buildLyricsLegacy(BuildContext context) {
    if (widget.groups.isEmpty) return const _EmptyLyrics();

    return LayoutBuilder(
      builder: (context, constraints) {
        final index = lyricIndexAt(widget.groups, widget.positionMs);
        // 滚动目标提前于高亮行：开唱前先把下一行滚到中心（`lyric-dom`
        // 的 `applyScrollPreroll` 同思路，这里只做 500ms 提前量，不动数据）。
        final scrollIndex = lyricScrollIndexAt(
          widget.groups,
          widget.positionMs,
        );
        // 歌词行没有水平内边距，Text 的实际可用宽度就是视口宽度。
        // （旧实现按 -24 测量行高，与渲染宽度不一致，长行会多算行数。）
        final viewWidth = constraints.maxWidth.isFinite
            ? constraints.maxWidth
            : 800.0;
        final maxWidth = math.max(40.0, viewWidth);
        // 用环境默认字体（含主题字体/回退链）实测，保证换行点与渲染一致。
        final baseStyle = DefaultTextStyle.of(context).style;
        final textScaler = MediaQuery.textScalerOf(context);
        final balanceWidth = maxWidth;
        // 行内容 / 宽度 / 字号字重 / 字体变化时才重新平衡；当前行翻转不参与，
        // 避免每次换行都重新排版整首歌词。
        // 用「当前行样式」平衡：这样换行点在行成为当前行（轻微放大）后不变。
        final balanceStyle = baseStyle.copyWith(
          fontSize:
              widget.currentFontSize ?? widget.fontSize * kActiveLineFontScale,
          fontWeight: widget.fontWeight,
        );
        final balanceKey = (
          groups: widget.groups,
          width: balanceWidth,
          style: balanceStyle,
          textScaler: textScaler,
        );
        if (_balanceKey != balanceKey) {
          _balanceKey = balanceKey;
          _balanced = [
            for (final group in widget.groups)
              balanceLyricLine(
                group,
                maxWidth: balanceWidth,
                style: balanceStyle,
                textScaler: textScaler,
              ),
          ];
          _lineCache.clear();
        }
        final balanced = _balanced!;
        // 行高列表按需重算：位置 tick（~20Hz）不改变行高，只有「当前行翻转 /
        // 滚动目标变化 / 分组 / 宽度 / 样式 / 点击可用性」变化时才重算。
        final heightsKey = (
          groups: widget.groups,
          balanced: balanced,
          width: maxWidth,
          fontSize: widget.fontSize,
          lineHeight: widget.lineHeight,
          showTranslation: widget.showTranslation,
          showRomanization: widget.showRomanization,
          fontWeight: widget.fontWeight,
          currentFontSize: widget.currentFontSize,
          inactiveFontWeight: widget.inactiveFontWeight,
          baseStyle: baseStyle,
          textScaler: textScaler,
          index: index,
          scrollIndex: scrollIndex,
          hasSeek: widget.onSeek != null,
        );
        if (_heightsKey != heightsKey) {
          _heightsKey = heightsKey;
          _heights = <double>[
            for (var i = 0; i < widget.groups.length; i++)
              _rowHeight(
                widget.groups[i],
                balanced[i],
                // 滚动目标行按「即将成为当前行」的样式度量（轻微放大 / 译文），
                // 提前滚动后开唱时正好居中，不会因行高变大而偏移。
                i == index || i == scrollIndex,
                maxWidth,
                baseStyle,
                textScaler,
              ),
          ];
          // 当前行翻转 / 配置变化：非当前行的缓存实例一律作废。
          _lineCache.clear();
        }
        final heights = _heights!;
        // 目标偏移始终更新：用户手动浏览期间也跟随播放进度移动，
        // 3 秒后恢复跟随时直接滚到最新位置。
        final anchor = scrollIndex < 0 ? 0 : scrollIndex;
        final followOffset = _offsetFor(anchor, heights, constraints.maxHeight);
        _followOffset = followOffset;
        final targetChanged = scrollIndex != _scrollIndex;
        _scrollIndex = scrollIndex;
        if (!_userScrolling && targetChanged) {
          _scrollToOffset(followOffset);
        }
        final half = constraints.maxHeight / 2;
        final pad = half - widget.lineHeight / 2;
        final viewH = constraints.maxHeight.isFinite
            ? constraints.maxHeight
            : 0.0;
        // 逐行渐隐（零离屏层）：在视口坐标系里按行块外缘取 alpha，
        // 部分越出视口的行直接隐藏（见 [lyricsRowEdgeAlpha]）。
        final fadeEdges = widget.fadeEdges;
        Widget buildList() => NotificationListener<ScrollNotification>(
          onNotification: (notification) {
            // 滚轮弹簧 / 拖拽都会更新用户滚动方向；程序化 animateTo 不会。
            if (notification is UserScrollNotification) {
              if (notification.direction == ScrollDirection.idle) {
                _endUserScroll();
              } else {
                _beginUserScroll();
              }
            } else if (notification is ScrollEndNotification) {
              _endUserScroll();
            }
            return false;
          },
          child: ScrollConfiguration(
            behavior: const _NoScrollbarBehavior(),
            child: ListView.builder(
              controller: _controller,
              padding: EdgeInsets.symmetric(vertical: pad < 0 ? 0 : pad),
              itemCount: widget.groups.length,
              // 不设固定 itemExtent：长行换行后行高可变（对齐 AMLL）。
              itemBuilder: (context, i) {
                // 非当前行：命中缓存则返回同一实例——Element 对 identical
                // widget 直接短路，位置 tick（~20Hz）不再重建/重绘这些行。
                // 逐行渐隐时行透明度随滚动变化，必须按当前偏移重建可见行。
                if (!fadeEdges && i != index) {
                  final cached = _lineCache[i];
                  if (cached != null) return cached;
                }
                final group = widget.groups[i];
                final line = _Line(
                  group: group,
                  line: balanced[i],
                  isCurrent: i == index,
                  positionMs: widget.positionMs,
                  fontSize: widget.fontSize,
                  lineHeight: widget.lineHeight,
                  playedColor: widget.playedColor,
                  unplayedColor: widget.unplayedColor,
                  showTranslation: widget.showTranslation,
                  showRomanization: widget.showRomanization,
                  fontWeight: widget.fontWeight,
                  currentFontSize: widget.currentFontSize,
                  inactiveFontWeight: widget.inactiveFontWeight,
                  inactiveScale: widget.inactiveScale,
                  unplayedAlpha: widget.unplayedAlpha,
                  textAlign: widget.textAlign,
                  onTap: widget.onSeek == null
                      ? null
                      : () => widget.onSeek!(group.original.timeMs),
                );
                if (!fadeEdges) {
                  if (i != index) _lineCache[i] = line;
                  return line;
                }
                return _fadedLine(
                  i,
                  line,
                  heights,
                  pad,
                  viewH,
                );
              },
            ),
          ),
        );
        // 逐行渐隐已乘进每行透明度；不再套外层 ShaderMask（会叠两次，且每帧
        // 多一次面积级离屏层）。行透明度随滚动偏移变化 → 用 ListenableBuilder
        // 监听滚动并重建 ListView（新 delegate 会重建已挂载的可见行）。
        if (!fadeEdges) return buildList();
        return ClipRect(
          child: ListenableBuilder(
            listenable: _controller,
            builder: (context, _) => buildList(),
          ),
        );
      },
    );
  }

  /// 逐行渐隐包装：按当前滚动偏移算行块在视口内的上下缘，乘进行透明度。
  ///
  /// 部分越出视口的行直接返回空占位（不画被硬切一半的字形）；完整进入
  /// 视口后再按 [lyricsRowEdgeAlpha] 的曲线淡入/淡出。
  Widget _fadedLine(
    int i,
    Widget line,
    List<double> heights,
    double pad,
    double viewH,
  ) {
    // 与 ListView 的 padding 口径一致（负留白按 0 处理）。
    var top = pad < 0 ? 0.0 : pad;
    for (var k = 0; k < i; k++) {
      top += heights[k];
    }
    // 行与行之间按实测行高堆叠；当前偏移只在顶部留白里扣掉。
    final scroll = _controller.hasClients ? _controller.position.pixels : 0.0;
    final rowTop = top - scroll;
    final bottom = rowTop + heights[i];
    final alpha = lyricsRowEdgeAlpha(
      top: rowTop,
      bottom: bottom,
      viewHeight: viewH,
      edgeFade: true,
    );
    if (alpha <= 0.002) {
      return SizedBox(height: heights[i]);
    }
    return Opacity(opacity: alpha.clamp(0.0, 1.0), child: line);
  }

  /// 目标行居中所需的滚动偏移（含 ListView 顶部对称留白）。
  double _offsetFor(int index, List<double> heights, double viewH) {
    var acc = 0.0;
    for (var i = 0; i < index && i < heights.length; i++) {
      acc += heights[i];
    }
    final pad = math.max(0.0, viewH / 2 - widget.lineHeight / 2);
    final center =
        pad + acc + (index < heights.length ? heights[index] / 2 : 0.0);
    return math.max(0.0, center - viewH / 2);
  }
}

/// 由播放位置求「滚动目标行」：当前行之后 500ms 内将要开始的行。
///
/// 与 [lyricIndexAt]（高亮行）分离：高亮严格按时间，滚动提前。
/// 无歌词返回 -1；首句之前锚定第 0 行。
int lyricScrollIndexAt(List<LyricGroup> groups, int positionMs) {
  if (groups.isEmpty) return -1;
  final current = lyricIndexAt(groups, positionMs);
  if (current < 0) return 0;
  for (var i = current + 1; i < groups.length; i++) {
    final start = groups[i].original.timeMs;
    // 同时间的背景行 / 重复行不推进滚动目标。
    if (start <= positionMs) continue;
    return start - positionMs <= kLyricsScrollPrerollMs ? i : current;
  }
  return current;
}
