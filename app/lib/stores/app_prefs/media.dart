// ArchoeraMvsync UI
// Copyright (C) 2026 Archoera && BetaStudio2
// SPDX-License-Identifier: AGPL-3.0-or-later

part of '../app_prefs.dart';

mixin _AppPrefsMediaActions on Notifier<AppPrefs> {
  /// 设置下载配置（根目录 / 并发数 / 分组策略 / 默认音质 / 限速 /
  /// 文件名模板 / 记录上限）。
  void setDownload({
    String? rootDir,
    int? maxConcurrent,
    int? subdirStrategy,
    String? quality,
    int? speedLimit,
    String? filenameTemplate,
    int? historyLimit,
  }) {
    state = state.copyWithDownload(
      rootDir: rootDir,
      maxConcurrent: maxConcurrent,
      subdirStrategy: subdirStrategy,
      quality: quality,
      speedLimit: speedLimit,
      filenameTemplate: filenameTemplate,
      historyLimit: historyLimit,
    );
    state.save();
  }

  /// 设置设备指纹（首次启动生成后不变；持久化到 prefs）。
  ///
  /// 注入路径：download_controller init 引擎后 `setDownloaderIdentity` →
  /// Rust `archoera_downloader_set_identity`。清除数据时一并删除即可重置。
  void setDownloaderIdentity(String identityJson) {
    state = state.copyWithDownloaderIdentity(identityJson);
    state.save();
  }

  /// 动态设备指纹开关（默认关闭）：开启 = 回退旧版「每次启动随机」动态值，
  /// 关闭 = 持久化指纹。切换后由调用方调 `syncSessions()` 立即重注入/清除。
  void setDownloadDynamicFingerprint(bool value) {
    state = state.copyWithDownloadDynamicFingerprint(value);
    state.save();
  }

  /// 流媒体下载提示「不再提示」（勾选后不再弹提示）。
  void setDownloadStreamingNoticeDismissed(bool value) {
    state = state.copyWithDownloadStreamingNoticeDismissed(value);
    state.save();
  }

  /// 流媒体转码档位（original/high/medium/low，对下一首/重新解析生效）。
  void setStreamingQuality(String value) {
    state = state.copyWithStreamingQuality(value);
    state.save();
  }

  /// 设置播放历史记录开关（关闭 = 暂停记录，已有数据保留，历史页仍可
  /// 查看；重新开启后继续记录）。
  void setHistoryEnabled(bool value) {
    state = state.copyWithHistory(enabled: value);
    state.save();
  }

  /// 设置播放历史条数上限（null = 不限制，落盘 0；由设置页在变更后
  /// 调用 HistoryStore.trim 立即裁剪，本处只持久化偏好）。
  void setHistoryLimit(int? value) {
    state = state.copyWithHistory(limit: value);
    state.save();
  }

  /// 设置刮削配置（目录 + 数据源开关 + 写入选项 + 高级参数；
  /// 目录空列表 = 使用媒体库扫描目录）。
  void setScrape({
    List<String>? dirs,
    bool? useMusicBrainz,
    bool? useDeezer,
    bool? useItunes,
    bool? useNetease,
    bool? useQQMusic,
    bool? useKugou,
    bool? useKuwo,
    bool? useMigu,
    bool? useAcoustID,
    bool? embedMetadata,
    bool? embedCover,
    bool? embedLyrics,
    bool? skipScraped,
    int? workers,
    int? batchSize,
    int? maxRetries,
    String? organizeTargetDir,
    String? organizePattern,
  }) {
    state = state.copyWithScrape(
      dirs: dirs,
      useMusicBrainz: useMusicBrainz,
      useDeezer: useDeezer,
      useItunes: useItunes,
      useNetease: useNetease,
      useQQMusic: useQQMusic,
      useKugou: useKugou,
      useKuwo: useKuwo,
      useMigu: useMigu,
      useAcoustID: useAcoustID,
      embedMetadata: embedMetadata,
      embedCover: embedCover,
      embedLyrics: embedLyrics,
      skipScraped: skipScraped,
      workers: workers,
      batchSize: batchSize,
      maxRetries: maxRetries,
      organizeTargetDir: organizeTargetDir,
      organizePattern: organizePattern,
    );
    state.save();
  }

  /// 设置扫描配置（并行度 / 批大小 / 安全上限 / 额外扩展名；0 = 引擎默认）。
  void setScan({
    int? parallelism,
    int? batchSize,
    int? maxFileSizeMb,
    int? maxScanFiles,
    int? maxScanErrors,
    List<String>? extraExts,
    bool? analyzeLoudness,
  }) {
    state = state.copyWithScan(
      parallelism: parallelism,
      batchSize: batchSize,
      maxFileSizeMb: maxFileSizeMb,
      maxScanFiles: maxScanFiles,
      maxScanErrors: maxScanErrors,
      extraExts: extraExts,
      analyzeLoudness: analyzeLoudness,
    );
    state.save();
  }

  /// 设置强迫症配置（播放过滤 / 歌词还原 / 列表标签与副标题 / 性能模式）。
  void setPreset({
    bool? performanceMode,
    bool? fuckDjMode,
    bool? djEnhanced,
    String? djCustomKeywords,
    bool? uncensorProfanity,
    bool? hideVipTag,
    bool? hideQualityTag,
    bool? showSubtitle,
  }) {
    state = state.copyWithPreset(
      performanceMode: performanceMode,
      fuckDjMode: fuckDjMode,
      djEnhanced: djEnhanced,
      djCustomKeywords: djCustomKeywords,
      uncensorProfanity: uncensorProfanity,
      hideVipTag: hideVipTag,
      hideQualityTag: hideQualityTag,
      showSubtitle: showSubtitle,
    );
    state.save();
  }

  /// 设置性能模式（关闭所有动效 + 自动关闭音频频谱）。
  void setPerformanceMode(bool value) {
    state = state.copyWithPreset(performanceMode: value);
    state.save();
  }

  /// 节能模式：降低频谱取帧频率以节省 CPU（默认关，见 [AppPrefs.energySavingMode]）。
  void setEnergySaving(bool value) {
    state = state.copyWithPreset(energySavingMode: value);
    state.save();
  }

  /// 歌曲磁盘缓存开关（默认开，见 [AppPrefs.songCacheEnabled]）。
  void setSongCacheEnabled(bool value) {
    state = state.copyWithPreset(songCacheEnabled: value);
    state.save();
  }

  /// 歌曲磁盘缓存上限（MiB，见 [AppPrefs.songCacheLimitMiB]）。
  void setSongCacheLimitMiB(int value) {
    state = state.copyWithPreset(
      songCacheLimitMiB: value.clamp(
        songCacheLimitMinMiB,
        songCacheLimitMaxMiB,
      ),
    );
    state.save();
  }

  /// 歌词缓存上限（MiB）：传 null 表示不修改；传 0 表示无上限
  /// （[AppPrefs.lyricCacheLimitMiB] 返回 null）；其余按上下限收敛。
  void setLyricCacheLimitMiB(int? value) {
    if (value == null || value <= 0) {
      state = state.copyWithPreset(lyricCacheLimitMiB: 0); // 无上限
    } else {
      state = state.copyWithPreset(
        lyricCacheLimitMiB: value.clamp(
          lyricCacheLimitMinMiB,
          lyricCacheLimitMaxMiB,
        ),
      );
    }
    state.save();
  }

  /// 封面图片缓存上限（MiB）。**始终有上限**（封面是内存大户，不提供
  /// 「无上限」）；null / <=0 一律按最小值生效。
  void setImageCacheLimitMiB(int? value) {
    final mb = (value == null || value <= 0)
        ? imageCacheLimitMinMiB
        : value.clamp(imageCacheLimitMinMiB, imageCacheLimitMaxMiB);
    state = state.copyWithPreset(imageCacheLimitMiB: mb);
    state.save();
  }
}
