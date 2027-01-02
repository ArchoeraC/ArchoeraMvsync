// ArchoeraMvsync UI
// Copyright (C) 2026 Archoera && BetaStudio2
// SPDX-License-Identifier: AGPL-3.0-or-later

/// KG API 封装（Dart 直连，对齐 apis/kugou + KuGouMusicApi）。
///
/// - 搜索：mobilecdn.kugou.com（带封面，http）→ 兜底 songsearch.kugou.com
/// - 取 URL：gateway.kugou.com/v5/url（android 签名 + key + 真实 dfid）
///   设备身份 [KugouDevice] 与 dfid 均安装级持久化；`status=2` 表示当前
///   账号对该曲目没有全曲权益（需登录 / VIP / 已购），与设备无关
/// - 歌词：lyrics.kugou.com 两步走（search → download），krc 用
///   XOR+zlib 解码（对齐 lx-music 的 KRC 逻辑）
///
/// 音质切换：按档位（lq/sq/hq/lossless/hi-res）映射 KG 品质
/// 链（128k/320k/flac/flac24bit），命中档位缺 hash 或请求失败时自动降级。
library;

import 'dart:async';
import 'dart:convert';

import 'package:flutter/foundation.dart';

import '../../apis/runtime.dart';
import '../../l10n/l10n.dart' show currentL10n;
import '../liked/liked_cache.dart';
import '../netease/netease_api.dart'
    show
        CoverItem,
        HotSearchItem,
        SearchResult,
        SuggestData,
        SuggestSimpleItem,
        SuggestSongItem;
import '../netease/track.dart';
import 'kugou_crypto.dart';
import 'kugou_device.dart';
import 'kugou_parse.dart';
import 'kugou_request.dart';
import 'kugou_risk.dart';
import 'kugou_types.dart';

export 'kugou_parse.dart';
export 'kugou_risk.dart';
export 'kugou_types.dart';

part 'api/kugou_api_auth.dart';
part 'api/kugou_api_playback.dart';
part 'api/kugou_api_search.dart';
part 'api/kugou_api_library.dart';
part 'api/kugou_api_discovery.dart';

/// 会话在宿主会话存储中的平台键。
const _kugouSessionPlatform = 'kugou';

/// 安装级设备身份在宿主会话存储中的平台键（与登录会话分离，
/// 退出登录不会丢设备，避免重登时变成「新设备」）。
const _kugouDevicePlatform = 'kugou_device';

/// KG API 封装。
class KugouApi extends _KugouApiBase
    with
        _KugouAuthMixin,
        _KugouPlaybackMixin,
        _KugouSearchMixin,
        _KugouLibraryMixin,
        _KugouDiscoveryMixin {}

/// 安装级设备/会话状态基座（供 part 文件的 mixin 共用）。
abstract class _KugouApiBase extends ChangeNotifier {
  _KugouApiBase() {
    _device = _restoreDevice();
    session = _restoreSession();
  }

  /// 安装级设备身份（GUID / MID / DEV / MAC / WebGL / dfid）。
  ///
  /// 同一安装跨进程复用；只有首次运行或显式重置才生成新设备。旧实现
  /// 每次启动随机 MID、每次取流随机 dfid，会被服务端当作设备农场。
  late KugouDevice _device;

  /// 进行中的 register_dev 请求（并发去重，避免同时注册出多个 dfid）。
  Future<String>? _dfidFuture;

  /// register_dev 失败后的短暂退避：网络异常时取流会按音质档位循环，
  /// 若每档都立刻重试注册，短时间密集的设备注册本身就是风控信号。
  static const _dfidRetryAfter = Duration(seconds: 90);
  DateTime? _dfidFailedAt;

  /// SSA 验证 UI 处理器；由 app 启动时注入（见 `app/bootstrap.dart`）。
  ///
  /// API 层只负责检测/协议，不直接依赖 Flutter 对话框；未注入时按
  /// [KgRiskVerifyRequiredException] 返回明确错误。
  KgRiskVerifyHandler? riskVerifyHandler;

  /// 验证对话框串行化：多个请求同时触发 SSA 时不弹多个窗口。
  Future<void> _verifyLock = Future.value();

  /// 登录会话（扫码成功 → token/userid；v5/url 注入后即可拿 VIP 曲目）。
  KugouSession? session;

  /// 是否已登录。
  bool get isLoggedIn => session != null;

  /// 当前设备身份（测试/诊断用；不要用它生成新的随机设备）。
  @visibleForTesting
  KugouDevice get device => _device;

  KugouDevice _restoreDevice() {
    final saved = getRuntime().sessionStore.get(_kugouDevicePlatform);
    if (saved.isNotEmpty) {
      final device = KugouDevice.fromJson(saved);
      // 旧版本没有设备记录时会走首次生成；部分字段缺失说明存储损坏，
      // 与其用空 DEV/WebGL 去登录，不如重建一套完整身份。
      if (device.guid.isNotEmpty &&
          device.mid.isNotEmpty &&
          device.dev.isNotEmpty &&
          device.webgl.isNotEmpty) {
        return device;
      }
    }
    // 首次运行：生成并立即持久化，后续启动复用同一套指纹。
    final device = KugouDevice.generate();
    getRuntime().sessionStore.save(_kugouDevicePlatform, device.toJson());
    return device;
  }

  void _persistDevice() {
    getRuntime().sessionStore.save(_kugouDevicePlatform, _device.toJson());
  }

  /// 从宿主会话存储恢复（跨重启保留登录态）。
  KugouSession? _restoreSession() {
    final saved = getRuntime().sessionStore.get(_kugouSessionPlatform);
    if (saved.isEmpty) return null;
    final session = KugouSession.fromJson(saved);
    if (session.token.isEmpty || session.userid.isEmpty) return null;
    return session;
  }

  /// 取真实 dfid：优先复用持久化值；并发调用合并为一次注册。
  Future<String> _getDfid() {
    final cached = _device.dfid;
    if (cached.isNotEmpty) return Future.value(cached);
    final pending = _dfidFuture;
    if (pending != null) return pending;
    final failedAt = _dfidFailedAt;
    if (failedAt != null &&
        DateTime.now().difference(failedAt) < _dfidRetryAfter) {
      return Future.error(
        KgApiException(currentL10n().kgErrRegisterDevRetry),
      );
    }
    final future =
        kgRegisterDevice(
              mid: _device.mid,
              guid: _device.guid,
              dfid: _device.dfid,
            )
            .then((dfid) {
              _dfidFailedAt = null;
              _device = _device.withDfid(dfid);
              _persistDevice();
              return dfid;
            })
            .onError((Object error, StackTrace stack) {
              _dfidFailedAt = DateTime.now();
              Error.throwWithStackTrace(error, stack);
            });
    _dfidFuture = future;
    return future.whenComplete(() {
      if (identical(_dfidFuture, future)) _dfidFuture = null;
    });
  }

  /// 网关请求用 dfid：优先真实注册值，注册失败回退 '-'（不阻断请求）。
  Future<String> _safeDfid() async {
    try {
      return await _getDfid();
    } catch (_) {
      return '-';
    }
  }

  /// `specialid`（纯数字旧 id）→ `global_specialid` 缓存。
  final Map<String, String> _globalCollectionIds = <String, String>{};

  /// 「我喜欢」歌单 listid（进程内缓存；未找到返回 null）。
  String? _likeListId;

  /// 「我喜欢」歌单公开 id（进程内缓存；无公开 id 返回 null）。
  String? _likeGid;
}
