// ArchoeraMvsync UI
// Copyright (C) 2026 Archoera && BetaStudio2
// SPDX-License-Identifier: AGPL-3.0-or-later

/// 流媒体共享类型（对齐 shared/types/streaming.ts）。
library;

import 'streaming_errors.dart';
import 'streaming_session.dart';

/// 支持的流媒体服务器类型。
enum StreamingServerType {
  subsonic,
  navidrome,
  opensubsonic,
  airsonic,
  gonic,
  lms,
  jellyfin,
  emby,
  songloft;

  /// 按名称解析；未知返回 null。
  static StreamingServerType? tryParse(String? raw) {
    for (final t in StreamingServerType.values) {
      if (t.name == raw) return t;
    }
    return null;
  }
}

/// 各服务器类型的常用默认端口（表单提示 / 切换类型时预填）。
///
/// 只用于 UI 默认值：用户留空时仍按协议默认端口（http 80 / https 443）连接。
extension StreamingServerTypeDefaults on StreamingServerType {
  int get defaultPort => switch (this) {
    StreamingServerType.subsonic || StreamingServerType.airsonic => 4040,
    StreamingServerType.gonic => 4747,
    StreamingServerType.lms => 9000,
    StreamingServerType.jellyfin || StreamingServerType.emby => 8096,
    StreamingServerType.songloft => 58091,
    // Navidrome / OpenSubsonic 常见部署端口。
    _ => 4533,
  };
}

/// 服务器配置（可 JSON 序列化，用于本地持久化）。
///
/// 地址以「主机 + 端口」分开存储：[host]（localhost / 局域网 IP / 真实
/// IPv4 / IPv6 / 域名，不含 scheme 与端口）+ [port]。
class StreamingServerConfig {
  StreamingServerConfig({
    required this.id,
    required this.name,
    required this.type,
    required this.host,
    required this.username,
    required this.password,
    this.port,
    this.useHttps = false,
    this.accessToken,
    this.userId,
    this.lastConnected,
  });

  /// crypto.randomUUID() 风格 id。
  final String id;
  final String name;
  final StreamingServerType type;

  /// 服务器主机：localhost / 局域网 IP / 真实 IPv4 / IPv6 / 域名。
  /// 不含 scheme 与端口；IPv6 可带 `[ ]` 也可裸写（解析时自动补括号）。
  final String host;

  /// 端口。为 null 时用协议默认端口（http 80 / https 443）。
  final int? port;

  /// 是否使用 https。
  final bool useHttps;

  final String username;

  /// 明文密码。
  final String password;

  /// Jellyfin/Emby 鉴权后回填。
  final String? accessToken;

  /// Jellyfin/Emby 鉴权后回填的用户 ID。
  final String? userId;

  /// 最后一次连接成功的时间戳（ms）。
  final int? lastConnected;

  StreamingServerConfig copyWith({
    String? name,
    StreamingServerType? type,
    String? host,
    int? port,
    bool? useHttps,
    String? username,
    String? password,
    String? accessToken,
    String? userId,
    int? lastConnected,
  }) {
    return StreamingServerConfig(
      id: id,
      name: name ?? this.name,
      type: type ?? this.type,
      host: host ?? this.host,
      port: port ?? this.port,
      useHttps: useHttps ?? this.useHttps,
      username: username ?? this.username,
      password: password ?? this.password,
      accessToken: accessToken ?? this.accessToken,
      userId: userId ?? this.userId,
      lastConnected: lastConnected ?? this.lastConnected,
    );
  }

  /// 剥除敏感凭据（password / accessToken），仅保留可长期驻留的元数据
  /// （SEC-03：明文不得长驻 UI 状态；需要时经 [StreamingStore.loadSecret]
  /// 惰性解密后临时构造带凭据配置传客户端）。
  StreamingServerConfig withoutSecrets() => StreamingServerConfig(
    id: id,
    name: name,
    type: type,
    host: host,
    port: port,
    useHttps: useHttps,
    username: username,
    password: '',
    accessToken: null,
    userId: userId,
    lastConnected: lastConnected,
  );

  Map<String, dynamic> toJson() => {
    'id': id,
    'name': name,
    'type': type.name,
    'host': host,
    if (port != null) 'port': port,
    if (useHttps) 'useHttps': true,
    'username': username,
    'password': password,
    if (accessToken != null) 'accessToken': accessToken,
    if (userId != null) 'userId': userId,
    if (lastConnected != null) 'lastConnected': lastConnected,
  };

  factory StreamingServerConfig.fromJson(Map<String, dynamic> json) {
    final host = json['host']?.toString();
    int? port = (json['port'] as num?)?.toInt();
    var useHttps = json['useHttps'] == true;
    var resolvedHost = (host == null || host.isEmpty) ? '' : host;
    if ((host == null || host.isEmpty) && json['url'] != null) {
      // 旧格式迁移：从完整 url 拆出 host / port / scheme
      final legacy = Uri.tryParse(json['url'].toString());
      if (legacy != null) {
        resolvedHost = legacy.host;
        if (legacy.hasPort) port = legacy.port;
        useHttps = legacy.scheme == 'https';
      }
    }
    return StreamingServerConfig(
      id: json['id']?.toString() ?? newUuid(),
      name: json['name']?.toString() ?? '',
      type:
          StreamingServerType.tryParse(json['type']?.toString()) ??
          StreamingServerType.subsonic,
      host: resolvedHost,
      port: port,
      useHttps: useHttps,
      username: json['username']?.toString() ?? '',
      password: json['password']?.toString() ?? '',
      accessToken: json['accessToken']?.toString(),
      userId: json['userId']?.toString(),
      lastConnected: (json['lastConnected'] as num?)?.toInt(),
    );
  }
}

/// host 转 URI 可用形式：IPv6 裸地址（含冒号）自动补 `[ ]`。
String serverHostForUri(String host) {
  if (host.startsWith('[')) return host;
  if (host.contains(':')) return '[$host]';
  return host;
}

/// 解析连接基础地址（不含尾斜杠）：`scheme://host[:port]`。
String resolvedServerBaseUrl(StreamingServerConfig cfg) {
  final host = serverHostForUri(cfg.host);
  final scheme = cfg.useHttps ? 'https' : 'http';
  final port = cfg.port;
  if (port == null) return '$scheme://$host';
  return '$scheme://$host:$port';
}

/// 添加/编辑表单提交时的 payload。
class StreamingServerInput {
  const StreamingServerInput({
    required this.name,
    required this.type,
    required this.host,
    required this.username,
    required this.password,
    this.port,
    this.useHttps = false,
  });

  final String name;
  final StreamingServerType type;
  final String host;
  final int? port;
  final bool useHttps;
  final String username;
  final String password;
}

/// 连通性测试结果。
class StreamingPingResult {
  const StreamingPingResult({
    required this.ok,
    this.version,
    this.error,
    this.code,
  });

  final bool ok;

  /// 服务器版本号。
  final String? version;

  /// 失败描述。
  final String? error;

  /// 失败归类（仅 ok=false 时有意义）。
  final StreamingErrorCode? code;
}

/// Jellyfin/Emby 登录返回。
class StreamingAuthResult {
  const StreamingAuthResult({required this.accessToken, required this.userId});

  final String accessToken;
  final String userId;
}

/// 列表请求通用参数。
class StreamingListParams {
  const StreamingListParams({this.offset, this.limit});

  final int? offset;
  final int? limit;
}

/// 流媒体歌词结果。
///
/// [lrc] 为服务器返回的标准歌词文本；[wordByWord] 为服务器**自带**的逐字
/// 歌词（yrc/qrc/krc 原始文本），[wordFormat] 为对应格式。客户端不主动在
/// 线抓取逐字/罗马音——服务端没有就只用 [lrc]。
///
/// [translation] / [romaji] 同样只来自服务端（tlyric / rlyric），格式分别由
/// [translationFormat] / [romajiFormat] 标注。
class StreamingLyrics {
  const StreamingLyrics({
    this.lrc,
    this.wordByWord,
    this.wordFormat = 'lrc',
    this.translation,
    this.translationFormat,
    this.romaji,
    this.romajiFormat,
  });

  final String? lrc;
  final String? wordByWord;
  final String wordFormat;
  final String? translation;
  final String? translationFormat;
  final String? romaji;
  final String? romajiFormat;

  bool get hasLrc => lrc != null && lrc!.trim().isNotEmpty;

  bool get hasWordByWord => wordByWord != null && wordByWord!.trim().isNotEmpty;

  /// 是否有任何可展示的主歌词（标准或逐字）。
  bool get hasAny => hasLrc || hasWordByWord;
}
