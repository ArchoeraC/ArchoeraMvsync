// ArchoeraMvsync UI
// Copyright (C) 2026 Archoera && BetaStudio2
// SPDX-License-Identifier: AGPL-3.0-or-later

/// 歌曲评论「平台注册表」。
///
/// 评论弹窗（[CommentDialog]）是**通用模板**：只面向本文件的
/// [CommentPlatform] 接口，不含任何具体平台分支。新增一个音源的评论支持 =
/// 实现一个 [CommentPlatform] 并放进 [_registry]，再由
/// `SourcePlatform.comments` 暴露；弹窗无需改动。
///
/// 能力一律用能力位声明（默认关闭，平台按需覆写）：
/// - 读取：`supportsHot`、`expandsReplies`、`supportsReplyPaging` +
///   `fetchReplies`；
/// - 写入：`supportsSend` / `supportsReply` / `supportsDelete` /
///   `supportsLike`；
/// - 约束与文案：`maxLength`；写失败时各适配器把平台错误码映射成
///   [CommentOperationException]（消息已本地化，弹窗原样 toast）。
///
/// 每个适配器负责该源差异：目标 id 解析（含「需要登录」时的引导）、分页拉取、
/// 写操作、平台展示名（未找到评论 / 需登录提示）。
library;

import 'package:material_ui/material_ui.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../l10n/generated/app_localizations.dart';
import '../../l10n/l10n.dart';
import '../../apis/bilibili/core/request.dart'
    show BilibiliApiException, BilibiliErrorKind;
import '../../apis/bilibili/core/types.dart' show BilibiliComment;
import '../../apis/bilibili/modules/reply_write.dart'
    show kBilibiliCommentMaxLength;
import '../../services/kugou/kugou_api.dart';
import '../../services/netease/comment.dart';
import '../../services/netease/netease_api.dart';
import '../../services/netease/track.dart';
import '../../stores/providers.dart';
import '../common/toast.dart';
import 'bilibili_login_dialog.dart';
import 'netease_login_dialog.dart';
import 'platform_adapter_registry.dart';
import 'qqmusic_login_dialog.dart';

/// 平台操作的可直接展示异常（消息已本地化）。弹窗原样 toast，不再套「发送失败：」。
class CommentOperationException implements Exception {
  CommentOperationException(this.message);

  final String message;

  @override
  String toString() => message;
}

/// 单个音源的评论适配器。新增平台实现本类并注册即可。
abstract class CommentPlatform {
  /// 平台标识（与 `Track.source` 对齐）。
  String get source;

  /// 平台展示名（未找到评论 / 需登录提示用；本地化）。
  String label(AppLocalizations l10n);

  /// 是否提供「热门 / 最新」两 Tab（NT、QM）。
  bool get supportsHot => false;

  /// 是否支持发表评论（如 NT）。
  bool get supportsSend => false;

  /// 是否支持回复。
  bool get supportsReply => false;

  /// 是否支持删除。
  bool get supportsDelete => false;

  /// 是否支持点赞 / 取消点赞。
  bool get supportsLike => false;

  /// 是否把楼内回复展开为独立条目并带操作。false = 只展示第一条引用。
  bool get expandsReplies => false;

  /// 是否支持「展开更多楼内回复」（按评论分页拉取）。
  bool get supportsReplyPaging => false;

  /// 解析评论目标 id；null = 不可评论（弹窗显示「未找到」）。
  Future<String?> resolveTarget(
    BuildContext context,
    WidgetRef ref,
    Track track,
  );

  /// 拉取一页评论。
  Future<NeteaseCommentPage> fetchPage(
    WidgetRef ref,
    String targetId, {
    required bool hot,
    required int page,
  });

  /// 发表 / 回复（仅 [supportsSend]）；返回 false = 未发送（未登录等，已自行提示）。
  Future<bool> send(
    BuildContext context,
    WidgetRef ref,
    String targetId,
    String content, {
    String? parentId,
  }) async => false;

  /// 删除（仅 [supportsDelete]）；false = 未提交（未登录等，适配器已自行提示）。
  Future<bool> delete(
    BuildContext context,
    WidgetRef ref,
    String targetId,
    String commentId,
  ) async => false;

  /// 点赞 / 取消点赞（仅 [supportsLike]）；false = 未提交（未登录等，已提示）。
  Future<bool> like(
    BuildContext context,
    WidgetRef ref,
    String targetId,
    String commentId, {
    required bool liked,
  }) async => false;

  /// 拉取楼内回复的下一页（仅 [supportsReplyPaging]）。
  Future<List<NeteaseComment>> fetchReplies(
    WidgetRef ref,
    String targetId,
    String commentId, {
    required int page,
  }) async => const [];

  /// 单条评论字符上限；0 = 平台不限制（弹窗仅做本地提示）。
  int get maxLength => 0;
}

/// 按 `Track.source` 取适配器；未注册源回退 NT（历史行为：异源走 NT 云搜索匹配）。
CommentPlatform commentPlatformFor(String source) => _registry.resolve(source);

final PlatformAdapterRegistry<CommentPlatform> _registry =
    PlatformAdapterRegistry<CommentPlatform>(
      adapters: <CommentPlatform>[
        _NeteaseCommentPlatform(),
        _KugouCommentPlatform(),
        _QqCommentPlatform(),
        _KuwoCommentPlatform(),
        _BilibiliCommentPlatform(),
      ],
      keyOf: (p) => p.source,
      fallbackKey: 'netease',
    );

// ── KW ─────────────────────────────────────────────────────────────────

/// 酷我评论适配器：只有「读取」（官方只开放了 `ncomment.com.s` 的拉取，
/// 发表 / 回复 / 点赞 / 删除都没有可用入口），因此写能力位保持默认关闭。
class _KuwoCommentPlatform extends CommentPlatform {
  @override
  String get source => 'kuwo';

  @override
  String label(AppLocalizations l10n) => l10n.brandKuwo;

  @override
  Future<String?> resolveTarget(
    BuildContext context,
    WidgetRef ref,
    Track track,
  ) async {
    final rid = track.kuwo?.rid ?? (track.source == 'kuwo' ? track.id : '');
    return rid.isEmpty ? null : rid;
  }

  @override
  Future<NeteaseCommentPage> fetchPage(
    WidgetRef ref,
    String targetId, {
    required bool hot,
    required int page,
  }) => ref
      .read(kuwoApiProvider)
      .commentPage(targetId, hot: hot, page: page);
}

// ── NT ─────────────────────────────────────────────────────────────────

class _NeteaseCommentPlatform extends CommentPlatform {
  @override
  String get source => 'netease';

  @override
  String label(AppLocalizations l10n) => l10n.brandNetease;

  @override
  bool get supportsHot => true;

  @override
  bool get supportsSend => true;

  @override
  Future<String?> resolveTarget(
    BuildContext context,
    WidgetRef ref,
    Track track,
  ) => ref.read(neteaseApiProvider).findNeteaseCommentId(track);

  @override
  Future<NeteaseCommentPage> fetchPage(
    WidgetRef ref,
    String targetId, {
    required bool hot,
    required int page,
  }) {
    final api = ref.read(neteaseApiProvider);
    return hot
        ? api.songHotComments(targetId, page: page)
        : api.songComments(targetId, page: page);
  }

  @override
  Future<bool> send(
    BuildContext context,
    WidgetRef ref,
    String targetId,
    String content, {
    String? parentId,
  }) async {
    final l10n = context.l10n;
    if (ref.read(neteaseAuthProvider) == null) {
      toast(l10n.commentLoginRequired(platform: l10n.brandNetease));
      await showNeteaseLoginDialog(context);
      return false;
    }
    try {
      await ref.read(neteaseApiProvider).sendComment(targetId, content);
      return true;
    } on NeteaseApiError catch (e) {
      // 505：重复内容，直接用更贴切的文案。
      if (e.body?['code'] == 505) {
        throw CommentOperationException(l10n.commentDuplicate);
      }
      rethrow;
    }
  }
}

// ── KG ─────────────────────────────────────────────────────────────────

/// KG 评论 → 通用展示模型（字段与 [NeteaseComment] 对齐）。
NeteaseComment _kgToTile(KugouComment c) => NeteaseComment(
  id: c.id,
  userName: c.userName,
  avatar: c.avatar,
  text: c.text,
  location: c.location,
  likedCount: c.likedCount,
  replyTotal: c.replyTotal,
  time: c.timeMs,
  reply: c.reply.map(_kgToTile).toList(),
);

class _KugouCommentPlatform extends CommentPlatform {
  @override
  String get source => 'kugou';

  @override
  String label(AppLocalizations l10n) => l10n.brandKugou;

  @override
  Future<String?> resolveTarget(
    BuildContext context,
    WidgetRef ref,
    Track track,
  ) async {
    final hash = track.kugou?.hash;
    return (hash == null || hash.isEmpty) ? null : hash;
  }

  @override
  Future<NeteaseCommentPage> fetchPage(
    WidgetRef ref,
    String targetId, {
    required bool hot,
    required int page,
  }) async {
    final kp = await ref
        .read(kugouApiProvider)
        .songComments(targetId, page: page);
    return NeteaseCommentPage(
      list: kp.list.map(_kgToTile).toList(),
      total: kp.total,
      page: kp.page,
      limit: kp.limit,
    );
  }
}

// ── QM ─────────────────────────────────────────────────────────────────

class _QqCommentPlatform extends CommentPlatform {
  @override
  String get source => 'qqmusic';

  @override
  String label(AppLocalizations l10n) => l10n.platformQQMusic;

  @override
  bool get supportsHot => true;

  @override
  Future<String?> resolveTarget(
    BuildContext context,
    WidgetRef ref,
    Track track,
  ) async {
    final mid = track.qqmusic?.mid.isNotEmpty == true
        ? track.qqmusic!.mid
        : track.id;
    if (mid.isEmpty) return null;
    // 官方读取需登录态：未登录先引导，取消则视为不可评论。
    if (!ref.read(qqMusicApiProvider).isLoggedIn) {
      final ok = await showQqMusicLoginDialog(context);
      if (ok != true) return null;
    }
    return mid;
  }

  @override
  Future<NeteaseCommentPage> fetchPage(
    WidgetRef ref,
    String targetId, {
    required bool hot,
    required int page,
  }) =>
      ref.read(qqMusicApiProvider).songComments(targetId, page: page, hot: hot);
}

// ── Bilibili ───────────────────────────────────────────────────────────

/// B 站评论 → 通用展示模型（[selfMid] 用于判定「自己的评论可删除」）。
NeteaseComment _biliToTile(
  BilibiliComment c, {
  String? selfMid,
  Map<String, String>? names,
}) => NeteaseComment(
  id: c.id,
  userName: c.userName,
  avatar: c.avatar,
  text: c.text,
  location: c.location,
  likedCount: c.likedCount,
  replyTotal: c.replyTotal,
  time: c.timeMs,
  userId: c.userId,
  liked: c.liked,
  canDelete: selfMid != null && c.userId == selfMid,
  replyToName: names?[c.parentId],
  level: c.level,
  emotes: [
    for (final e in c.emotes)
      CommentEmote(placeholder: e.placeholder, url: e.url),
  ],
  images: [
    for (final i in c.images)
      CommentImage(url: i.url, width: i.width, height: i.height),
  ],
  reply: [
    for (final r in c.replies) _biliToTile(r, selfMid: selfMid, names: names),
  ],
);

class _BilibiliCommentPlatform extends CommentPlatform {
  @override
  String get source => 'bilibili';

  @override
  String label(AppLocalizations l10n) => l10n.brandBilibili;

  /// 热门 / 最新分别走 `mode=3` / `mode=2`。
  @override
  bool get supportsHot => true;

  /// 写操作需要网页登录态（SESSDATA + bili_jct）。
  @override
  bool get supportsSend => true;

  @override
  bool get supportsReply => true;

  @override
  bool get supportsDelete => true;

  @override
  bool get supportsLike => true;

  /// BL 的 `replies` 是真实楼内评论（带 rpid），展开后才能继续回复 / 点赞。
  @override
  bool get expandsReplies => true;

  /// 主楼只给前几条楼内回复，其余按「根评论」分页补拉。
  @override
  bool get supportsReplyPaging => true;

  @override
  int get maxLength => kBilibiliCommentMaxLength;

  /// 评论接口是游标分页：缓存每页返回的 next 供下一页使用。
  final Map<String, int> _nextCursor = {};

  /// 评论 id → 根评论 id：楼中楼回复必须带 root，否则会挂到错误楼层。
  final Map<String, String> _replyRoots = {};

  /// [_replyRoots] 所属的视频（切视频时清掉，避免跨视频无限增长）。
  String? _replyRootTarget;

  static String _key(String targetId, bool hot) =>
      '$targetId:${hot ? 'hot' : 'latest'}';

  @override
  Future<String?> resolveTarget(
    BuildContext context,
    WidgetRef ref,
    Track track,
  ) => ref.read(bilibiliApiProvider).commentTarget(track);

  @override
  Future<NeteaseCommentPage> fetchPage(
    WidgetRef ref,
    String targetId, {
    required bool hot,
    required int page,
  }) async {
    final key = _key(targetId, hot);
    if (page <= 1) _nextCursor.remove(key);
    if (page <= 1 && _replyRootTarget != targetId) {
      _replyRoots.clear();
      _replyRootTarget = targetId;
    }
    final next = page <= 1 ? 0 : _nextCursor[key];
    if (next == null) {
      return NeteaseCommentPage(
        list: const [],
        total: 0,
        page: page,
        limit: 20,
      );
    }
    final api = ref.read(bilibiliApiProvider);
    final result = await api.videoComments(targetId, hot: hot, next: next);
    final cursor = result.next;
    if (cursor == null) {
      _nextCursor.remove(key);
    } else {
      _nextCursor[key] = cursor;
    }
    // 记住「评论 id → 根评论 id」与昵称，供回复引用与楼中楼定位使用。
    final names = <String, String>{};
    void remember(BilibiliComment c, String? root) {
      names[c.id] = c.userName;
      if (root != null) _replyRoots[c.id] = c.rootId ?? root;
      for (final reply in c.replies) {
        remember(reply, root ?? c.id);
      }
    }

    for (final c in result.list) {
      remember(c, null);
    }
    final selfMid = api.profile?.mid;
    return NeteaseCommentPage(
      list: [
        for (final c in result.list)
          _biliToTile(c, selfMid: selfMid, names: names),
      ],
      total: result.total,
      page: page,
      limit: 20,
    );
  }

  /// 楼内回复下一页：按根评论分页，返回的回复同样登记 root 映射。
  @override
  Future<List<NeteaseComment>> fetchReplies(
    WidgetRef ref,
    String targetId,
    String commentId, {
    required int page,
  }) async {
    final api = ref.read(bilibiliApiProvider);
    final result = await api.videoCommentReplies(
      targetId,
      root: commentId,
      page: page,
    );
    final names = <String, String>{};
    void remember(BilibiliComment c) {
      names[c.id] = c.userName;
      _replyRoots[c.id] = commentId;
      for (final reply in c.replies) {
        remember(reply);
      }
    }

    for (final c in result.list) {
      remember(c);
    }
    final selfMid = api.profile?.mid;
    return [
      for (final c in result.list)
        _biliToTile(c, selfMid: selfMid, names: names),
    ];
  }

  /// 未登录先提示并引导扫码登录；false = 本次未提交（不要改动本地状态）。
  Future<bool> _ensureLogin(BuildContext context, WidgetRef ref) async {
    if (ref.read(bilibiliApiProvider).canComment) return true;
    final l10n = context.l10n;
    toast(l10n.commentLoginRequired(platform: l10n.brandBilibili));
    await showBilibiliLoginDialog(context);
    return false;
  }

  /// 写接口失败 → 可直接展示的文案；null = 交给通用「发送失败：{msg}」。
  String? _writeErrorMessage(BuildContext context, BilibiliApiException e) {
    final l10n = context.l10n;
    if (e.kind == BilibiliErrorKind.authRequired) {
      return l10n.commentLoginRequired(platform: l10n.brandBilibili);
    }
    if (e.kind == BilibiliErrorKind.verificationRequired) {
      return l10n.bilibiliVerificationRequired;
    }
    if (e.kind == BilibiliErrorKind.rateLimited) {
      return l10n.bilibiliRateLimited;
    }
    return switch (e.code) {
      12002 || 12061 => l10n.commentClosed,
      12051 => l10n.commentTooFrequent,
      -404 || 12006 => l10n.commentNotFoundOrDeleted,
      12004 || -102 || -111 => l10n.commentPermissionDenied,
      _ => null,
    };
  }

  /// 写操作统一骨架：登录门槛 → 调接口 → 平台错误映射为可展示文案。
  ///
  /// 返回 false = 本次未提交（未登录且用户未完成登录），调用方不得改动本地
  /// 状态；成功返回 true。三个写接口（发表 / 删除 / 点赞）共用本骨架。
  Future<bool> _write(
    BuildContext context,
    WidgetRef ref,
    Future<void> Function() action,
  ) async {
    if (!await _ensureLogin(context, ref)) return false;
    try {
      await action();
      return true;
    } on BilibiliApiException catch (e) {
      if (!context.mounted) rethrow;
      final message = _writeErrorMessage(context, e);
      if (message != null) throw CommentOperationException(message);
      rethrow;
    }
  }

  @override
  Future<bool> send(
    BuildContext context,
    WidgetRef ref,
    String targetId,
    String content, {
    String? parentId,
  }) {
    final parent = parentId;
    final root = parent == null ? null : (_replyRoots[parent] ?? parent);
    return _write(
      context,
      ref,
      () => ref
          .read(bilibiliApiProvider)
          .sendComment(targetId, content, root: root, parent: parent),
    );
  }

  @override
  Future<bool> delete(
    BuildContext context,
    WidgetRef ref,
    String targetId,
    String commentId,
  ) => _write(
    context,
    ref,
    () => ref.read(bilibiliApiProvider).deleteComment(targetId, commentId),
  );

  @override
  Future<bool> like(
    BuildContext context,
    WidgetRef ref,
    String targetId,
    String commentId, {
    required bool liked,
  }) => _write(
    context,
    ref,
    () => ref
        .read(bilibiliApiProvider)
        .setCommentLiked(targetId, commentId, liked: liked),
  );
}
