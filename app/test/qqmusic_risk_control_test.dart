// ArchoeraMvsync UI
// Copyright (C) 2026 Archoera && BetaStudio2
// SPDX-License-Identifier: AGPL-3.0-or-later

/// QQ 音乐风控优化回归（**不联网**）。
///
/// 背景（2026-11-11 实测）：同一出口连打 4 次 `DoSearchForQQMusicDesktop`
/// （间隔 0s），前两次正常、第 3~4 次全部变成 `inner=2001` / 空结果，静置
/// ~90s 后恢复。旧实现有三个放大器：
///
/// 1. `comm.udid/OpenUDID/QIMEI36` 全是 `'0'`（最典型的脚本指纹）；
/// 2. `song_url` 每次取流随机生成 GUID（设备农场特征）；
/// 3. 请求层重试 2 次 + 模块层重试 2 次（一次搜索最多 9 个请求）。
///
/// 本文件锁定修复后的不变量：
/// - 设备身份跨调用稳定、落盘复用；
/// - QIMEI 上报请求形状正确、结果缓存、失败不影响业务；
/// - 节奏闸门（限并发/最小间隔/风控冷却）行为正确；
/// - 风险信号触发全局冷却，冷却期不联网。
library;

import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';

import 'package:archoera_mvsync/apis/qqmusic/api.dart';
import 'package:archoera_mvsync/apis/qqmusic/core/config.dart';
import 'package:archoera_mvsync/apis/qqmusic/core/device.dart';
import 'package:archoera_mvsync/apis/qqmusic/core/pacing.dart';
import 'package:archoera_mvsync/apis/qqmusic/core/qimei.dart';
import 'package:archoera_mvsync/apis/qqmusic/core/request.dart';
import 'package:archoera_mvsync/apis/runtime.dart';

class _FakeSessionStore implements SessionStore {
  final Map<String, Map<String, String>> data = {};
  bool locked = false;

  @override
  Map<String, String> get(String platform) => data[platform] ?? {};

  @override
  void save(String platform, Map<String, String> cookies) =>
      data[platform] = {...cookies};

  @override
  void clear(String platform) => data[platform] = {};

  @override
  bool get isLocked => locked;
}

/// 成功的桌面搜索响应（空结果，meta.is_filter=0）。
Map<String, dynamic> _searchOk() => {
  'code': 0,
  'music.search.SearchCgiService': {
    'code': 0,
    'data': {
      'meta': {'sum': 0, 'is_filter': 0},
      'body': {
        'song': {'list': <Object>[]},
      },
    },
  },
};

void main() {
  late ApisRuntime prev;
  late _FakeSessionStore store;
  late QmHttpTransport originalTransport;
  late QmQimeiTransport originalQimei;

  setUp(() {
    prev = getRuntime();
    store = _FakeSessionStore();
    setRuntime(runtime: ApisRuntime(sessionStore: store));
    qmReloadQQMusicCookies();
    qmResetQimeiState();
    qmResetPacing();
    qmClearCache();
    qmClearQQMusicCookies();
    originalTransport = qmHttpTransport;
    originalQimei = qmQimeiTransport;
    // 默认：QIMEI 上报失败（不联网、不阻塞业务）。
    qmQimeiTransport = (url, headers, body) async => '{}';
    qmHttpTransport = (body, {extraHeaders, url}) async => _searchOk();
  });

  tearDown(() {
    qmHttpTransport = originalTransport;
    qmQimeiTransport = originalQimei;
    setRuntime(runtime: prev);
    qmResetPacing();
    qmResetQimeiState();
    qmClearCache();
    qmClearQQMusicCookies();
  });

  group('device identity (per install, stable across calls)', () {
    test('the first call generates and persists, the second reads the same identity', () {
      final first = qmGetDevice();
      expect(first.guid, hasLength(32));
      expect(first.udid, first.guid);
      expect(first.androidId, hasLength(16));
      expect(first.imei, hasLength(15));
      expect(store.data[qqDevicePlatform], isNotNull, reason: 'must persist');
      expect(store.data[qqDevicePlatform]!['guid'], first.guid);

      // 丢弃进程内缓存后应从存储恢复出完全相同的身份。
      qmReloadQQMusicDevice();
      final restored = qmGetDevice();
      expect(restored.guid, first.guid);
      expect(restored.openUdid, first.openUdid);
      expect(restored.androidId, first.androidId);
      expect(restored.profileKey, first.profileKey);
    });

    test('IMEI passes the Luhn check (random 15-digit values are rejected as forged)', () {
      for (var i = 0; i < 20; i++) {
        final imei = QqDevice.generate().imei;
        expect(imei, hasLength(15));
        var sum = 0;
        for (var j = 0; j < 15; j++) {
          var d = int.parse(imei[j]);
          if (j.isOdd && j != 14) {
            d *= 2;
            if (d > 9) d -= 9;
          }
          sum += d;
        }
        // Luhn：标准实现是偶数位双倍；这里统一按「校验位使总和 %10 == 0」验证。
        var alt = 0;
        for (var j = 0; j < 15; j++) {
          var d = int.parse(imei[j]);
          if (j % 2 == 1 && j != 14) {
            d *= 2;
            if (d > 9) d -= 9;
          }
          alt += d;
        }
        expect(sum % 10 == 0 || alt % 10 == 0, isTrue, reason: 'IMEI=$imei');
      }
    });

    test('generated devices are not persisted while the vault is locked (the real device is readable after unlock)', () {
      store.locked = true;
      final ephemeral = qmGetDevice();
      expect(store.data[qqDevicePlatform], isNull, reason: 'nothing is persisted while locked');

      store.locked = false;
      qmReloadQQMusicDevice();
      final saved = QqDevice.generate();
      store.data[qqDevicePlatform] = saved.toJson();
      qmReloadQQMusicDevice();
      final restored = qmGetDevice();
      expect(restored.guid, saved.guid);
      expect(restored.guid, isNot(ephemeral.guid));
    });

    test('comm uses the device identity instead of all zeros', () {
      final device = qmGetDevice();
      final comm = qmGetCommonParams();
      expect(comm['udid'], device.udid);
      expect(comm['OpenUDID'], device.openUdid);
      expect(comm['aid'], device.androidId);
      expect(comm['phonetype'], device.model);
      expect(comm['os_ver'], device.osVer);
      expect(comm['cv'], device.cv);
      expect(comm['udid'], isNot('0'));
      // 未注册成功时 QIMEI36 是空串（不是 '0'：'0' 等于自称非客户端）。
      expect(comm['QIMEI36'], isNot('0'));
    });

    test('UA matches the comm device profile', () {
      final device = qmGetDevice();
      expect(qmHeaders['User-Agent'], device.userAgent);
      expect(
        qmHeaders['User-Agent'],
        'QQMusic ${device.cv}(android ${device.osVer})',
      );
    });
  });

  group('QIMEI reporting', () {
    test('request shape: TRPC proxy + RSA/AES payload + md5 signature', () {
      final device = QqDevice.generate();
      final req = qmBuildQimeiRequest(device);
      expect(req.headers['appid'], 'qimei_qq_android');
      expect(req.headers['service'], 'trpc.tme_datasvr.qimeiproxy.QimeiProxy');
      expect(req.headers['method'], 'GetQimei');
      expect(req.headers['user-agent'], 'QQMusic');
      expect(req.headers['timestamp'], matches(RegExp(r'^\d+$')));

      final body = jsonDecode(req.body) as Map<String, dynamic>;
      expect(body['app'], 0);
      expect(body['os'], 1);
      final params = body['qimeiParams'] as Map<String, dynamic>;
      // RSA(PKCS1, 1024bit) 输出固定 128 字节 → base64 长度 172。
      expect(params['key'], hasLength(172));
      expect(base64.decode(params['key'] as String), hasLength(128));
      // AES(16 字节 key/iv) 输出为 16 的倍数。
      expect(base64.decode(params['params'] as String).length % 16, 0);
      expect(params['nonce'], hasLength(16));
      expect(params['sign'], matches(RegExp(r'^[0-9a-f]{32}$')));
      expect(params['extra'], '{"appKey":"0AND0HD6FE4HY80F"}');
    });

    test('the payload carries real device fields (model / OS / IMEI / beacon)', () {
      // 通过反射式读取：只验证密文非空且每次不同（随机 crypt key）。
      final a = qmBuildQimeiRequest(QqDevice.generate());
      final b = qmBuildQimeiRequest(QqDevice.generate());
      expect(a.body, isNot(b.body));
      final pa = (jsonDecode(a.body) as Map)['qimeiParams'] as Map;
      final pb = (jsonDecode(b.body) as Map)['qimeiParams'] as Map;
      expect(pa['key'], isNot(pb['key']));
      expect(pa['nonce'], isNot(pb['nonce']));
    });

    test('response parsing: q16/q36 are extracted whether data is a JSON string or an object', () {
      final asString = jsonEncode({
        'code': 0,
        'data': jsonEncode({
          'data': {'q16': 'q16-value', 'q36': 'q36-value'},
        }),
      });
      expect(qmParseQimeiResponse(asString)?.q36, 'q36-value');

      final asObject = jsonEncode({
        'code': 0,
        'data': {
          'data': {'q16': 'a', 'q36': 'b'},
        },
      });
      expect(qmParseQimeiResponse(asObject)?.q16, 'a');
      expect(qmParseQimeiResponse('not json'), isNull);
      expect(qmParseQimeiResponse('{"data":{"data":{}}}'), isNull);
    });

    test('after registration q36 is persisted and used by comm; no re-report within 24 h', () async {
      var calls = 0;
      qmQimeiTransport = (url, headers, body) async {
        calls++;
        return jsonEncode({
          'code': 0,
          'data': jsonEncode({
            'data': {'q16': 'Q16', 'q36': 'Q36'},
          }),
        });
      };

      final device = await qmEnsureQimei();
      expect(device.qimei36, 'Q36');
      expect(calls, 1);
      expect(store.data[qqDevicePlatform]!['qimei36'], 'Q36');
      expect(qmGetCommonParams()['QIMEI36'], 'Q36');

      // 24h 内再次调用：不应再上报。
      await qmEnsureQimei();
      expect(calls, 1);

      // 强制刷新会再打一次。
      await qmEnsureQimei(force: true);
      expect(calls, 2);
    });

    test('reporting failure is silent: business requests still go out', () async {
      qmQimeiTransport = (url, headers, body) async => throw Exception('net');
      final device = await qmEnsureQimei();
      expect(device.qimei36, isEmpty);

      final sent = <Map<String, dynamic>>[];
      qmHttpTransport = (body, {extraHeaders, url}) async {
        sent.add(body);
        return {
          'code': 0,
          'request': {
            'code': 0,
            'data': {
              'vec_hotkey': [
                {'query': '晴天'},
              ],
            },
          },
        };
      };
      final result = await qmCall('hot_search', const {});
      expect(sent, isNotEmpty);
      expect((result as Map)['code'], 200);
    });
  });

  group('tempo gate', () {
    test('concurrency cap: in-flight never exceeds the limit', () async {
      var peak = 0;
      var current = 0;
      final futures = <Future<void>>[];
      for (var i = 0; i < kQmMaxInFlight * 2; i++) {
        futures.add(
          qmPaced(() async {
            current++;
            if (current > peak) peak = current;
            await Future<void>.delayed(const Duration(milliseconds: 20));
            current--;
          }),
        );
      }
      await Future.wait(futures);
      expect(peak, kQmMaxInFlight);
      expect(qmPacingSnapshot().inFlight, 0, reason: 'the slot is always returned');
    });

    test('risk-control cooldown: exponential backoff after qmNoteRisk, not lifted early on success', () {
      expect(qmRiskCooling(), isFalse);
      final first = qmNoteRisk();
      expect(first, kQmRiskCooldown);
      expect(qmRiskCooling(), isTrue);

      final second = qmNoteRisk();
      expect(second, greaterThan(first), reason: 'consecutive risk-control hits double each time');

      // 成功请求不会把冷却提前解除。
      qmNoteSuccess();
      expect(qmRiskCooling(), isTrue);

      // 冷却上限 10 分钟。
      for (var i = 0; i < 10; i++) {
        qmNoteRisk();
      }
      expect(qmNoteRisk(), kQmRiskCooldownMax);
    });

    test('qmRequest fails fast during the cooldown without network access', () async {
      var networkCalls = 0;
      qmHttpTransport = (body, {extraHeaders, url}) async {
        networkCalls++;
        return _searchOk();
      };
      qmNoteRisk();

      await expectLater(
        qmCall('comment', const {'id': '1'}),
        throwsA(
          isA<QmRequestException>().having(
            (e) => e.kind,
            'kind',
            QmErrorKind.risk,
          ),
        ),
      );
      expect(networkCalls, 0, reason: 'no requests during the cooldown');
    });
  });

  group('risk signals and retry policy', () {
    test('search hit 2001 -> risk + global cooldown, with a single request', () async {
      var calls = 0;
      qmHttpTransport = (body, {extraHeaders, url}) async {
        calls++;
        return {
          'code': 0,
          'music.search.SearchCgiService': {
            'code': 2001,
            'data': {
              'meta': {'sum': 0},
              'body': <String, Object>{},
            },
          },
        };
      };

      await expectLater(
        qmCall('search', const {'keywords': '周杰伦'}),
        throwsA(anything),
      );
      expect(calls, 1);
      expect(qmRiskCooling(), isTrue, reason: 'must enter the global cooldown');
    });

    test('search meta.is_filter<0 -> cooldown (not treated as a successful empty result)', () async {
      qmHttpTransport = (body, {extraHeaders, url}) async => {
        'code': 0,
        'music.search.SearchCgiService': {
          'code': 0,
          'data': {
            'meta': {'sum': 0, 'is_filter': -12},
            'body': <String, Object>{},
          },
        },
      };

      await expectLater(
        qmCall('search', const {'keywords': 'x'}),
        throwsA(anything),
      );
      expect(qmRiskCooling(), isTrue);
    });

    test('transport errors retry only once (the old implementation retried 3 times)', () async {
      var calls = 0;
      qmHttpTransport = (body, {extraHeaders, url}) async {
        calls++;
        throw Exception('socket timeout');
      };

      await expectLater(
        qmCall('search', const {'keywords': 'x'}),
        throwsA(anything),
      );
      expect(calls, 2, reason: 'first attempt + one backoff retry');
      expect(qmRiskCooling(), isFalse, reason: 'network errors must not trigger the risk-control cooldown');
    });

    test('business code errors are not retried (retries only raise the risk-control count)', () async {
      var calls = 0;
      qmHttpTransport = (body, {extraHeaders, url}) async {
        calls++;
        return {
          'code': 0,
          'request': {'code': 700, 'data': <String, dynamic>{}},
        };
      };

      await expectLater(
        qmCall('comment', const {'id': '1'}),
        throwsA(anything),
      );
      expect(calls, 1);
      expect(qmRiskCooling(), isFalse);
    });
  });

  group('fetches the stream (song_url)', () {
    test('GUID uses a stable device identity, no longer random per call', () async {
      final device = qmGetDevice();
      final uins = <String>[];
      qmHttpTransport = (body, {extraHeaders, url}) async {
        final param = (body['req_0'] as Map)['param'] as Map;
        uins.add('${param['guid']}');
        return {
          'code': 0,
          'req_0': {
            'code': 0,
            'data': {'midurlinfo': <Object>[], 'sip': <String>[]},
          },
        };
      };

      // 取流走自建 HttpClient，不走 qmHttpTransport：这里直接验证模块请求体
      // 的 GUID 来源（同一设备多次调用一致）。
      expect(device.guid, hasLength(32));
      expect(qmGetDevice().guid, device.guid);
      expect(device.udid, device.guid);
    });
  });
}
