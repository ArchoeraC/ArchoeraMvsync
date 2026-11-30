// ArchoeraMvsync UI
// Copyright (C) 2026 Archoera && BetaStudio2
// SPDX-License-Identifier: AGPL-3.0-or-later

/// NT 歌曲评论模型（对齐原项目 `@shared/types/comment` 的
/// MusicCommentItem / MusicCommentPage 子集）。
library;

/// 内联表情（正文占位符 → 图片 URL）。
class CommentEmote {
  const CommentEmote({required this.placeholder, required this.url});

  /// 正文中出现的标记文本（如 `[doge]`）。
  final String placeholder;
  final String url;
}

/// 评论配图；宽高未知时为 0（展示层按 1:1 占位）。
class CommentImage {
  const CommentImage({required this.url, this.width = 0, this.height = 0});

  final String url;
  final int width;
  final int height;
}

/// 单条歌曲评论。
class NeteaseComment {
  const NeteaseComment({
    required this.id,
    required this.userName,
    required this.text,
    this.userId,
    this.avatar,
    this.time,
    this.location,
    this.likedCount = 0,
    this.replyTotal = 0,
    this.reply = const [],
    this.canDelete = false,
    this.replyToName,
    this.liked = false,
    this.level,
    this.emotes = const [],
    this.images = const [],
  });

  final String id;
  final String? userId;
  final String userName;
  final String? avatar;

  /// 评论正文。
  final String text;

  /// 评论时间戳（毫秒）。
  final int? time;

  /// IP 属地（如「浙江」）。
  final String? location;
  final int likedCount;

  /// 回复数（仅楼中楼计数）。
  final int replyTotal;

  /// 被回复的引用内容（beReplied，仅展示引用）。
  final List<NeteaseComment> reply;

  /// 是否可删除（服务端按当前登录用户 / 管理员判定）。
  final bool canDelete;

  /// 被回复者昵称（楼内回复项）。
  final String? replyToName;

  /// 当前账号是否已点赞（支持点赞的平台才有意义）。
  final bool liked;

  /// 用户等级（BL 的 `level_info.current_level`）；null/0 = 未知。
  final int? level;

  /// 正文内联表情（占位符 → 图片）。
  final List<CommentEmote> emotes;

  /// 评论配图。
  final List<CommentImage> images;
}

/// 歌曲评论分页。
class NeteaseCommentPage {
  const NeteaseCommentPage({
    required this.list,
    required this.total,
    required this.page,
    required this.limit,
  });

  final List<NeteaseComment> list;
  final int total;
  final int page;
  final int limit;

  bool get hasMore => page * limit < total && list.isNotEmpty;
}
