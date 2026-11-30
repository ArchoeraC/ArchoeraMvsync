// ArchoeraMvsync UI
// Copyright (C) 2026 Archoera && BetaStudio2
// SPDX-License-Identifier: AGPL-3.0-or-later

part of '../comment_dialog.dart';

extension _CommentDialogView on _CommentDialogState {
  Widget _buildCommentDialog(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final l10n = context.l10n;

    return Dialog(
      insetPadding: const EdgeInsets.symmetric(horizontal: 32, vertical: 28),
      backgroundColor: Colors.transparent,
      surfaceTintColor: Colors.transparent,
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16)),
      clipBehavior: Clip.antiAlias,
      child: GlassDialogSurface(
        radius: BorderRadius.circular(16),
        color: scheme.surfaceContainer,
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 560, maxHeight: 560),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              _CommentDialogHeader(
                trackTitle: widget.track.title,
                total: _page?.total,
                l10n: l10n,
              ),
              // 「热门 / 最新」两 Tab 仅对有该能力的平台显示（NT、QM）。
              if (_platform.supportsHot)
                Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 20),
                  child: SSegmented<bool>(
                    options: [
                      SSegmentedOption(true, l10n.commentHot),
                      SSegmentedOption(false, l10n.commentLatest),
                    ],
                    selected: _hot,
                    onChanged: _switchTab,
                  ),
                ),
              const SizedBox(height: 8),
              const Divider(height: 1),
              Expanded(child: _buildListArea(scheme, l10n)),
              if (_canSend && _songId != null)
                _CommentInputBar(
                  controller: _input,
                  focusNode: _inputFocus,
                  sending: _sending,
                  replyToName: _replyTo?.userName,
                  onCancelReply: _cancelReply,
                  theme: theme,
                  scheme: scheme,
                  l10n: l10n,
                  onSend: _send,
                ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _buildListArea(ColorScheme scheme, AppLocalizations l10n) {
    final theme = Theme.of(context);
    final page = _page;
    final list = page?.list ?? const <NeteaseComment>[];
    final hasMore = _songId != null && page != null && page.hasMore;
    if (_songId == null) {
      if (_failed) {
        return _EmptyHint(
          icon: EtaIcons.cloudOutline,
          text: l10n.commentNotFound(platform: _platform.label(l10n)),
        );
      }
      return const _CommentSpinner();
    }
    if (list.isEmpty) {
      return _loading
          ? const _CommentSpinner()
          : _EmptyHint(icon: EtaIcons.messageOutline, text: l10n.commentEmpty);
    }
    return ListView.separated(
      controller: _scroll,
      padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 12),
      itemCount: list.length + (_loading || hasMore ? 1 : 0),
      separatorBuilder: (_, _) => const Divider(height: 1, indent: 48),
      itemBuilder: (context, index) {
        if (index >= list.length) {
          return Padding(
            padding: const EdgeInsets.symmetric(vertical: 16),
            child: Center(
              child: _loading
                  ? const SizedBox(
                      width: 22,
                      height: 22,
                      child: CircularProgressIndicator(strokeWidth: 2),
                    )
                  : Text(
                      l10n.commonNoMore,
                      style: theme.textTheme.bodySmall?.copyWith(
                        color: scheme.onSurfaceVariant,
                      ),
                    ),
            ),
          );
        }
        final item = list[index];
        return _CommentTile(
          comment: item,
          // 能力由适配器声明：不具备的平台传 null → 通用模板自动隐藏入口。
          onReply: _platform.supportsReply ? _startReply : null,
          onDelete: _platform.supportsDelete ? _deleteComment : null,
          onLike: _platform.supportsLike ? _toggleLike : null,
          isLiked: _isLiked,
          likeCountOf: _likeCount,
          extraReplies: _extraReplies[item.id] ?? const [],
          repliesLoading: _replyLoading.contains(item.id),
          remainingReplies: _remainingReplies(item),
          onLoadReplies: _platform.supportsReplyPaging
              ? () => _loadReplies(item)
              : null,
          renderReplies: _platform.expandsReplies,
        );
      },
    );
  }
}
