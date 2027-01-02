// ArchoeraMvsync UI
// Copyright (C) 2026 Archoera && BetaStudio2
// SPDX-License-Identifier: AGPL-3.0-or-later

/// 评论「平台注册表」测试：各源能力声明 + 未注册源回退。
///
/// 评论弹窗是通用模板，行为完全由 [CommentPlatform] 的能力位驱动；这里锁定
/// 各平台的能力矩阵，避免以后改注册项时悄悄改变弹窗形态。
library;

import 'package:flutter_test/flutter_test.dart';

import 'package:archoera_mvsync/widgets/dialogs/comment_platform.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('registered platforms: source maps one-to-one with its adapter', () {
    for (final s in ['netease', 'kugou', 'qqmusic']) {
      expect(commentPlatformFor(s).source, s, reason: '$s not registered or misplaced');
    }
  });

  test('capability matrix: hot tab / post / reply / delete', () {
    final nt = commentPlatformFor('netease');
    expect(nt.supportsHot, isTrue);
    expect(nt.supportsSend, isTrue);
    expect(nt.supportsReply, isFalse);
    expect(nt.supportsDelete, isFalse);

    final kg = commentPlatformFor('kugou');
    expect(kg.supportsHot, isFalse);
    expect(kg.supportsSend, isFalse);
    expect(kg.supportsReply, isFalse);
    expect(kg.supportsDelete, isFalse);

    final qq = commentPlatformFor('qqmusic');
    expect(qq.supportsHot, isTrue);
    expect(qq.supportsSend, isFalse);
  });

  test('unregistered sources fall back to NT (legacy: other sources match via NT cloud search)', () {
    expect(commentPlatformFor('streaming').source, 'netease');
    expect(commentPlatformFor('subsonic').source, 'netease');
  });
}
