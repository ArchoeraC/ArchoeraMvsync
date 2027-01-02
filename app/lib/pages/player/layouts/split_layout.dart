// ArchoeraMvsync UI
// Copyright (C) 2026 Archoera && BetaStudio2
// SPDX-License-Identifier: AGPL-3.0-or-later

/// 默认布局：封面 + 歌词左右分栏（宽度按 `coverLyricRatio`）。
///
/// 与加入布局注册表之前逐像素一致：封面卡片按左栏比例居中（无歌词时自动
/// 居中位移），右侧歌词槽负责滑入/滑出与卸载。
library;

import 'dart:math' as math;

import 'package:material_ui/material_ui.dart';

import '../../../widgets/common/anim.dart';
import '../../../widgets/player/cover_switcher.dart';
import '../../../widgets/player/player_cover.dart';
import '../../../widgets/player/player_lyrics_block.dart';
import '../../../widgets/player/player_lyrics_slot.dart';
import '../../../widgets/player/player_shared_elements.dart';
import 'player_layout.dart';

class SplitPlayerLayout extends PlayerLayout {
  const SplitPlayerLayout();

  static const String layoutId = 'default';

  @override
  String get id => layoutId;

  @override
  Widget buildBody(BuildContext context, PlayerLayoutContext c) {
    return LayoutBuilder(
      builder: (context, box) {
        if (c.isVertical) return _buildVertical(context, c, box);
        // 歌词字号/行高按窗口高度自适应（与布局无关）。
        final lyricScale = _lyricScale(context);
        final coverByWidth = box.maxWidth * c.coverLyricRatio * 0.85;
        final coverByHeight = box.maxHeight * 0.5;
        final size =
            (coverByWidth < coverByHeight ? coverByWidth : coverByHeight).clamp(
              180.0,
              520.0,
            );
        // 无歌词时封面自动居中。
        final coverCentered =
            c.autoCenterCover && !(c.showLyrics && c.hasLyrics);
        final coverBlock = PlayerCoverBlock(
          size: size,
          current: c.current,
          hasContent: c.hasContent,
          title: c.title,
          subtitle: c.subtitle,
          playing: c.playing,
          pulse: c.coverPulse,
          beatStrength: c.beatStrength,
          l10n: c.l10n,
          spectrumOnCover: c.spectrumOnCover,
          coverBoundaryKey: c.sharedKeys[PlayerSharedElement.cover],
          infoBoundaryKey: c.sharedKeys[PlayerSharedElement.info],
        );
        // 歌词块由 PlayerLyricsSlot 管理显隐/滑入滑出（进入动画结束后才挂载，
        // 对齐原版 lyricMounted；关闭时向下滑出并在动画结束后卸载）。
        return RepaintBoundary(
          child: Stack(
            clipBehavior: Clip.none,
            children: [
              // 封面列：有歌词时占左侧 `coverLyricRatio`；无歌词且自动居中时
              // 整列平移到页面中心。用 [AnimatedAlign] 声明对齐方式，不写死
              // 位移比例——`coverLyricRatio` 改变或窗口尺寸变化都能正确居中
              // （对齐 SPlayer `translateX(calc(50vw - 50%))` 的语义）。
              Positioned.fill(
                child: AnimatedAlign(
                  alignment: coverCentered
                      ? Alignment.center
                      : Alignment.centerLeft,
                  duration: animDuration(
                    context,
                    const Duration(milliseconds: 600),
                  ),
                  curve: kPlayerLayoutTransitionCurve,
                  child: SizedBox(
                    width: box.maxWidth * c.coverLyricRatio,
                    height: box.maxHeight,
                    child: Align(
                      alignment: Alignment.center,
                      child: RepaintBoundary(
                        child: CoverSwitcher(
                          coverKey: c.coverKey,
                          style: c.transitionStyle,
                          next: c.slideNext,
                          child: coverBlock,
                        ),
                      ),
                    ),
                  ),
                ),
              ),
              Positioned(
                top: 0,
                bottom: 0,
                right: 0,
                width: box.maxWidth * (1 - c.coverLyricRatio),
                child: PlayerLyricsSlot(
                  visible: c.showLyrics,
                  enabled: c.contentMounted && c.hasLyrics,
                  builder: (context) => Padding(
                    padding: const EdgeInsets.only(right: 64),
                    child: PlayerSharedElementBoundary(
                      kind: PlayerSharedElement.lyrics,
                      boundaryKey: c.sharedKeys[PlayerSharedElement.lyrics],
                      child: PlayerLyricsBlock(
                        hasLyrics: c.hasLyrics,
                        lyricScale: lyricScale,
                        textAlign: lyricsAlign,
                        fadeEdges: true,
                        onSeek: c.onSeekLyric,
                        dragMs: c.dragMs,
                      ),
                    ),
                  ),
                ),
              ),
            ],
          ),
        );
      },
    );
  }

  /// 竖向（竖屏 / 纵向受限窗口）：封面在上、歌词在下。
  ///
  /// `coverLyricRatio` 在竖向语义下改作上下高度占比（仍限制 0.30–0.60）；
  /// 无歌词且开启自动居中时封面块在整个主体内居中，切回歌词时落回上部。
  Widget _buildVertical(
    BuildContext context,
    PlayerLayoutContext c,
    BoxConstraints box,
  ) {
    final lyricScale = _lyricScale(context);
    final lyricsVisible = c.showLyrics && c.hasLyrics;
    final coverRegion = _verticalCoverRegion(box.maxHeight, c.coverLyricRatio);
    final coverSize = _verticalCoverSize(box.maxWidth, coverRegion);
    final coverCentered = c.autoCenterCover && !lyricsVisible;
    final coverBlock = PlayerCoverBlock(
      size: coverSize,
      current: c.current,
      hasContent: c.hasContent,
      title: c.title,
      subtitle: c.subtitle,
      playing: c.playing,
      pulse: c.coverPulse,
      beatStrength: c.beatStrength,
      l10n: c.l10n,
      spectrumOnCover: c.spectrumOnCover,
      coverBoundaryKey: c.sharedKeys[PlayerSharedElement.cover],
      infoBoundaryKey: c.sharedKeys[PlayerSharedElement.info],
    );
    return RepaintBoundary(
      child: Stack(
        clipBehavior: Clip.none,
        children: [
          Positioned.fill(
            child: AnimatedAlign(
              alignment: coverCentered ? Alignment.center : Alignment.topCenter,
              duration: animDuration(
                context,
                const Duration(milliseconds: 600),
              ),
              curve: kPlayerLayoutTransitionCurve,
              child: SizedBox(
                width: box.maxWidth,
                height: coverRegion,
                child: Align(
                  alignment: Alignment.center,
                  child: RepaintBoundary(
                    child: CoverSwitcher(
                      coverKey: c.coverKey,
                      style: c.transitionStyle,
                      next: c.slideNext,
                      child: coverBlock,
                    ),
                  ),
                ),
              ),
            ),
          ),
          Positioned(
            top: coverRegion,
            left: 0,
            right: 0,
            bottom: 0,
            child: PlayerLyricsSlot(
              visible: c.showLyrics,
              enabled: c.contentMounted && c.hasLyrics,
              builder: (context) => Padding(
                padding: const EdgeInsets.symmetric(horizontal: 8),
                child: PlayerSharedElementBoundary(
                  kind: PlayerSharedElement.lyrics,
                  boundaryKey: c.sharedKeys[PlayerSharedElement.lyrics],
                  child: PlayerLyricsBlock(
                    hasLyrics: c.hasLyrics,
                    lyricScale: lyricScale,
                    textAlign: lyricsAlign,
                    fadeEdges: true,
                    onSeek: c.onSeekLyric,
                    dragMs: c.dragMs,
                  ),
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }

  static double _lyricScale(BuildContext context) =>
      (MediaQuery.sizeOf(context).height / 1080).clamp(0.85, 1.6);

  static double _verticalCoverRegion(double bodyHeight, double ratio) {
    final maxRegion = bodyHeight * 0.62;
    final minRegion = math.min(160.0, maxRegion);
    return (bodyHeight * ratio.clamp(0.30, 0.60)).clamp(minRegion, maxRegion);
  }

  static double _verticalCoverSize(double maxWidth, double coverRegion) {
    // 封面块含标题/副标题约 82px；按可用宽度 72% 与上方区域剩余高度取小。
    final byWidth = (maxWidth * 0.72).clamp(96.0, 420.0);
    final byHeight = (coverRegion - 82).clamp(72.0, 420.0);
    return math.min(byWidth, byHeight);
  }
}
