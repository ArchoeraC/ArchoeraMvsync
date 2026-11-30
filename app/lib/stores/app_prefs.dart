// ArchoeraMvsync UI
// Copyright (C) 2026 Archoera && BetaStudio2
// SPDX-License-Identifier: AGPL-3.0-or-later

import 'dart:async';
import 'dart:convert';
import 'dart:io' show Platform;

import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../services/log/log.dart';
import '../services/mcp/mcp_key_store.dart';
import '../services/playback/playback_session.dart';
import '../services/render/image_luminance.dart';
import '../services/search/query_log_file.dart';
import 'data_dir.dart';
import 'prefs_mcp.dart';
import 'prefs_app.dart';
import 'prefs_appearance.dart';
import 'prefs_audio_fx.dart';
import 'prefs_download.dart';
import 'prefs_easter_egg.dart';
import 'prefs_history.dart';
import 'prefs_lyrics.dart';
import 'prefs_player.dart';
import 'prefs_power.dart';
import 'prefs_preset.dart';
import 'prefs_render.dart';
import 'prefs_scrape.dart';
import 'prefs_scan.dart';
import 'prefs_search.dart';
import 'prefs_security.dart';
import 'prefs_source.dart';
import 'prefs_streaming.dart';
import 'prefs_shortcuts.dart';
import 'prefs_tag_rules.dart';
import '../utils/safe_file.dart';

export 'prefs_mcp.dart';
export 'prefs_app.dart';
export 'prefs_appearance.dart';
export 'prefs_audio_fx.dart';
export 'prefs_download.dart';
export 'prefs_easter_egg.dart';
export 'prefs_history.dart';
export 'prefs_lyrics.dart';
export 'prefs_player.dart';
export 'prefs_power.dart';
export 'prefs_preset.dart';
export 'prefs_render.dart';
export 'prefs_scrape.dart';
export 'prefs_scan.dart';
export 'prefs_search.dart';
export 'prefs_security.dart';
export 'prefs_source.dart';
export 'prefs_streaming.dart';
export 'prefs_shortcuts.dart';
export 'prefs_tag_rules.dart';

part 'app_prefs/playback.dart';
part 'app_prefs/appearance.dart';
part 'app_prefs/lyrics.dart';
part 'app_prefs/spectrum.dart';
part 'app_prefs/media.dart';
part 'app_prefs/misc.dart';

/// 应用偏好（轻量 JSON 文件持久化，存数据目录 `prefs.json`）。
///
/// 架构决策：Dart 只持轻量 UI 态/偏好（队列/历史/UI 偏好存 Dart 本地）；
/// 此处为 UI 偏好的最小实现，避免为单个开关引入 Hive/drift 依赖。
///
/// 字段按域拆在 `prefs_*.dart` 扩展文件中（PlayerPrefs / AppearancePrefs /
/// LyricsPrefs / DownloadPrefs / AppLevelPrefs / PowerPrefs / ScrapePrefs /
/// PresetPrefs），本文件统一 re-export 保持 `prefs.xxx` 调用点不变。
class AppPrefs {
  AppPrefs({Map<String, dynamic>? initialData}) : data = initialData ?? {};

  /// 偏好原始数据（各域扩展通过 [data] 读写对应键）。
  final Map<String, dynamic> data;

  /// 偏好文件路径：数据目录（`~/.local/share/ArchoeraMvsync`）。
  static String get filePath => '${resolveDataDir()}/prefs.json';

  static AppPrefs load() {
    try {
      // 安全读取：拒绝非普通文件（FIFO 会阻塞、符号链接会重定向）+ 长度上限。
      final text = SafeFile.readString(filePath);
      if (text == null) return AppPrefs();
      final json = jsonDecode(text);
      if (json is Map<String, dynamic>) return AppPrefs(initialData: json);
    } catch (_) {
      // 损坏的偏好文件：回退默认
    }
    return AppPrefs();
  }

  void save() {
    try {
      // SEC-10：MCP 访问密钥绝不以明文落 prefs.json（权威存储见 McpKeyStore）。
      // 双保险：即使内存 [data] 残留历史值，落盘前也剥离。
      data.remove(mcpAccessKeyKey);
      // 安全写入：同目录唯一临时名 + rename（符号链接只被替换、不被穿透）。
      SafeFile.writeAtomicString(
        filePath,
        const JsonEncoder.withIndent('  ').convert(data),
      );
    } catch (_) {
      // 持久化失败不阻塞（自用项目，偏好丢失可接受）
    }
  }
}

/// 当前偏好实时快照（由根组件 [ArchoeraMvsyncApp] 在偏好变化时刷新）。
///
/// 供 apis 层经 [readAppPref]（宿主运行时 `getSetting`）读取设置，避免
/// 启动期注入的偏好快照导致设置开关不生效。
AppPrefs? appPrefsSnapshot;

/// 按 key 读取当前偏好值（未就绪返回 null）；作为 [setRuntime] 的 getSetting。
dynamic readAppPref(String key) => appPrefsSnapshot?.data[key];

/// 图片背景亮度采样器（测试可覆盖为固定值）。
///
/// 真实采样要读盘 + 解码；widget 测试跑在 fake-async 里，文件句柄可能活到
/// tearDown 之后（Windows 上删临时目录会因文件占用失败），故测试环境默认
/// 返回 null（= 保留用户自己的遮罩），真实测量由独立单测覆盖。
final backgroundLuminanceSamplerProvider =
    Provider<Future<double?> Function(String path)>(
      (ref) => _defaultLuminanceSampler,
    );

Future<double?> _defaultLuminanceSampler(String path) {
  if (Platform.environment.containsKey('FLUTTER_TEST')) {
    return Future<double?>.value();
  }
  return sampleImageLuminance(path);
}

/// 偏好控制器（UI 读写入口；设置页切换后即时持久化）。
class AppPrefsNotifier extends Notifier<AppPrefs>
    with
        _AppPrefsPlaybackActions,
        _AppPrefsAppearanceActions,
        _AppPrefsLyricsActions,
        _AppPrefsSpectrumActions,
        _AppPrefsMediaActions,
        _AppPrefsMiscActions {
  /// 亮度采样请求序号：换图 / 清图后作废在途结果，避免旧图的下限覆盖新图。
  int _luminanceRequest = 0;

  @override
  AppPrefs build() {
    final prefs = AppPrefs.load();
    // 开发者模式是会话级开关（不持久化）：每次启动强制关闭。
    // 会话内其它设置变更的 save() 会把整个 data（含 developerMode）
    // 连带写盘，这里统一清掉上会话残留，保证内存与磁盘都以关闭态起步。
    // 开发者组件开关（FPS 监控等）同理会话级、默认全关，一并重置。
    if (prefs.developerMode || prefs.devFpsMonitor || prefs.devDownloadModule) {
      final reset = prefs
          .copyWithDeveloperMode(false)
          .copyWithDevFpsMonitor(false)
          .copyWithDevDownloadModule(false);
      reset.save();
      _refreshLuminanceIfNeeded(reset.backgroundImage);
      return reset;
    }
    _refreshLuminanceIfNeeded(prefs.backgroundImage);
    return prefs;
  }

  /// 设置图片背景配置（选图 / 模糊 / 遮罩 / 缩放）。
  ///
  /// [image] 为 null 时保留现有背景图；清除请显式传 [clearImage]=true。
  ///
  /// 选图后会在后台重新测量亮度（可读性遮罩下限）；采样完成前**保留**旧
  /// 下限，避免亮图换暗图时遮罩先掉下去再升回来造成闪动。
  void setBackground({
    String? image,
    bool clearImage = false,
    int? blur,
    double? dim,
    double? scale,
  }) {
    state = state.copyWithBackground(
      image: image,
      clearImage: clearImage,
      blur: blur,
      dim: dim,
      scale: scale,
    );
    state.save();
    if (clearImage) {
      // 作废在途采样：旧图的亮度不得再写回。
      _luminanceRequest++;
    } else if (image != null) {
      unawaited(_refreshLuminance(image));
    }
  }

  void _refreshLuminanceIfNeeded(String? image) {
    if (image == null || image.isEmpty) return;
    unawaited(_refreshLuminance(image));
  }

  /// 重新测量背景图亮度，并发布对应的可读性遮罩下限。
  ///
  /// 采样失败（文件被删 / 解码失败）时清掉缓存值，回落到用户自己的遮罩；
  /// 值没变则不重建 state、不写盘（启动时每次都会重采样，避免无谓 IO）。
  Future<void> _refreshLuminance(String path) async {
    final request = ++_luminanceRequest;
    double? luminance;
    try {
      luminance = await ref.read(backgroundLuminanceSamplerProvider)(path);
    } catch (_) {
      luminance = null;
    }
    if (!ref.mounted || request != _luminanceRequest) return;
    // 采样期间又换了图：结果已过期。
    if (state.backgroundImage != path) return;
    if (luminance == state.backgroundLuminance) return;
    state = state.copyWithBackground(
      luminance: luminance,
      clearLuminance: luminance == null,
    );
    state.save();
  }
}

final appPrefsProvider = NotifierProvider<AppPrefsNotifier, AppPrefs>(
  AppPrefsNotifier.new,
);
