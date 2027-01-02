// ArchoeraMvsync UI
// Copyright (C) 2026 Archoera && BetaStudio2
// SPDX-License-Identifier: AGPL-3.0-or-later

part of '../comment_dialog.dart';

class _CommentDialogHeader extends StatelessWidget {
  const _CommentDialogHeader({
    required this.trackTitle,
    required this.l10n,
    this.total,
  });

  final String trackTitle;
  final AppLocalizations l10n;

  /// 评论总数（未知时为 null）。
  final int? total;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    return Padding(
      padding: const EdgeInsets.fromLTRB(20, 16, 12, 4),
      child: Row(
        children: [
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  l10n.commentTitle,
                  style: theme.textTheme.titleMedium?.copyWith(
                    fontWeight: FontWeight.w700,
                  ),
                ),
                const SizedBox(height: 2),
                Text(
                  trackTitle,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: theme.textTheme.bodySmall?.copyWith(
                    color: scheme.onSurfaceVariant,
                  ),
                ),
                if (total != null && total! > 0)
                  Padding(
                    padding: const EdgeInsets.only(top: 2),
                    child: Text(
                      l10n.commentTotal(count: total!),
                      style: theme.textTheme.bodySmall?.copyWith(
                        fontSize: 11,
                        color: scheme.onSurfaceVariant.withValues(alpha: 0.7),
                      ),
                    ),
                  ),
              ],
            ),
          ),
          IconButton(
            tooltip: l10n.commonClose,
            icon: const Icon(EtaIcons.close, size: 20),
            onPressed: () => Navigator.of(context).pop(),
          ),
        ],
      ),
    );
  }
}

/// 用户等级小标签（BL `level_info.current_level`）。
class _LevelBadge extends StatelessWidget {
  const _LevelBadge({required this.level, required this.scheme});

  final int level;
  final ColorScheme scheme;

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 4, vertical: 1),
      decoration: BoxDecoration(
        color: scheme.primary.withValues(alpha: 0.12),
        borderRadius: BorderRadius.circular(4),
      ),
      child: Text(
        'Lv$level',
        style: TextStyle(
          fontSize: 9,
          height: 1.2,
          fontWeight: FontWeight.w700,
          color: scheme.primary,
        ),
      ),
    );
  }
}

/// 评论正文：内联表情 + 配图；没有表情/配图时退化为普通富文本。
class _CommentBody extends StatelessWidget {
  const _CommentBody({
    required this.text,
    this.emotes = const [],
    this.images = const [],
    this.style,
    this.emoteSize = 20,
  });

  final String text;
  final List<CommentEmote> emotes;
  final List<CommentImage> images;
  final TextStyle? style;
  final double emoteSize;

  @override
  Widget build(BuildContext context) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text.rich(TextSpan(style: style, children: _spans())),
        if (images.isNotEmpty)
          Padding(
            padding: const EdgeInsets.only(top: 6),
            child: Wrap(
              spacing: 6,
              runSpacing: 6,
              children: [
                for (final image in images) _CommentThumb(image: image),
              ],
            ),
          ),
      ],
    );
  }

  /// 把正文里的 `[doge]` 占位符替换成内联小图；其余文本原样保留。
  List<InlineSpan> _spans() {
    if (emotes.isEmpty) return [TextSpan(text: text)];
    final urls = {for (final e in emotes) e.placeholder: e.url};
    final pattern = RegExp(urls.keys.map(RegExp.escape).join('|'));
    final spans = <InlineSpan>[];
    var index = 0;
    for (final match in pattern.allMatches(text)) {
      if (match.start > index) {
        spans.add(TextSpan(text: text.substring(index, match.start)));
      }
      final placeholder = match.group(0)!;
      final url = urls[placeholder];
      spans.add(
        WidgetSpan(
          alignment: PlaceholderAlignment.middle,
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 1),
            child: Image.network(
              url ?? '',
              width: emoteSize,
              height: emoteSize,
              headers: mediaHeadersForUrl(url ?? ''),
              errorBuilder: (_, _, _) => Text(placeholder, style: style),
            ),
          ),
        ),
      );
      index = match.end;
    }
    if (index < text.length) {
      spans.add(TextSpan(text: text.substring(index)));
    }
    return spans;
  }
}

/// 评论配图缩略图；点开查看大图。
class _CommentThumb extends StatelessWidget {
  const _CommentThumb({required this.image});

  final CommentImage image;

  @override
  Widget build(BuildContext context) {
    const maxWidth = 148.0;
    const maxHeight = 110.0;
    final ratioW = image.width > 0 ? image.width.toDouble() : 4;
    final ratioH = image.height > 0 ? image.height.toDouble() : 3;
    final k = (maxWidth / ratioW) < (maxHeight / ratioH)
        ? maxWidth / ratioW
        : maxHeight / ratioH;
    final width = (ratioW * k).clamp(48.0, maxWidth);
    final height = (ratioH * k).clamp(48.0, maxHeight);
    final scheme = Theme.of(context).colorScheme;
    return SStateLayer(
      onTap: () => _preview(context),
      borderRadius: BorderRadius.circular(6),
      stateColor: scheme.onSurface,
      excludeFromSemantics: true,
      child: ClipRRect(
        borderRadius: BorderRadius.circular(6),
        child: Image.network(
          image.url,
          width: width,
          height: height,
          fit: BoxFit.cover,
          headers: mediaHeadersForUrl(image.url),
          loadingBuilder: (context, child, progress) => progress == null
              ? child
              : Container(
                  width: width,
                  height: height,
                  color: scheme.surfaceContainerHighest,
                  child: const Center(
                    child: SizedBox(
                      width: 16,
                      height: 16,
                      child: CircularProgressIndicator(strokeWidth: 2),
                    ),
                  ),
                ),
          errorBuilder: (_, _, _) => Container(
            width: width,
            height: height,
            color: scheme.surfaceContainerHighest,
            child: Icon(Icons.broken_image_outlined, color: scheme.outline),
          ),
        ),
      ),
    );
  }

  void _preview(BuildContext context) {
    showDialog<void>(
      context: context,
      builder: (_) => Dialog(
        backgroundColor: Colors.transparent,
        insetPadding: const EdgeInsets.all(24),
        child: InteractiveViewer(
          maxScale: 4,
          child: Image.network(
            image.url,
            fit: BoxFit.contain,
            headers: mediaHeadersForUrl(image.url),
            errorBuilder: (_, _, _) => const SizedBox.shrink(),
          ),
        ),
      ),
    );
  }
}

class _Avatar extends StatelessWidget {
  const _Avatar({required this.avatar, required this.name});

  final String? avatar;
  final String name;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final radius = 18.0;
    final placeholder = CircleAvatar(
      radius: radius,
      backgroundColor: scheme.primaryContainer,
      child: Text(
        name.isNotEmpty ? name.characters.first : '?',
        style: TextStyle(
          fontSize: 13,
          color: scheme.primary,
          fontWeight: FontWeight.w600,
        ),
      ),
    );
    final url = avatar;
    if (url == null || url.isEmpty) return placeholder;
    final dpr = MediaQuery.devicePixelRatioOf(context);
    final avatarPx = (radius * 2 * dpr).round();
    final picUrl = withPicSize(url, 100);
    return ClipOval(
      child: Image.network(
        picUrl,
        width: radius * 2,
        height: radius * 2,
        fit: BoxFit.cover,
        cacheWidth: avatarPx,
        cacheHeight: avatarPx,
        headers: mediaHeadersForUrl(picUrl),
        errorBuilder: (_, _, _) => placeholder,
      ),
    );
  }
}
