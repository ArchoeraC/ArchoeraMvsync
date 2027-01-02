// ArchoeraMvsync UI
// Copyright (C) 2026 Archoera && BetaStudio2
// SPDX-License-Identifier: AGPL-3.0-or-later

/// 播放失败文案的注册表分发：空音轨 / 仅预览 / 登录 / 未知。
library;

import 'package:flutter_test/flutter_test.dart';

import 'package:archoera_mvsync/apis/bilibili/core/request.dart';
import 'package:archoera_mvsync/apis/bilibili/modules/playurl.dart';
import 'package:archoera_mvsync/l10n/generated/app_localizations_zh.dart';
import 'package:archoera_mvsync/services/source/source_platform.dart';

void main() {
  group('SourcePlatform.playbackErrorText', () {
    final l10n = AppLocalizationsZhCn();
    final platform = sourcePlatform('bilibili');

    test('no usable track and preview-only produce different messages', () {
      expect(
        platform.playbackErrorText(
          l10n,
          const BilibiliApiException(
            kBilibiliNoAudioMessage,
            kind: BilibiliErrorKind.unavailable,
          ),
        ),
        l10n.bilibiliNoAudioTrack,
      );
      expect(
        platform.playbackErrorText(
          l10n,
          const BilibiliApiException(
            kBilibiliPreviewOnlyMessage,
            kind: BilibiliErrorKind.unavailable,
          ),
        ),
        l10n.bilibiliPreviewOnly,
      );
      expect(l10n.bilibiliNoAudioTrack, isNot(l10n.bilibiliPreviewOnly));
    });

    test('login / risk control / unknown errors go to their own branches', () {
      expect(
        platform.playbackErrorText(
          l10n,
          const BilibiliApiException('x', kind: BilibiliErrorKind.authRequired),
        ),
        l10n.bilibiliLoginRequired,
      );
      expect(
        platform.playbackErrorText(
          l10n,
          const BilibiliApiException(
            'x',
            kind: BilibiliErrorKind.verificationRequired,
          ),
        ),
        l10n.bilibiliVerificationRequired,
      );
      expect(platform.playbackErrorText(l10n, StateError('boom')), isNull);
    });
  });
}
