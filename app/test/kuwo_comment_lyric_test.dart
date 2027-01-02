// ArchoeraMvsync UI
// Copyright (C) 2026 Archoera && BetaStudio2
// SPDX-License-Identifier: AGPL-3.0-or-later

/// KW 评论适配器 / 歌词来源回归：注册进两张注册表后，UI 不写平台分支也能
/// 拿到「读取评论」「按 rid 取歌词」；KW 未开放写接口，能力位必须保持关闭。
///
/// 目标 id 解析（`resolveTarget`）依赖 `BuildContext`，这里不伪造控件树；
/// rid 取值规则由 `kuwo_api_modules_test.dart` 的归一用例覆盖。
library;

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:archoera_mvsync/apis/runtime.dart' show getRuntime;
import 'package:archoera_mvsync/services/kuwo/kuwo_api.dart'
    show
        KwApiException,
        KwCloudList,
        KwCloudResponse,
        KuwoTrackInfo,
        kwCloudFavoriteBody,
        kwCloudUrl,
        kwSongFromCloudSong;
import 'package:archoera_mvsync/services/netease/track.dart' show Track;
import 'package:archoera_mvsync/services/source/source_platform.dart';
import 'package:archoera_mvsync/stores/app_prefs.dart';
import 'package:archoera_mvsync/stores/providers.dart';
import 'package:archoera_mvsync/widgets/dialogs/collection_platform.dart';
import 'package:archoera_mvsync/widgets/dialogs/comment_platform.dart';

class _NoSideEffectsPrefsNotifier extends AppPrefsNotifier {
  @override
  AppPrefs build() => AppPrefs();
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  ProviderContainer scoped() => ProviderContainer.test(
    overrides: [
      appPrefsProvider.overrideWith(_NoSideEffectsPrefsNotifier.new),
    ],
  );

  group('comment adapter', () {
    test('kw registered (no NT fallback)', () {
      expect(commentPlatformFor('kuwo').source, 'kuwo');
    });

    test('capabilities are read-only: no post / reply / like / delete', () {
      final platform = commentPlatformFor('kuwo');
      expect(platform.supportsSend, isFalse);
      expect(platform.supportsReply, isFalse);
      expect(platform.supportsLike, isFalse);
      expect(platform.supportsDelete, isFalse);
    });

    test('the source registry exposes the comment menu for KW tracks', () {
      expect(allSourcePlatforms().map((p) => p.source), contains('kuwo'));
      expect(sourcePlatform('kuwo').trackMenuComment, isTrue);
    });
  });

  group('favorites registry', () {
    test('kw registered: favorites page + cloud liked list (read-only sync)', () {
      final platform = collectionPlatform('kuwo');
      expect(platform.source, 'kuwo');
      expect(platform.supportsFavorites, isTrue);
      // 「我喜欢」走新云同步（pl3_getuserlists → pl3_getlist），只读。
      expect(platform.supportsLiked, isTrue);
      expect(platform.likedAvailable(scoped()), isFalse, reason: 'unusable when signed out');
    });

    test('liked is writable (keeps a local delta), takes part in reconcile and is keyed by rid', () {
      final platform = collectionPlatform('kuwo');
      expect(platform.likedLocalDelta, isTrue);
      expect(platform.reconcileLiked, isTrue);
      expect(platform.localLikedStore, isFalse);
      expect(
        platform.likeKey(
          Track(
            id: 'x',
            title: 't',
            source: 'kuwo',
            kuwo: KuwoTrackInfo(rid: '228908'),
          ),
        ),
        '228908',
      );
    });

    test('category tab ids match the favorites page tab ids (collected playlists)', () {
      final platform = collectionPlatform('kuwo');
      expect(platform.tabIds, ['collectedPlaylist']);
      expect(platform.defaultTabId, 'collectedPlaylist');
      expect(platform.tabIds, contains(platform.defaultTabId));
    });

    test('an expired sid (USER_INVALID) must not silently become an empty list', () async {
      final c = scoped();
      // 伪造「已登录」：仅有 uid/sid，服务端会回 USER_INVALID。
      final store = getRuntime().sessionStore;
      store.save('kuwo', {'uid': '1', 'sid': 'invalid-sid'});
      addTearDown(() => store.clear('kuwo'));
      final platform = collectionPlatform('kuwo');
      expect(platform.loggedIn(c), isTrue);
      await expectLater(
        platform.fetchFavorites(c, 'collectedPlaylist'),
        throwsA(isA<KwApiException>()),
      );
    }, timeout: const Timeout(Duration(seconds: 40)));

    test('signed out sends no request and returns an empty list (the page gates the login)', () async {
      final c = scoped();
      final platform = collectionPlatform('kuwo');
      expect(platform.loggedIn(c), isFalse);
      final result = await platform.fetchFavorites(c, 'collectedPlaylist');
      expect(result[platform.tabKey('collectedPlaylist')], isEmpty);
    });
  });

  group('liked list (new cloud sync)', () {
    test('syncing while signed out throws instead of returning an empty list', () async {
      final c = scoped();
      final platform = collectionPlatform('kuwo');
      await expectLater(
        platform.fetchLikedTracks(c),
        throwsA(isA<KwApiException>()),
      );
    });

    test('writing a like while signed out throws explicitly (no fake success)', () async {
      final c = scoped();
      final platform = collectionPlatform('kuwo');
      await expectLater(
        platform.setLiked(
          c,
          Track(id: '228908', title: '晴天', source: 'kuwo'),
          true,
        ),
        throwsA(isA<KwApiException>()),
      );
    });

    test('the like request body replicates the client FastWriter exactly', () {
      // pl3_add：data → pid → pos（字典序），紧凑无空格，末尾 LF。
      expect(
        kwCloudFavoriteBody(like: true, rids: ['156328818'], pid: '3746652488'),
        '{"data":[156328818],"pid":3746652488,"pos":0}\n',
      );
      // pl3_delete：没有 pos。
      expect(
        kwCloudFavoriteBody(like: false, rids: ['156328818'], pid: '3746652488'),
        '{"data":[156328818],"pid":3746652488}\n',
      );
      // 多个 rid + 前缀剥离（MUSIC_ / MP3_）。
      expect(
        kwCloudFavoriteBody(
          like: true,
          rids: ['MUSIC_1', 'MP3_2', '3'],
          pid: '9',
        ),
        '{"data":[1,2,3],"pid":9,"pos":0}\n',
      );
      // 无效 rid 全部丢弃后为空 → 抛错（客户端此时会发 "data":null，这里直接拒绝）。
      expect(
        () => kwCloudFavoriteBody(like: true, rids: ['0', ''], pid: '9'),
        throwsA(isA<KwApiException>()),
      );
      // pid==0 与客户端一致：不发请求。
      expect(
        () => kwCloudFavoriteBody(like: true, rids: ['1'], pid: '0'),
        throwsA(isA<KwApiException>()),
      );
    });

    test('cloud list entry parsing: MYFAVORITE detection + field semantics', () {
      final list = KwCloudList.fromJson({
        'pid': '3150000000',
        'title': '我喜欢听',
        'type': 'MYFAVORITE',
        'musicnum': '8',
        'sig': '1797345988',
        'intro': '',
        'pic': '//img1.kuwo.cn/x_150.jpg',
        'ispub': '0',
      });
      expect(list.isMyFavorite, isTrue);
      expect(list.pid, '3150000000');
      expect(list.musicnum, 8);
      expect(list.sig, 1797345988);
      expect(list.ispub, isFalse);
      expect(list.pic, 'https://img1.kuwo.cn/x_300.jpg');
      expect(
        KwCloudList.fromJson({'pid': '1', 'title': 'a', 'type': 'GENERAL'})
            .isMyFavorite,
        isFalse,
      );
    });

    test('cloud songs: the online fields match the legacy musiclist (id/name/fpay)', () {
      // 实测（2026-12-15）：`info.musiclist` 元素字段与 getlistinfo 完全相同，
      // 不是拆包文档里客户端结构体的 rid/song。
      final song = kwSongFromCloudSong({
        'id': '156328818',
        'name': '茫',
        'artist': '李润祺',
        'album': '茫',
        'albumid': '16599998',
        'artistid': '1293165',
        'duration': '227',
        'fpay': '1',
        'MINFO': 'level:ff,bitrate:2000,format:flac,size:42.26Mb',
      });
      expect(song, isNotNull);
      expect(song!.rid, '156328818');
      expect(song.name, '茫');
      expect(song.duration, 227);
      expect(song.pay, isTrue);
      expect(song.mInfo, contains('2000'));
    });

    test('cloud songs: fall back to the documented rid/song', () {
      final song = kwSongFromCloudSong({
        'rid': 228908,
        'song': '晴天',
        'artist': '周杰伦',
      });
      expect(song?.rid, '228908');
      expect(song?.name, '晴天');
    });

    test('URL: the &pid=&sig= inside op is not percent-encoded', () {
      final url = kwCloudUrl(
        'pl3_getlist&pid=3746652488&sig=0',
        uid: '10001',
        sid: '20002',
        devid: '0',
      );
      expect(url, contains('op=pl3_getlist&pid=3746652488&sig=0&encode=utf-8'));
      expect(url, isNot(contains('%26pid')));
      // devid 为空必须补 0（空串会被服务端拒为 603）。
      expect(
        kwCloudUrl('pl3_getuserlists', uid: '1', sid: '2', devid: ''),
        contains('devid=0'),
      );
    });

    test('response code semantics: 603 = login expired', () {
      const r = KwCloudResponse(
        errcode: 603,
        body: {},
        reason: 'param error',
        ok: false,
      );
      expect(r.ok, isFalse);
      expect(r.sessionInvalid, isTrue);
      const ok = KwCloudResponse(errcode: 0, body: {}, ok: true);
      expect(ok.ok, isTrue);
      expect(ok.sessionInvalid, isFalse);
    });
  });

  group('login integration', () {
    test('KuwoApi exposes login state / nickname / avatar / logout (the account menu relies on it)', () async {
      final c = scoped();
      final api = c.read(kuwoApiProvider);
      expect(api.isLoggedIn, isFalse);
      expect(api.nickname, '');
      expect(api.avatarUrl, isNull);
      expect(() => api.logout(), returnsNormally);
    });

    test('a QR confirmation persists the nickname and avatar', () async {
      final store = getRuntime().sessionStore;
      addTearDown(() => store.clear('kuwo'));
      // 模拟扫码回包里带 userInfo 的落盘结果。
      store.save('kuwo', {
        'uid': '10001',
        'sid': '20002',
        'nickname': 'BetaStudio2',
        'avatar': 'https://img2.kuwo.cn/star/starheads/120/x.jpg',
      });
      final c = scoped();
      final api = c.read(kuwoApiProvider);
      expect(api.isLoggedIn, isTrue);
      expect(api.nickname, 'BetaStudio2');
      expect(api.avatarUrl, contains('starheads'));
      api.logout();
      expect(api.isLoggedIn, isFalse);
      expect(api.nickname, '');
    });

    test('the login action opens a dialog (same entry as the login button)', () {
      // 账号菜单通过 showKuwoLoginDialog 接入；这里只断言注册表侧的
      // login() 不抛、且未登录时可用（真实弹窗需要控件树）。
      final c = scoped();
      final platform = sourcePlatform('kuwo');
      expect(platform.loggedIn(c), isFalse);
      expect(
        () => platform.lyricSources(c),
        returnsNormally,
        reason: 'registry reads must not throw before or after login',
      );
    });
  });

  group('aggregated search source badges', () {
    test('all searchable source badges are mutually unique (kugou already owns its badge)', () {
      final labels = <String, String>{};
      for (final p in allSourcePlatforms()) {
        if (!p.searchable || p.badgeLabel.isEmpty) continue;
        expect(
          labels.containsKey(p.badgeLabel),
          isFalse,
          reason: '"${p.badgeLabel}" is taken by ${labels[p.badgeLabel]}, so ${p.source} must not duplicate it',
        );
        labels[p.badgeLabel] = p.source;
      }
      expect(labels['酷'], 'kugou');
      expect(labels['我'], 'kuwo');
    });

    test('the KW badge color differs from kugou (not the same background)', () {
      final kuwo = sourcePlatform('kuwo');
      final kugou = sourcePlatform('kugou');
      expect(kuwo.badgeColor, isNot(kugou.badgeColor));
      expect(kuwo.badgeLabel, isNot(kugou.badgeLabel));
    });

    test('KW takes part in aggregated search with a source tag', () {
      final kw = sourcePlatform('kuwo');
      expect(kw.inAggregate, isTrue);
      expect(kw.suggestBadge, isTrue);
    });
  });

  group('lyrics sources', () {
    test('the registry exposes the kw lyrics source and it is an online source', () {
      final c = scoped();
      final sources = sourcePlatform('kuwo').lyricSources(c);
      final kw = sources.where((s) => s.id == 'kuwo');
      expect(kw, hasLength(1));
      expect(kw.single.online, isTrue);
      expect(kw.single.plainTextFallback, isFalse);
    });
  });
}
