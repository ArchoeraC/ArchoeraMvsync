// ArchoeraMvsync UI
// Copyright (C) 2026 Archoera && BetaStudio2
// SPDX-License-Identifier: AGPL-3.0-or-later

part of '../../player_page.dart';

class _PlayerBottomOverlay extends StatelessWidget {
  const _PlayerBottomOverlay({
    required this.controlsVisible,
    required this.theme,
    required this.dragMs,
    required this.buffering,
    required this.hasSource,
    required this.hasContent,
    required this.hasQueue,
    required this.canLike,
    required this.canComment,
    required this.liked,
    required this.current,
    required this.shuffle,
    required this.repeatMode,
    required this.playing,
    required this.showProgressLyric,
    required this.showSpectrum,
    required this.onDragChanged,
    required this.onSeekEnd,
    required this.onToggleLike,
    required this.onShowComments,
  });

  final bool controlsVisible;

  final ThemeData theme;
  final double? dragMs;
  final bool buffering;
  final bool hasSource;
  final bool hasContent;
  final bool hasQueue;
  final bool canLike;
  final bool canComment;
  final bool liked;
  final Track? current;
  final bool shuffle;
  final String repeatMode;
  final bool playing;
  final bool showProgressLyric;

  /// 频谱是否落在底栏（共享横向频谱槽）；false 时只保留同高占位，
  /// 避免封面环绕/不支持的落点让底栏高度跳动。
  final bool showSpectrum;
  final ValueChanged<double?> onDragChanged;
  final ValueChanged<double> onSeekEnd;
  final ValueChanged<Track> onToggleLike;
  final VoidCallback onShowComments;

  @override
  Widget build(BuildContext context) {
    return Stack(
      clipBehavior: Clip.none,
      alignment: Alignment.bottomCenter,
      children: [
        if (showSpectrum)
          AnimatedOpacity(
            opacity: controlsVisible ? 0.4 : 1,
            duration: animDuration(context, const Duration(milliseconds: 300)),
            curve: Curves.easeOut,
            child: RepaintBoundary(
              child: SizedBox(
                width: double.infinity,
                height: 90,
                child: SpectrumView(height: 90),
              ),
            ),
          )
        else
          const SizedBox(width: double.infinity, height: 90),
        AnimatedOpacity(
          opacity: controlsVisible ? 1 : 0,
          duration: animDuration(context, const Duration(milliseconds: 300)),
          curve: Curves.easeOut,
          child: IgnorePointer(
            ignoring: !controlsVisible,
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                // 进度行/当前歌词行每 50ms 随位置重绘：各自独立重绘层，避免
                // 带动顶栏/控制行等兄弟节点一起重放光栅化（对齐播放条做法）。
                if (showProgressLyric)
                  RepaintBoundary(child: _ProgressLyric(dragMs: dragMs)),
                RepaintBoundary(
                  child: PlaybackProgressSlider(
                    showTimes: true,
                    textStyle: theme.textTheme.bodySmall,
                    dragMs: dragMs,
                    buffering: buffering,
                    enabled: hasSource,
                    onDragChanged: onDragChanged,
                    onSeekEnd: onSeekEnd,
                  ),
                ),
                const SizedBox(height: 4),
                Padding(
                  padding: const EdgeInsets.only(bottom: 8),
                  child: PlayerControlsRow(
                    hasContent: hasContent,
                    hasQueue: hasQueue,
                    canLike: canLike,
                    canComment: canComment,
                    liked: liked,
                    current: current,
                    shuffle: shuffle,
                    repeatMode: repeatMode,
                    playing: playing,
                    buffering: buffering,
                    onToggleLike: onToggleLike,
                    onShowComments: onShowComments,
                  ),
                ),
              ],
            ),
          ),
        ),
      ],
    );
  }
}

/// 进度条上方的当前歌词行（强迫症：`showProgressLyric`）。
///
/// 独立 Consumer 订阅位置与歌词，避免 50ms 位置更新带动整个播放页重建。
class _ProgressLyric extends ConsumerWidget {
  const _ProgressLyric({this.dragMs});

  /// 拖动进度条中的目标位置（毫秒）；null = 跟随播放器实时位置。
  ///
  /// 拖动时跟随手指（对齐 AMLL：拖动进度条时高亮跟着走），与全屏歌词墙一致。
  final double? dragMs;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final theme = Theme.of(context);
    final pos = ref.watch(
      playbackProvider.select((s) => s.position.inMilliseconds),
    );
    final groups =
        ref.watch(currentLyricsProvider).value ?? const <LyricGroup>[];
    if (groups.isEmpty) return const SizedBox.shrink();
    final i = lyricIndexAt(groups, dragMs?.round() ?? pos);
    if (i < 0 || i >= groups.length) return const SizedBox.shrink();
    final text = groups[i].original.text;
    if (text.trim().isEmpty) return const SizedBox.shrink();
    return Padding(
      padding: const EdgeInsets.only(bottom: 2),
      child: Text(
        text,
        textAlign: TextAlign.center,
        maxLines: 1,
        overflow: TextOverflow.ellipsis,
        style: theme.textTheme.bodySmall?.copyWith(
          color: theme.colorScheme.primary,
          fontWeight: FontWeight.w600,
        ),
      ),
    );
  }
}
