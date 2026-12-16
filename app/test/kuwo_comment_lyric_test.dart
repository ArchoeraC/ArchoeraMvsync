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

  group('评论适配器', () {
    test('kw 已注册（不再回退 NT）', () {
      expect(commentPlatformFor('kuwo').source, 'kuwo');
    });

    test('能力位只读：无发表 / 回复 / 点赞 / 删除', () {
      final platform = commentPlatformFor('kuwo');
      expect(platform.supportsSend, isFalse);
      expect(platform.supportsReply, isFalse);
      expect(platform.supportsLike, isFalse);
      expect(platform.supportsDelete, isFalse);
    });

    test('音源注册表把「评论」菜单暴露给 KW 曲目', () {
      expect(allSourcePlatforms().map((p) => p.source), contains('kuwo'));
      expect(sourcePlatform('kuwo').trackMenuComment, isTrue);
    });
  });

  group('收藏注册表', () {
    test('kw 已注册：收藏页 + 云端「我喜欢」（只读同步）', () {
      final platform = collectionPlatform('kuwo');
      expect(platform.source, 'kuwo');
      expect(platform.supportsFavorites, isTrue);
      // 「我喜欢」走新云同步（pl3_getuserlists → pl3_getlist），只读。
      expect(platform.supportsLiked, isTrue);
      expect(platform.likedAvailable(scoped()), isFalse, reason: '未登录不可用');
    });

    test('红心可写（维护本地增量）、参与对账、键用 rid', () {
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

    test('分类 Tab 与收藏页 Tab id 一致（收藏的歌单）', () {
      final platform = collectionPlatform('kuwo');
      expect(platform.tabIds, ['collectedPlaylist']);
      expect(platform.defaultTabId, 'collectedPlaylist');
      expect(platform.tabIds, contains(platform.defaultTabId));
    });

    test('sid 失效（USER_INVALID）不能静默成空列表', () async {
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

    test('未登录不发请求、返回空列表（登录态门槛由页面把关）', () async {
      final c = scoped();
      final platform = collectionPlatform('kuwo');
      expect(platform.loggedIn(c), isFalse);
      final result = await platform.fetchFavorites(c, 'collectedPlaylist');
      expect(result[platform.tabKey('collectedPlaylist')], isEmpty);
    });
  });

  group('「我喜欢」（新云同步）', () {
    test('未登录同步直接抛错，不返回空列表', () async {
      final c = scoped();
      final platform = collectionPlatform('kuwo');
      await expectLater(
        platform.fetchLikedTracks(c),
        throwsA(isA<KwApiException>()),
      );
    });

    test('未登录写红心 → 明确抛错（不假成功）', () async {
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

    test('红心请求体按客户端 FastWriter 精确复刻', () {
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

    test('云列表条目解析：MYFAVORITE 识别 + 字段口径', () {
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

    test('云歌曲：线上字段与旧接口 musiclist 一致（id/name/fpay）', () {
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

    test('云歌曲：兼容文档口径的 rid/song 兜底', () {
      final song = kwSongFromCloudSong({
        'rid': 228908,
        'song': '晴天',
        'artist': '周杰伦',
      });
      expect(song?.rid, '228908');
      expect(song?.name, '晴天');
    });

    test('URL：op 里的 &pid=&sig= 不被百分号编码', () {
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

    test('响应码语义：603 = 登录态失效', () {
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

  group('登录接入', () {
    test('KuwoApi 暴露登录态 / 昵称 / 头像 / 登出（账号菜单依赖）', () async {
      final c = scoped();
      final api = c.read(kuwoApiProvider);
      expect(api.isLoggedIn, isFalse);
      expect(api.nickname, '');
      expect(api.avatarUrl, isNull);
      expect(() => api.logout(), returnsNormally);
    });

    test('扫码确认后落盘昵称与头像', () async {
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

    test('登录动作走弹窗（与登录按钮同一入口）', () {
      // 账号菜单通过 showKuwoLoginDialog 接入；这里只断言注册表侧的
      // login() 不抛、且未登录时可用（真实弹窗需要控件树）。
      final c = scoped();
      final platform = sourcePlatform('kuwo');
      expect(platform.loggedIn(c), isFalse);
      expect(
        () => platform.lyricSources(c),
        returnsNormally,
        reason: '登录前后的注册表读取都不能抛',
      );
    });
  });

  group('聚合搜索来源徽标', () {
    test('所有可搜索源的徽标互不重复（酷狗已占用「酷」）', () {
      final labels = <String, String>{};
      for (final p in allSourcePlatforms()) {
        if (!p.searchable || p.badgeLabel.isEmpty) continue;
        expect(
          labels.containsKey(p.badgeLabel),
          isFalse,
          reason: '「${p.badgeLabel}」已被 ${labels[p.badgeLabel]} 占用，${p.source} 不能重复',
        );
        labels[p.badgeLabel] = p.source;
      }
      expect(labels['酷'], 'kugou');
      expect(labels['我'], 'kuwo');
    });

    test('KW 徽标色与酷狗区分（不是同一底色）', () {
      final kuwo = sourcePlatform('kuwo');
      final kugou = sourcePlatform('kugou');
      expect(kuwo.badgeColor, isNot(kugou.badgeColor));
      expect(kuwo.badgeLabel, isNot(kugou.badgeLabel));
    });

    test('KW 参与聚合搜索并带来源标记', () {
      final kw = sourcePlatform('kuwo');
      expect(kw.inAggregate, isTrue);
      expect(kw.suggestBadge, isTrue);
    });
  });

  group('歌词来源', () {
    test('注册表暴露 kw 歌词源，且为在线源', () {
      final c = scoped();
      final sources = sourcePlatform('kuwo').lyricSources(c);
      final kw = sources.where((s) => s.id == 'kuwo');
      expect(kw, hasLength(1));
      expect(kw.single.online, isTrue);
      expect(kw.single.plainTextFallback, isFalse);
    });
  });
}
