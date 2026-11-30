// ArchoeraMvsync UI
// Copyright (C) 2026 Archoera && BetaStudio2
// SPDX-License-Identifier: AGPL-3.0-or-later

/// 评论平台注册表契约：源注册表与评论注册表一一对应、能力位默认关闭。
library;

import 'package:flutter_test/flutter_test.dart';

import 'package:archoera_mvsync/services/source/source_platform.dart';
import 'package:archoera_mvsync/widgets/dialogs/comment_platform.dart';

void main() {
  group('评论注册表', () {
    test('有评论的源与 CommentPlatform 注册表一一对应', () {
      for (final source in ['netease', 'kugou', 'qqmusic', 'bilibili']) {
        final platform = commentPlatformFor(source);
        expect(platform.source, source);
        expect(sourcePlatform(source).comments, same(platform));
      }
    });

    test('无评论能力的源不暴露适配器', () {
      expect(sourcePlatform('local').comments, isNull);
      expect(sourcePlatform('streaming').comments, isNull);
    });

    test('能力位默认关闭，只有实现的平台打开', () {
      final netease = commentPlatformFor('netease');
      final kugou = commentPlatformFor('kugou');
      final qq = commentPlatformFor('qqmusic');
      final bili = commentPlatformFor('bilibili');

      // KG 只读：写 / 点赞 / 删除 / 楼内分页全部关闭。
      expect(
        [
          kugou.supportsSend,
          kugou.supportsReply,
          kugou.supportsDelete,
          kugou.supportsLike,
          kugou.supportsReplyPaging,
        ],
        everyElement(isFalse),
      );
      // NT 只发（不删 / 不点赞 / 无楼内分页）。
      expect(netease.supportsSend, isTrue);
      expect(
        [
          netease.supportsDelete,
          netease.supportsLike,
          netease.supportsReplyPaging,
        ],
        everyElement(isFalse),
      );
      // QM 只读 + 热/最新。
      expect(qq.supportsHot, isTrue);
      expect(
        [
          qq.supportsSend,
          qq.supportsReply,
          qq.supportsDelete,
          qq.supportsLike,
          qq.supportsReplyPaging,
        ],
        everyElement(isFalse),
      );
      // BL 全开。
      expect(
        [
          bili.supportsHot,
          bili.supportsSend,
          bili.supportsReply,
          bili.supportsDelete,
          bili.supportsLike,
          bili.expandsReplies,
          bili.supportsReplyPaging,
        ],
        everyElement(isTrue),
      );
      expect(bili.maxLength, greaterThan(0));
      expect(netease.maxLength, 0);
    });
  });
}