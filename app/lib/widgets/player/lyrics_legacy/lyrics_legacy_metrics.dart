// ArchoeraMvsync UI
// Copyright (C) 2026 Archoera && BetaStudio2
// SPDX-License-Identifier: AGPL-3.0-or-later

part of '../lyrics_legacy.dart';

extension _LyricsLegacyMetrics on _LyricsLegacyState {
  /// 单行渲染高度：先查有界缓存（同文本 / 样式 / 宽度 / 文本缩放下高度
  /// 不变），未命中再实测。缓存仅存放结果，不改变任何布局语义。
  double _rowHeight(
    LyricGroup g,
    BalancedLyric line,
    bool isCurrent,
    double maxWidth,
    TextStyle base,
    TextScaler textScaler,
  ) {
    final key = _LyricsRowHeightKey(
      text: line.text,
      // 仅当前行使用翻译/音译；其余行归一为 null 以提升命中率。
      translation: isCurrent ? g.translation : null,
      romaji: isCurrent ? g.romaji : null,
      isCurrent: isCurrent,
      fontSize: widget.fontSize,
      lineHeight: widget.lineHeight,
      maxWidth: maxWidth,
      showTranslation: widget.showTranslation,
      showRomanization: widget.showRomanization,
      fontWeight: widget.fontWeight,
      currentFontSize: widget.currentFontSize,
      inactiveFontWeight: widget.inactiveFontWeight,
      baseStyle: base,
      textScaler: textScaler,
    );
    final cached = _rowHeightCache.remove(key);
    if (cached != null) {
      _rowHeightCache[key] = cached; // 命中 → 移到末尾（最近使用）。
      return cached;
    }
    final height = _measureRowHeight(
      g,
      line,
      isCurrent,
      maxWidth,
      base,
      textScaler,
    );
    if (_rowHeightCache.length >= _kLyricsRowHeightCacheMax) {
      _rowHeightCache.remove(_rowHeightCache.keys.first); // 淘汰最旧一项。
    }
    _rowHeightCache[key] = height;
    return height;
  }

  /// 实测单行渲染高度：主行（当前行放大加粗）+（当前行）翻译小字 + 竖直
  /// 内边距，且不小于设置行高 [LyricsLegacy.lineHeight]。与 [_Line] 的布局结构
  /// 保持一致，保证滚动定位精确。
  double _measureRowHeight(
    LyricGroup g,
    BalancedLyric line,
    bool isCurrent,
    double maxWidth,
    TextStyle base,
    TextScaler textScaler,
  ) {
    final fs = isCurrent
        ? (widget.currentFontSize ?? widget.fontSize * kActiveLineFontScale)
        : widget.fontSize;
    final main = TextPainter(
      text: TextSpan(
        text: line.text,
        style: base.copyWith(
          fontSize: fs,
          fontWeight: isCurrent ? widget.fontWeight : widget.inactiveFontWeight,
        ),
      ),
      textDirection: TextDirection.ltr,
      textAlign: widget.textAlign,
      textScaler: textScaler,
    )..layout(maxWidth: maxWidth);
    var h = main.height;
    main.dispose();
    if (isCurrent &&
        widget.showTranslation &&
        (g.translation?.isNotEmpty ?? false)) {
      final sub = TextPainter(
        text: TextSpan(
          text: g.translation!,
          style: base.copyWith(
            fontSize: math.max(9.0, widget.fontSize * kTranslationFontScale),
            height: 1.2,
          ),
        ),
        textDirection: TextDirection.ltr,
        textAlign: TextAlign.center,
        textScaler: textScaler,
      )..layout(maxWidth: maxWidth);
      h += math.max(2, widget.fontSize * kMainTranslationGapEm) + sub.height;
      sub.dispose();
    }
    if (isCurrent &&
        widget.showRomanization &&
        (g.romaji?.isNotEmpty ?? false)) {
      final sub = TextPainter(
        text: TextSpan(
          text: g.romaji!,
          style: base.copyWith(
            fontSize: math.max(9.0, widget.fontSize * kTranslationFontScale),
            height: 1.2,
          ),
        ),
        textDirection: TextDirection.ltr,
        textAlign: TextAlign.center,
        textScaler: textScaler,
      )..layout(maxWidth: maxWidth);
      h += math.max(2, widget.fontSize * kMainTranslationGapEm) + sub.height;
      sub.dispose();
    }
    return math.max(widget.lineHeight, h + 4); // + Container 竖直内边距
  }
}

/// [_rowHeight] 缓存容量上限（简单有界，避免歌词行数很大时无界增长）。
const int _kLyricsRowHeightCacheMax = 256;

/// [_rowHeight] 的缓存键：仅包含会影响实测高度的输入（文本 / 翻译 /
/// 是否当前行 / 字号 / 行高 / 可用宽度 / 是否显示翻译 / 默认字体样式 /
/// 文本缩放）。任一输入变化即键失配，等价于失效重算。
@immutable
class _LyricsRowHeightKey {
  const _LyricsRowHeightKey({
    required this.text,
    required this.translation,
    required this.romaji,
    required this.isCurrent,
    required this.fontSize,
    required this.lineHeight,
    required this.maxWidth,
    required this.showTranslation,
    required this.showRomanization,
    required this.fontWeight,
    required this.currentFontSize,
    required this.inactiveFontWeight,
    required this.baseStyle,
    required this.textScaler,
  });

  final String text;
  final String? translation;
  final String? romaji;
  final bool isCurrent;
  final double fontSize;
  final double lineHeight;
  final double maxWidth;
  final bool showTranslation;
  final bool showRomanization;
  final FontWeight fontWeight;
  final double? currentFontSize;
  final FontWeight inactiveFontWeight;
  final TextStyle baseStyle;
  final TextScaler textScaler;

  @override
  bool operator ==(Object other) {
    if (identical(this, other)) return true;
    return other is _LyricsRowHeightKey &&
        other.text == text &&
        other.translation == translation &&
        other.romaji == romaji &&
        other.isCurrent == isCurrent &&
        other.fontSize == fontSize &&
        other.lineHeight == lineHeight &&
        other.maxWidth == maxWidth &&
        other.showTranslation == showTranslation &&
        other.showRomanization == showRomanization &&
        other.fontWeight == fontWeight &&
        other.currentFontSize == currentFontSize &&
        other.inactiveFontWeight == inactiveFontWeight &&
        other.baseStyle == baseStyle &&
        other.textScaler == textScaler;
  }

  @override
  int get hashCode => Object.hash(
    text,
    translation,
    romaji,
    isCurrent,
    fontSize,
    lineHeight,
    maxWidth,
    showTranslation,
    showRomanization,
    fontWeight,
    currentFontSize,
    inactiveFontWeight,
    baseStyle,
    textScaler,
  );
}
