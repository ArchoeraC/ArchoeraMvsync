// ArchoeraMvsync UI
// Copyright (C) 2026 Archoera && BetaStudio2
// SPDX-License-Identifier: AGPL-3.0-or-later

part of '../comment_dialog.dart';

/// 评论时间文案（楼层与回复共用）。
String _commentTimeText(AppLocalizations l10n, int? t) {
  if (t == null) return '';
  final dt = DateTime.fromMillisecondsSinceEpoch(t);
  final now = DateTime.now();
  final sameDay =
      dt.year == now.year && dt.month == now.month && dt.day == now.day;
  final hh = dt.hour.toString().padLeft(2, '0');
  final mm = dt.minute.toString().padLeft(2, '0');
  if (sameDay) return '$hh:$mm';
  return l10n.commentTimeFormat(day: dt.day, month: dt.month, time: '$hh:$mm');
}

/// 「时间 · 属地」元信息（空项自动省略）。
String _commentMeta(AppLocalizations l10n, NeteaseComment c) {
  final location = c.location;
  return [
    _commentTimeText(l10n, c.time),
    if (location != null && location.isNotEmpty) location,
  ].where((s) => s.isNotEmpty).join(' · ');
}

class _CommentTile extends StatelessWidget {
  const _CommentTile({
    required this.comment,
    this.onReply,
    this.onDelete,
    this.onLike,
    this.isLiked,
    this.likeCountOf,
    this.extraReplies = const [],
    this.onLoadReplies,
    this.repliesLoading = false,
    this.remainingReplies = 0,
    this.renderReplies = false,
  });

  final NeteaseComment comment;

  /// 回复回调；null = 隐藏回复入口。
  final void Function(NeteaseComment)? onReply;

  /// 删除回调；null = 隐藏删除入口；单个条目还须 [NeteaseComment.canDelete]。
  final void Function(NeteaseComment)? onDelete;

  /// 点赞回调；null = 只读展示点赞数（不具备点赞能力的平台）。
  final void Function(NeteaseComment)? onLike;

  /// 当前账号是否已点赞（服务端值 + 本地乐观更新）。
  final bool Function(NeteaseComment)? isLiked;

  /// 展示用点赞数（含本地乐观更新）。
  final int Function(NeteaseComment)? likeCountOf;

  /// 额外加载的楼内回复（接口预览之外的页）。
  final List<NeteaseComment> extraReplies;

  /// 「展开更多回复」回调；null = 不提供该入口。
  final VoidCallback? onLoadReplies;

  /// 是否正在加载楼内回复。
  final bool repliesLoading;

  /// 还有多少条楼内回复未加载。
  final int remainingReplies;

  /// true = 展开全部楼内回复并带操作；false = 只展示第一条引用（旧样式）。
  final bool renderReplies;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final l10n = context.l10n;
    final replies = <NeteaseComment>[...comment.reply, ...extraReplies];
    final reply = replies.isEmpty ? null : replies.first;
    final meta = _commentMeta(l10n, comment);

    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 10),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          _Avatar(avatar: comment.avatar, name: comment.userName),
          const SizedBox(width: 10),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  children: [
                    Expanded(
                      child: Text(
                        comment.userName,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: theme.textTheme.bodySmall?.copyWith(
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                    ),
                    if (comment.level != null && comment.level! > 0) ...[
                      const SizedBox(width: 4),
                      _LevelBadge(level: comment.level!, scheme: scheme),
                    ],
                    _LikeButton(
                      count: likeCountOf?.call(comment) ?? comment.likedCount,
                      liked: isLiked?.call(comment) ?? comment.liked,
                      onTap: onLike == null ? null : () => onLike!(comment),
                      scheme: scheme,
                      theme: theme,
                    ),
                    _TileActions(
                      l10n: l10n,
                      scheme: scheme,
                      onReply: onReply == null ? null : () => onReply!(comment),
                      onDelete: (onDelete != null && comment.canDelete)
                          ? () => onDelete!(comment)
                          : null,
                    ),
                  ],
                ),
                if (meta.isNotEmpty)
                  Padding(
                    padding: const EdgeInsets.only(top: 2),
                    child: Text(
                      meta,
                      style: theme.textTheme.bodySmall?.copyWith(
                        fontSize: 11.5,
                        color: scheme.onSurfaceVariant.withValues(alpha: 0.7),
                      ),
                    ),
                  ),
                const SizedBox(height: 4),
                _CommentBody(
                  text: comment.text,
                  emotes: comment.emotes,
                  images: comment.images,
                  style: theme.textTheme.bodyMedium?.copyWith(height: 1.4),
                ),
                if (renderReplies && replies.isNotEmpty)
                  Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      for (final r in replies)
                        _ReplyTile(
                          reply: r,
                          onReply: onReply,
                          onDelete: onDelete,
                          onLike: onLike,
                          isLiked: isLiked,
                          likeCountOf: likeCountOf,
                        ),
                      if (onLoadReplies != null && remainingReplies > 0)
                        Padding(
                          padding: const EdgeInsets.only(top: 4),
                          child: TextButton(
                            onPressed: repliesLoading ? null : onLoadReplies,
                            style: TextButton.styleFrom(
                              padding: const EdgeInsets.symmetric(
                                horizontal: 6,
                                vertical: 2,
                              ),
                              minimumSize: Size.zero,
                              tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                              textStyle: theme.textTheme.bodySmall,
                            ),
                            child: Text(
                              repliesLoading
                                  ? l10n.commonLoading
                                  : l10n.commentMoreReplies(
                                      count: remainingReplies,
                                    ),
                            ),
                          ),
                        ),
                    ],
                  )
                else if (reply != null)
                  Container(
                    margin: const EdgeInsets.only(top: 6),
                    padding: const EdgeInsets.symmetric(
                      horizontal: 8,
                      vertical: 6,
                    ),
                    decoration: BoxDecoration(
                      color: scheme.surface.withValues(alpha: 0.6),
                      borderRadius: BorderRadius.circular(6),
                    ),
                    child: Text(
                      l10n.commentReplyFormat(
                        text: reply.text,
                        user: reply.userName,
                      ),
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                      style: theme.textTheme.bodySmall?.copyWith(
                        fontSize: 12,
                        color: scheme.onSurfaceVariant,
                      ),
                    ),
                  ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}

/// 楼内回复条目（展开样式；含回复 / 删除入口）。
class _ReplyTile extends StatelessWidget {
  const _ReplyTile({
    required this.reply,
    this.onReply,
    this.onDelete,
    this.onLike,
    this.isLiked,
    this.likeCountOf,
  });

  final NeteaseComment reply;
  final void Function(NeteaseComment)? onReply;
  final void Function(NeteaseComment)? onDelete;
  final void Function(NeteaseComment)? onLike;
  final bool Function(NeteaseComment)? isLiked;
  final int Function(NeteaseComment)? likeCountOf;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final l10n = context.l10n;
    final meta = _commentMeta(l10n, reply);
    final replyTo = reply.replyToName;
    return Container(
      margin: const EdgeInsets.only(top: 6),
      padding: const EdgeInsets.fromLTRB(10, 6, 4, 8),
      decoration: BoxDecoration(
        color: scheme.surface.withValues(alpha: 0.6),
        borderRadius: BorderRadius.circular(6),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Expanded(
                child: Text.rich(
                  TextSpan(
                    children: [
                      TextSpan(
                        text: reply.userName,
                        style: theme.textTheme.bodySmall?.copyWith(
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                      if (replyTo != null && replyTo.isNotEmpty)
                        TextSpan(
                          text: '  ${l10n.commentReplyTo(user: replyTo)}',
                          style: theme.textTheme.bodySmall?.copyWith(
                            fontSize: 11.5,
                            color: scheme.onSurfaceVariant,
                          ),
                        ),
                    ],
                  ),
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                ),
              ),
              if (reply.level != null && reply.level! > 0) ...[
                const SizedBox(width: 4),
                _LevelBadge(level: reply.level!, scheme: scheme),
              ],
              _LikeButton(
                count: likeCountOf?.call(reply) ?? reply.likedCount,
                liked: isLiked?.call(reply) ?? reply.liked,
                onTap: onLike == null ? null : () => onLike!(reply),
                scheme: scheme,
                theme: theme,
              ),
              _TileActions(
                l10n: l10n,
                scheme: scheme,
                onReply: onReply == null ? null : () => onReply!(reply),
                onDelete: (onDelete != null && reply.canDelete)
                    ? () => onDelete!(reply)
                    : null,
              ),
            ],
          ),
          if (meta.isNotEmpty)
            Padding(
              padding: const EdgeInsets.only(top: 2, right: 6),
              child: Text(
                meta,
                style: theme.textTheme.bodySmall?.copyWith(
                  fontSize: 11,
                  color: scheme.onSurfaceVariant.withValues(alpha: 0.7),
                ),
              ),
            ),
          const SizedBox(height: 2),
          Padding(
            padding: const EdgeInsets.only(right: 6),
            child: _CommentBody(
              text: reply.text,
              emotes: reply.emotes,
              images: reply.images,
              style: theme.textTheme.bodySmall?.copyWith(
                fontSize: 12.5,
                height: 1.35,
              ),
              emoteSize: 18,
            ),
          ),
        ],
      ),
    );
  }
}
