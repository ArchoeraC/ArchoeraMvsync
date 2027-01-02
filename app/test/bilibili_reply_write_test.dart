// ArchoeraMvsync UI
// Copyright (C) 2026 Archoera && BetaStudio2
// SPDX-License-Identifier: AGPL-3.0-or-later

/// Bilibili 评论写协议层：表单字段 / 鉴权门槛 / 业务码 / 读取解析（固定夹具）。
library;

import 'package:flutter_test/flutter_test.dart';

import 'package:archoera_mvsync/apis/bilibili/core/request.dart';
import 'package:archoera_mvsync/apis/bilibili/modules/reply.dart';
import 'package:archoera_mvsync/apis/bilibili/modules/reply_write.dart';
import 'package:archoera_mvsync/widgets/dialogs/comment_platform.dart';

/// 不发网络请求的请求层替身：记录路径与表单字段，按需返回固定响应。
class _FakeRequest extends BilibiliRequest {
  _FakeRequest({
    this.loggedIn = true,
    this.response = const {'code': 0, 'data': <String, dynamic>{}},
  });

  final bool loggedIn;
  Map<String, dynamic> response;
  final List<({String path, Map<String, String> fields})> posts = [];
  final List<({String path, Map<String, String> params, bool signed})> gets =
      [];

  @override
  bool get canComment => loggedIn;

  @override
  String? get csrf => loggedIn ? 'csrf-token' : null;

  @override
  Future<Map<String, dynamic>> postForm(
    String path, {
    Map<String, String> fields = const {},
  }) async {
    posts.add((path: path, fields: fields));
    return response;
  }

  @override
  Future<Map<String, dynamic>> getJson(
    String path, {
    Map<String, String> params = const {},
    bool signed = false,
    bool passport = false,
  }) async {
    gets.add((path: path, params: params, signed: signed));
    return response;
  }
}

/// 一条可复用的评论原始条目（顶层 / 楼内共用）。
Map<String, dynamic> _row(
  int rpid, {
  String uname = 'up主',
  int mid = 42,
  int like = 3,
  int action = 0,
  int? root,
  int? parent,
  List<Map<String, dynamic>> replies = const [],
  int level = 6,
  Map<String, dynamic>? emote,
  List<Map<String, dynamic>> pictures = const [],
  int? rcount,
  int? count,
}) => {
  'rpid': rpid,
  'ctime': 1700000000,
  'like': like,
  'action': action,
  'rcount': rcount ?? replies.length,
  'count': ?count,
  'root': root,
  'parent': parent,
  'member': {
    'mid': mid,
    'uname': uname,
    'avatar': '//i0.hdslb.com/avatar.jpg',
    'level_info': {'current_level': level},
  },
  'content': {
    'message': '好听 &amp; 循环中',
    'emote': ?emote,
    if (pictures.isNotEmpty) 'pictures': pictures,
  },
  'reply_control': {'location': 'IP属地：浙江'},
  'replies': replies,
};

void main() {
  group('Bilibili comment write: post / reply', () {
    test('root comment: form fields complete and rpid returned', () async {
      final request = _FakeRequest(
        response: const {
          'code': 0,
          'data': {'rpid': 1001},
        },
      );

      final rpid = await bilibiliSendReply(
        request,
        aid: '778899',
        message: ' 第一条评论 ',
      );

      expect(rpid, '1001');
      final call = request.posts.single;
      expect(call.path, '/x/v2/reply/add');
      expect(call.fields['type'], '1');
      expect(call.fields['oid'], '778899');
      expect(call.fields['message'], '第一条评论');
      expect(call.fields['root'], '0');
      expect(call.fields['parent'], '0');
      expect(call.fields['plat'], '1');
      expect(call.fields['gaia_source'], 'main_web');
      expect(call.fields['csrf'], 'csrf-token');
    });

    test('nested reply: root / parent submitted as-is', () async {
      final request = _FakeRequest();

      await bilibiliSendReply(
        request,
        aid: '1',
        message: '回复',
        root: '900',
        parent: '901',
      );

      expect(request.posts.single.fields['root'], '900');
      expect(request.posts.single.fields['parent'], '901');
    });

    test('illegal aid / empty content / overlong content rejected locally without a request', () async {
      final request = _FakeRequest();

      await expectLater(
        bilibiliSendReply(request, aid: '0', message: 'hi'),
        throwsA(
          isA<BilibiliApiException>().having(
            (e) => e.kind,
            'kind',
            BilibiliErrorKind.invalidRequest,
          ),
        ),
      );
      await expectLater(
        bilibiliSendReply(request, aid: '1', message: '   '),
        throwsA(isA<BilibiliApiException>()),
      );
      await expectLater(
        bilibiliSendReply(
          request,
          aid: '1',
          message: 'a' * (kBilibiliCommentMaxLength + 1),
        ),
        throwsA(
          isA<BilibiliApiException>().having(
            (e) => e.kind,
            'kind',
            BilibiliErrorKind.invalidRequest,
          ),
        ),
      );
      expect(request.posts, isEmpty);
    });

    test('illegal root / parent rejected locally without a request', () async {
      final request = _FakeRequest();

      await expectLater(
        bilibiliSendReply(request, aid: '1', message: 'hi', root: 'x'),
        throwsA(
          isA<BilibiliApiException>().having(
            (e) => e.kind,
            'kind',
            BilibiliErrorKind.invalidRequest,
          ),
        ),
      );
      expect(request.posts, isEmpty);
    });

    test('signed out (no bili_jct) throws authRequired without a request', () async {
      final request = _FakeRequest(loggedIn: false);

      await expectLater(
        bilibiliSendReply(request, aid: '1', message: 'hi'),
        throwsA(
          isA<BilibiliApiException>().having(
            (e) => e.kind,
            'kind',
            BilibiliErrorKind.authRequired,
          ),
        ),
      );
      expect(request.posts, isEmpty);
    });

    test('business codes are rethrown as-is (comments closed = 12002)', () async {
      final request = _FakeRequest(
        response: const {'code': 12002, 'message': '评论区已关闭'},
      );

      await expectLater(
        bilibiliSendReply(request, aid: '1', message: 'hi'),
        throwsA(
          isA<BilibiliApiException>()
              .having((e) => e.code, 'code', 12002)
              .having((e) => e.message, 'message', '评论区已关闭'),
        ),
      );
    });
  });

  group('Bilibili comment write: like / delete', () {
    test('like and unlike differ only in the action field', () async {
      final request = _FakeRequest();

      await bilibiliSetReplyLiked(request, aid: '5', rpid: '6', liked: true);
      await bilibiliSetReplyLiked(request, aid: '5', rpid: '6', liked: false);

      expect(request.posts.length, 2);
      expect(request.posts.first.path, '/x/v2/reply/action');
      expect(request.posts.first.fields['action'], '1');
      expect(request.posts[1].fields['action'], '0');
      expect(request.posts.first.fields['rpid'], '6');
      expect(request.posts.first.fields['csrf'], 'csrf-token');
    });

    test('delete goes through /x/v2/reply/del', () async {
      final request = _FakeRequest();

      await bilibiliDeleteReply(request, aid: '5', rpid: '6');

      final call = request.posts.single;
      expect(call.path, '/x/v2/reply/del');
      expect(call.fields, {
        'type': '1',
        'oid': '5',
        'rpid': '6',
        'csrf': 'csrf-token',
      });
    });
  });

  group('Bilibili comment read: like state and nested location', () {
    test('parses action / root / parent / mid and nested replies', () async {
      final request = _FakeRequest(
        response: {
          'code': 0,
          'data': {
            'top_replies': [
              _row(
                900,
                action: 1,
                replies: [
                  _row(901, uname: '观众', root: 900, parent: 900, action: 1),
                ],
              ),
            ],
            'replies': [_row(910, like: 0)],
            'cursor': {'is_end': false, 'all_count': 30, 'next': 20},
          },
        },
      );

      final page = await bilibiliVideoComments(
        request,
        aid: '778899',
        hot: true,
      );

      expect(request.gets.single.path, '/x/v2/reply/wbi/main');
      expect(request.gets.single.signed, isTrue);
      expect(request.gets.single.params['mode'], '3');
      expect(page.list.length, 2);
      expect(page.next, 20);
      expect(page.total, 30);

      final top = page.list.first;
      expect(top.id, '900');
      expect(top.liked, isTrue);
      expect(top.likedCount, 3);
      expect(top.userId, '42');
      expect(top.rootId, isNull);
      expect(top.replies.single.rootId, '900');
      expect(top.replies.single.parentId, '900');
      expect(top.replies.single.liked, isTrue);
      expect(top.text, '好听 & 循环中');
      expect(top.location, '浙江');
    });

    test('parses level / inline emoji / attached images and uses count when rcount is missing', () async {
      final row =
          _row(
              920,
              level: 5,
              emote: {
                '[doge]': {'url': '//i0.hdslb.com/doge.png'},
              },
              pictures: [
                {
                  'img_src': 'https://i0.hdslb.com/p.jpg',
                  'img_width': 640,
                  'img_height': 480,
                },
                {'img_src': '//i0.hdslb.com/q.jpg'},
                {'img_src': ''},
              ],
            )
            ..remove('rcount')
            ..['count'] = 7;
      final request = _FakeRequest(
        response: {
          'code': 0,
          'data': {
            'replies': [row],
            'cursor': {'is_end': true, 'all_count': 1},
          },
        },
      );

      final page = await bilibiliVideoComments(request, aid: '1', hot: false);

      final c = page.list.single;
      expect(c.level, 5);
      expect(c.emotes.single.placeholder, '[doge]');
      expect(c.emotes.single.url, 'https://i0.hdslb.com/doge.png');
      expect(c.images.length, 2);
      expect(c.images.first.url, 'https://i0.hdslb.com/p.jpg');
      expect(c.images.first.width, 640);
      expect(c.images.first.height, 480);
      expect(c.images.last.width, 0);
      expect(c.replyTotal, 7);
    });
  });

  group('Bilibili comment adapter capabilities', () {
    test('read/write + like + delete + expand nested all on; hot/latest available', () {
      final platform = commentPlatformFor('bilibili');

      expect(platform.source, 'bilibili');
      expect(platform.supportsHot, isTrue);
      expect(platform.supportsSend, isTrue);
      expect(platform.supportsReply, isTrue);
      expect(platform.supportsDelete, isTrue);
      expect(platform.supportsLike, isTrue);
      expect(platform.expandsReplies, isTrue);
      expect(platform.supportsReplyPaging, isTrue);
    });
  });

  group('Bilibili nested reply paging', () {
    test('parses the reply list and paging info (next page present)', () async {
      final request = _FakeRequest(
        response: {
          'code': 0,
          'data': {
            'replies': [
              _row(901, root: 900, parent: 900),
              _row(902, root: 900, parent: 901),
            ],
            'page': {'num': 2, 'size': 20, 'count': 45},
          },
        },
      );

      final page = await bilibiliReplyReplies(
        request,
        aid: '778899',
        root: '900',
        page: 2,
      );

      expect(request.gets.single.path, '/x/v2/reply/reply');
      expect(request.gets.single.params['root'], '900');
      expect(request.gets.single.params['pn'], '2');
      expect(request.gets.single.params['ps'], '20');
      expect(page.list.length, 2);
      expect(page.total, 45);
      expect(page.page, 2);
      expect(page.hasMore, isTrue);
      expect(page.list.last.parentId, '901');
    });

    test('the last page has no more; illegal root rejected', () async {
      final request = _FakeRequest(
        response: {
          'code': 0,
          'data': {
            'replies': [_row(903, root: 900, parent: 900)],
            'page': {'num': 3, 'size': 20, 'count': 41},
          },
        },
      );

      final page = await bilibiliReplyReplies(
        request,
        aid: '1',
        root: '900',
        page: 3,
      );
      expect(page.hasMore, isFalse);

      await expectLater(
        bilibiliReplyReplies(request, aid: '1', root: '0'),
        throwsA(
          isA<BilibiliApiException>().having(
            (e) => e.kind,
            'kind',
            BilibiliErrorKind.invalidRequest,
          ),
        ),
      );
    });
  });
}
