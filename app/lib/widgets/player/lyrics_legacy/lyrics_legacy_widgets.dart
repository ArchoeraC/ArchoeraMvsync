// ArchoeraMvsync UI
// Copyright (C) 2026 Archoera && BetaStudio2
// SPDX-License-Identifier: AGPL-3.0-or-later

part of '../lyrics_legacy.dart';

class _Line extends StatelessWidget {
  const _Line({
    required this.group,
    required this.line,
    required this.isCurrent,
    required this.positionMs,
    required this.fontSize,
    required this.lineHeight,
    this.playedColor,
    this.unplayedColor,
    this.showTranslation = true,
    this.showRomanization = false,
    this.fontWeight = FontWeight.w600,
    this.currentFontSize,
    this.inactiveFontWeight = FontWeight.w400,
    this.inactiveScale = 1.0,
    this.unplayedAlpha = 0.35,
    this.textAlign = TextAlign.center,
    this.onTap,
  });

  final LyricGroup group;

  /// 平衡换行后的显示内容（含逐字片段；未平衡时与 [group] 原文一致）。
  final BalancedLyric line;
  final bool isCurrent;
  final int positionMs;
  final double fontSize;
  final double lineHeight;
  final Color? playedColor;
  final Color? unplayedColor;
  final bool showTranslation;
  final bool showRomanization;
  final FontWeight fontWeight;
  final double? currentFontSize;
  final FontWeight inactiveFontWeight;
  final double inactiveScale;
  final double unplayedAlpha;
  final TextAlign textAlign;
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final lineColor = playedColor ?? scheme.primary;
    final dimColor = (unplayedColor ?? scheme.onSurfaceVariant).withValues(
      alpha: unplayedAlpha,
    );

    final original = isCurrent && (line.fragments?.isNotEmpty ?? false)
        ? _KaraokeLineText(
            group: group,
            line: line,
            positionMs: positionMs,
            played: lineColor,
            textAlign: textAlign,
          )
        : Text(line.text, textAlign: textAlign);
    final translation =
        (isCurrent && showTranslation && group.translation != null)
        ? Text(
            group.translation!,
            textAlign: textAlign,
            style: TextStyle(
              fontSize: math.max(9.0, fontSize * kTranslationFontScale),
              height: 1.2,
              color: lineColor.withValues(alpha: 0.75),
            ),
          )
        : null;
    final romanization = (isCurrent && showRomanization && group.romaji != null)
        ? Text(
            group.romaji!,
            textAlign: textAlign,
            style: TextStyle(
              fontSize: math.max(9.0, fontSize * kTranslationFontScale),
              height: 1.2,
              color: lineColor.withValues(alpha: 0.6),
            ),
          )
        : null;

    return MouseRegion(
      cursor: onTap == null
          ? SystemMouseCursors.basic
          : SystemMouseCursors.click,
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTap: onTap,
        child: AnimatedDefaultTextStyle(
          // 与 `lyric-dom` 的行激活 / 失活过渡同量级（250ms 左右）：
          // 颜色、字重、字号一起缓动，换行时不再有整行瞬切。
          duration: animDuration(context, const Duration(milliseconds: 260)),
          curve: Curves.easeOutCubic,
          style: isCurrent
              ? TextStyle(
                  fontSize: currentFontSize ?? fontSize * kActiveLineFontScale,
                  fontWeight: fontWeight,
                  color: lineColor,
                )
              : TextStyle(
                  fontSize: fontSize,
                  fontWeight: inactiveFontWeight,
                  color: dimColor,
                ),
          child: AnimatedScale(
            duration: animDuration(context, const Duration(milliseconds: 260)),
            curve: Curves.easeOutCubic,
            // 左/右对齐时以对应边为缩放原点，避免文字整体向内缩。
            alignment: switch (textAlign) {
              TextAlign.left || TextAlign.start => Alignment.centerLeft,
              TextAlign.right || TextAlign.end => Alignment.centerRight,
              _ => Alignment.center,
            },
            scale: isCurrent ? 1.0 : inactiveScale,
            child: Container(
              alignment: textAlign == TextAlign.left
                  ? Alignment.centerLeft
                  : textAlign == TextAlign.right
                  ? Alignment.centerRight
                  : Alignment.center,
              // 固定行高改为最小行高：长行换行后可自然增高，不再截断。
              constraints: BoxConstraints(minHeight: lineHeight),
              padding: const EdgeInsets.symmetric(vertical: 2),
              child: Column(
                mainAxisAlignment: MainAxisAlignment.center,
                mainAxisSize: MainAxisSize.min,
                // TextAlign 只作用于单个 Text 内部；原文/音译/翻译跨行排列时
                // 还要让 Column 的交叉轴跟随同一方向，否则译文仍会居中。
                crossAxisAlignment: textAlign == TextAlign.left
                    ? CrossAxisAlignment.start
                    : textAlign == TextAlign.right
                    ? CrossAxisAlignment.end
                    : CrossAxisAlignment.center,
                children: [
                  original,
                  if (romanization != null) ...[
                    SizedBox(
                      height: math.max(2, fontSize * kMainTranslationGapEm),
                    ),
                    romanization,
                  ],
                  if (translation != null) ...[
                    SizedBox(
                      height: math.max(2, fontSize * kMainTranslationGapEm),
                    ),
                    translation,
                  ],
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}

class _EmptyLyrics extends StatelessWidget {
  const _EmptyLyrics();

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Center(
      child: Text(
        context.l10n.commonNoLyrics,
        style: TextStyle(
          fontSize: 13,
          color: scheme.onSurfaceVariant.withValues(alpha: 0.5),
        ),
      ),
    );
  }
}

class _NoScrollbarBehavior extends ScrollBehavior {
  const _NoScrollbarBehavior();

  @override
  Widget buildScrollbar(
    BuildContext context,
    Widget child,
    ScrollableDetails details,
  ) {
    return child;
  }
}
