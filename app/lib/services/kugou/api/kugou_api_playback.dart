// ArchoeraMvsync UI
// Copyright (C) 2026 Archoera && BetaStudio2
// SPDX-License-Identifier: AGPL-3.0-or-later

part of '../kugou_api.dart';

/// 播放地址解析、歌词、评论与网关请求入口。
mixin _KugouPlaybackMixin on _KugouApiBase, _KugouAuthMixin {
  /// 解析可播放 URL（gateway.kugou.com/v5/url）。
  ///
  /// [quality] 为音质档位（lq/sq/hq/lossless/hi-res），按
  /// KugouTrackInfo 品质链降级尝试；全部失败或无资源返回 null。
  Future<String?> resolvePlayUrl(
    KugouTrackInfo info, {
    String quality = 'hq',
  }) => _withRiskVerify(() async {
    // 档位 → 取链回退顺序。SQ 对应 128k、HQ 对应 320k（与
    // [KugouTrackInfo.keyFor] 的精确档位一致）；缺档时才逐步降级。
    const chains = <String, List<String>>{
      'lq': ['128k'],
      'sq': ['128k'],
      'hq': ['320k', '128k'],
      'lossless': ['flac', '320k', '128k'],
      'hi-res': ['flac24bit', 'flac', '320k', '128k'],
    };
    for (final q in chains[quality] ?? const <String>[]) {
      final hash = info.hashes[q];
      final qualityParam = KugouTrackInfo.qualityParam(q);
      if (hash == null || hash.isEmpty || qualityParam == null) continue;
      try {
        final url = await _tryUrl(
          hash,
          qualityParam,
          albumId: info.albumId,
          mixSongId: info.mixSongId,
        );
        if (url != null) return url;
      } on KgRiskVerifyException {
        // 风控不是“网络错误”，必须冒泡到验证流程，不能静默降级。
        rethrow;
      } catch (_) {
        // 网络错误继续降级
      }
    }
    return null;
  });

  /// 单档 URL 请求（dfid 用 register_dev 真实值，对齐 MoeKouMusic 后端
  /// 先 /register/dev 再 /song/url 的链路）。
  ///
  /// `status=2` 表示当前账号对该曲目无全曲权益；`IsFreePart=1` 可取 128k
  /// 试听片段（实测同一设备切换该参数即从 2 变 1），与 dfid 无关。
  Future<String?> _tryUrl(
    String hash,
    String qualityParam, {
    int? albumId,
    int? mixSongId,
  }) async {
    final dfid = await _getDfid();
    final ts = DateTime.now().millisecondsSinceEpoch ~/ 1000;
    final hashLc = hash.toLowerCase();

    final params = <String, dynamic>{
      ...kgSongUrlBase,
      // 带上曲目真实专辑/混音 id（对齐上游 song_url.js）；恒为 0 时部分
      // 曲目的授权/试听分支可能取不到直链。
      'album_id': albumId ?? 0,
      'album_audio_id': mixSongId ?? 0,
      'dfid': dfid,
      'mid': _device.mid,
      'uuid': '-',
      'appid': kgLiteAppid,
      'clienttime': ts,
      'hash': hashLc,
      'quality': qualityParam,
    };
    // 登录态注入 token/userid（对齐 request.js defaultParams：
    // `if (token) token; if (userid && userid !== 0) userid`）
    final uid = session?.userid ?? '';
    final token = session?.token ?? '';
    if (token.isNotEmpty) params['token'] = token;
    if (uid.isNotEmpty && uid != '0') params['userid'] = uid;
    params['key'] = kgSignKey(
      hashLc,
      _device.mid,
      int.tryParse(uid) ?? 0,
      kgLiteAppid,
      salt: kgLiteKeySalt,
    );
    params['signature'] = kgSignature(params, salt: kgLiteSignSalt);

    final uri = Uri.parse('$kgSongUrl?${kgQueryString(params)}');
    final body = await kgGet(
      uri,
      headers: {
        'User-Agent': kgAndroidUa,
        'x-router': 'trackercdn.kugou.com',
        'dfid': dfid,
        'clienttime': '$ts',
        'mid': _device.mid,
        'kg-rc': '1',
        'kg-thash': '5d816a0',
        'kg-rec': '1',
        'kg-rf': 'B9EDA08A64250DEFFBCADDEE00F8F25F',
      },
    );
    if (body is! Map<String, dynamic>) return null;

    final status = (body['status'] as num?)?.toInt() ?? 0;
    if (status == 1) {
      final urls = body['url'];
      if (urls is List && urls.isNotEmpty) {
        final first = urls.first?.toString() ?? '';
        if (first.isNotEmpty) return first;
      }
      return null;
    }
    // status=2：该曲目对当前账号没有全曲权益（需登录 / VIP / 已购），
    // **不是设备失效**。实测同一设备把 `IsFreePart` 置 1 会立刻变成
    // status=1 并返回 128k 试听直链，重新注册 dfid 不会改变结果；反复
    // 注册反而制造风控信号，因此这里不再重试。
    return null;
  }

  // ─── 歌词 ─────────────────────────────────────────────────────────

  /// 歌词：hash + 歌名 + 时长（秒）三元组匹配（KG 特有）。
  Future<KugouLyric?> lyric({
    required String hash,
    String name = '',
    int? durationSeconds,
  }) async {
    final seconds = durationSeconds ?? 0;
    final searchUri = Uri.parse(kgLyricSearchUrl).replace(
      queryParameters: {
        'ver': '1',
        'man': 'yes',
        'client': 'pc',
        'lrctxt': '1',
        'keyword': name,
        'hash': hash,
        'timelength': '$seconds',
      },
    );
    final searchResp = await kgGet(searchUri, headers: kgLyricHeaders);
    if (searchResp is! Map<String, dynamic>) return null;
    final candidates = searchResp['candidates'];
    if (candidates is! List || candidates.isEmpty) return null;
    final cand = candidates.first;
    if (cand is! Map<String, dynamic>) return null;

    final id = cand['id']?.toString() ?? '';
    final accesskey = cand['accesskey']?.toString() ?? '';
    if (id.isEmpty || accesskey.isEmpty) return null;
    final krctype = (cand['krctype'] as num?)?.toInt() ?? 0;
    final contenttype = (cand['contenttype'] as num?)?.toInt() ?? 0;
    final fmt = krctype == 1 && contenttype != 1 ? 'krc' : 'lrc';

    final dlUri = Uri.parse(kgLyricDownloadUrl).replace(
      queryParameters: {
        'ver': '1',
        'client': 'pc',
        'charset': 'utf8',
        'id': id,
        'accesskey': accesskey,
        'fmt': fmt,
      },
    );
    final dl = await kgGet(dlUri, headers: kgLyricHeaders);
    if (dl is! Map<String, dynamic>) return null;
    final content = dl['content']?.toString() ?? '';
    if (content.isEmpty) return null;

    if (dl['fmt']?.toString() == 'krc') {
      return decodeKrc(content);
    }
    return KugouLyric(
      lrc: utf8.decode(base64.decode(content), allowMalformed: true),
    );
  }

  /// 歌曲评论（mcomment commentsv2/getCommentWithLike；无需登录）。
  ///
  /// [hash] 为歌曲 hash；返回分页评论。评论条目的 `replys` 首个作为
  /// 引用回复（kgCommentFromKg 递归解析）。
  Future<KugouCommentPage> songComments(
    String hash, {
    int page = 1,
    int pagesize = 20,
  }) async {
    if (hash.isEmpty) {
      throw KgApiException(currentL10n().kgErrMissingHashComment);
    }
    final resp = await kgComments(hash, page: page, pagesize: pagesize);
    final listRaw = resp['list'];
    final list = listRaw is List
        ? listRaw
              .whereType<Map<String, dynamic>>()
              .map(kgCommentFromKg)
              .toList()
        : const <KugouComment>[];
    return KugouCommentPage(
      list: list,
      total: (resp['count'] as num?)?.toInt() ?? 0,
      page: page,
      limit: pagesize,
    );
  }

  // ─── 网关模块（对齐 KuGouMusicApi module/*.js，概念版 lite） ───────

  /// 网关请求快捷入口（注入设备与登录态；dfid 用真实注册值，失败回退 '-'）。
  Future<dynamic> _gateway(
    String path, {
    required String method,
    Map<String, dynamic>? query,
    Map<String, dynamic>? body,
    Map<String, String>? headers,
    String baseUrl = 'https://gateway.kugou.com',
    bool encryptKey = false,
  }) => _withRiskVerify(
    () async => kgGateway(
      path,
      method: method,
      query: query,
      body: body,
      headers: headers,
      baseUrl: baseUrl,
      encryptKey: encryptKey,
      dfid: await _safeDfid(),
      mid: _device.mid,
      token: session?.token,
      userid: session?.userid,
    ),
  );
}
