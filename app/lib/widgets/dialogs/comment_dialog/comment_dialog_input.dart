// ArchoeraMvsync UI
// Copyright (C) 2026 Archoera && BetaStudio2
// SPDX-License-Identifier: AGPL-3.0-or-later

part of '../comment_dialog.dart';

class _CommentInputBar extends StatelessWidget {
  const _CommentInputBar({
    required this.controller,
    required this.focusNode,
    required this.sending,
    required this.theme,
    required this.scheme,
    required this.l10n,
    required this.onSend,
    this.replyToName,
    this.onCancelReply,
  });

  final TextEditingController controller;
  final FocusNode focusNode;
  final bool sending;
  final ThemeData theme;
  final ColorScheme scheme;
  final AppLocalizations l10n;
  final Future<void> Function() onSend;

  /// 非空 = 正在回复该用户（顶部显示「回复 @昵称」条）。
  final String? replyToName;
  final VoidCallback? onCancelReply;

  @override
  Widget build(BuildContext context) {
    final replyTo = replyToName;
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 8, 16, 12),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          if (replyTo != null && replyTo.isNotEmpty)
            Padding(
              padding: const EdgeInsets.only(bottom: 6),
              child: Row(
                children: [
                  Icon(EtaIcons.chatOutline, size: 15, color: scheme.primary),
                  const SizedBox(width: 6),
                  Expanded(
                    child: Text(
                      l10n.commentReplyTo(user: replyTo),
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: theme.textTheme.bodySmall?.copyWith(
                        color: scheme.primary,
                      ),
                    ),
                  ),
                  SStateLayer(
                    onTap: onCancelReply,
                    borderRadius: BorderRadius.circular(14),
                    stateColor: scheme.onSurfaceVariant,
                    excludeFromSemantics: true,
                    child: Padding(
                      padding: const EdgeInsets.all(4),
                      child: Icon(
                        EtaIcons.close,
                        size: 16,
                        color: scheme.onSurfaceVariant,
                      ),
                    ),
                  ),
                ],
              ),
            ),
          Row(
            children: [
              Expanded(
                child: TextField(
                  controller: controller,
                  focusNode: focusNode,
                  enabled: !sending,
                  maxLength: 500,
                  style: theme.textTheme.bodyMedium,
                  decoration: InputDecoration(
                    hintText: l10n.commentInputHint,
                    hintStyle: theme.textTheme.bodyMedium?.copyWith(
                      color: scheme.onSurfaceVariant,
                    ),
                    counterText: '',
                    isDense: true,
                    filled: true,
                    fillColor: scheme.surface.withValues(alpha: 0.6),
                    contentPadding: const EdgeInsets.symmetric(
                      horizontal: 12,
                      vertical: 10,
                    ),
                    border: OutlineInputBorder(
                      borderRadius: BorderRadius.circular(10),
                      borderSide: BorderSide.none,
                    ),
                  ),
                  textInputAction: TextInputAction.send,
                  onSubmitted: (_) => onSend(),
                ),
              ),
              const SizedBox(width: 8),
              IconButton.filled(
                tooltip: l10n.commentSend,
                onPressed: sending ? null : onSend,
                icon: sending
                    ? const SizedBox(
                        width: 16,
                        height: 16,
                        child: CircularProgressIndicator(strokeWidth: 2),
                      )
                    : const Icon(EtaIcons.sendPlane, size: 18),
              ),
            ],
          ),
        ],
      ),
    );
  }
}

class _CommentSpinner extends StatelessWidget {
  const _CommentSpinner();

  @override
  Widget build(BuildContext context) {
    return const Center(
      child: SizedBox(
        width: 28,
        height: 28,
        child: CircularProgressIndicator(strokeWidth: 2.5),
      ),
    );
  }
}

/// 点赞按钮：`onTap` 为 null 时只会读展示计数（计数为 0 则不渲染）。
class _LikeButton extends StatelessWidget {
  const _LikeButton({
    required this.count,
    required this.liked,
    required this.theme,
    required this.scheme,
    this.onTap,
  });

  final int count;
  final bool liked;
  final ThemeData theme;
  final ColorScheme scheme;
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) {
    if (onTap == null && count <= 0) return const SizedBox.shrink();
    final color = liked ? scheme.primary : scheme.onSurfaceVariant;
    final content = Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        Icon(EtaIcons.thumbUpOutline, size: 13, color: color),
        const SizedBox(width: 3),
        Text(
          '$count',
          style: theme.textTheme.bodySmall?.copyWith(color: color),
        ),
      ],
    );
    if (onTap == null) return content;
    return SStateLayer(
      onTap: onTap,
      borderRadius: BorderRadius.circular(6),
      excludeFromSemantics: true,
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 4, vertical: 2),
        child: content,
      ),
    );
  }
}

/// 楼层 / 回复右侧的「回复 · 删除」图标操作（回调为 null 时不渲染）。
class _TileActions extends StatelessWidget {
  const _TileActions({
    required this.l10n,
    required this.scheme,
    this.onReply,
    this.onDelete,
  });

  final AppLocalizations l10n;
  final ColorScheme scheme;
  final VoidCallback? onReply;
  final VoidCallback? onDelete;

  @override
  Widget build(BuildContext context) {
    if (onReply == null && onDelete == null) return const SizedBox.shrink();
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        if (onReply != null)
          _CommentIconAction(
            tooltip: l10n.commentReply,
            icon: EtaIcons.chatOutline,
            color: scheme.onSurfaceVariant,
            onTap: onReply!,
          ),
        if (onDelete != null)
          _CommentIconAction(
            tooltip: l10n.commonDelete,
            icon: EtaIcons.deleteOutline,
            color: scheme.onSurfaceVariant,
            onTap: onDelete!,
          ),
      ],
    );
  }
}

class _CommentIconAction extends StatelessWidget {
  const _CommentIconAction({
    required this.tooltip,
    required this.icon,
    required this.color,
    required this.onTap,
  });

  final String tooltip;
  final IconData icon;
  final Color color;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    return IconButton(
      tooltip: tooltip,
      onPressed: onTap,
      icon: Icon(icon, size: 16, color: color),
      visualDensity: VisualDensity.compact,
      padding: EdgeInsets.zero,
      constraints: const BoxConstraints(minWidth: 28, minHeight: 28),
    );
  }
}

class _EmptyHint extends StatelessWidget {
  const _EmptyHint({required this.icon, required this.text});

  final IconData icon;
  final String text;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Center(
      child: Column(
        mainAxisAlignment: MainAxisAlignment.center,
        children: [
          Icon(
            icon,
            size: 40,
            color: scheme.onSurfaceVariant.withValues(alpha: 0.5),
          ),
          const SizedBox(height: 10),
          Text(
            text,
            style: Theme.of(context).textTheme.bodySmall
                ?.copyWith(color: scheme.onSurfaceVariant),
          ),
        ],
      ),
    );
  }
}
