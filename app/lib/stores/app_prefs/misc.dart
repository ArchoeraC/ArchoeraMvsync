// ArchoeraMvsync UI
// Copyright (C) 2026 Archoera && BetaStudio2
// SPDX-License-Identifier: AGPL-3.0-or-later

part of '../app_prefs.dart';

mixin _AppPrefsMiscActions on Notifier<AppPrefs> {
  /// 设置「日志写入磁盘」开关（关闭后仅控制台）；即时对原生核心生效。
  void setLogToFile(bool value) {
    state = state.copyWithLogToFile(value);
    state.save();
    Log.setFileEnabled(value);
    // 查询日志与「日志落盘」同一开关：关闭即停止记录（不装配 sink）。
    QueryLogger.setEnabled(value, dataDir: resolveDataDir());
  }

  /// 设置标签文本规则「自定义预设」列表（编辑元数据弹窗保存/删除）。
  void setTagRuleCustomPresets(List<Map<String, dynamic>> presets) {
    state = state.copyWithTagRuleCustomPresets(presets);
    state.save();
  }

  /// 记录一条搜索历史（去重置顶、超上限裁尾部；对齐原项目 data store）。
  void addSearchHistory(String keyword) {
    final word = keyword.trim();
    if (word.isEmpty) return;
    final next = [word, ...state.searchHistory.where((e) => e != word)];
    final trimmed = next.length > maxSearchHistory
        ? next.sublist(0, maxSearchHistory)
        : next;
    state = state.copyWithSearchHistory(trimmed);
    state.save();
  }

  /// 移除单条搜索历史。
  void removeSearchHistory(String keyword) {
    final next = state.searchHistory.where((e) => e != keyword).toList();
    if (next.length == state.searchHistory.length) return;
    state = state.copyWithSearchHistory(next);
    state.save();
  }

  /// 清空全部搜索历史。
  void clearSearchHistory() {
    state = state.copyWithSearchHistory(const []);
    state.save();
  }

  /// 设置系统媒体会话同步（默认开）。
  void setMediaSession(bool value) {
    state = state.copyWithMediaSession(value);
    state.save();
  }

  /// 设置 archoera:// 协议注册（默认关）。
  void setRegisterProtocol(bool value) {
    state = state.copyWithRegisterProtocol(value);
    state.save();
  }

  /// 设置凭据加密方案（crypto/file/m1/m2a/m2b）。
  /// 由安全设置页在「销毁重建 + 冷切重启」后调用；重启后
  /// [VaultSessionStore]/[StreamingStore] 惰性重建按本偏好初始化。
  void setCredentialScheme(String value) {
    state = state.copyWithCredentialScheme(value);
    state.save();
  }

  /// 标记 m2a 恢复码已由用户确认抄写/保存（设置页持久提醒的消费标记）。
  void setM2aRecoveryAcked(bool value) {
    state = state.copyWithM2aRecoveryAcked(value);
    state.save();
  }

  /// 设置 Argon2id 强度预设（'low'|'medium'|'high'）。
  /// 由安全设置页在 `set-kdf` 成功重封装后调用持久化；重启/重新初始化
  /// m1/m2a 时按本预设选取参数。
  void setVaultKdfPreset(String value) {
    state = state.copyWithVaultKdfPreset(value);
    state.save();
  }

  /// 设置「关闭应用时」行为（ask=每次询问 / background=后台播放 / quit=直接退出）。
  void setCloseBehavior(String value) {
    state = state.copyWithCloseBehavior(value);
    state.save();
  }

  /// 设置系统关机/注销时的「即将退出」提示秒数（0~5；0 = 不提示）。
  void setShutdownNoticeSeconds(int seconds) {
    state = state.copyWithShutdownNoticeSeconds(seconds);
    state.save();
  }

  /// 设置「我喜欢 / 收藏 / 搜索」等页面的默认音源（`auto` = 自动）。
  void setDefaultSource(String value) {
    state = state.copyWithDefaultSource(value);
    state.save();
  }

  /// 设置本地曲库搜索索引开关（总开关 / `.lrc` / 歌词罗马音 / 歌词首字母子开关）。
  ///
  /// 同步刷新 [appPrefsSnapshot]：`SearchService` 经该快照判定启用态，
  /// 设置页切换后立即调用 `ensureIndex` / `deactivate` 才能读到新值，
  /// 无需等待应用根组件下一帧重建刷新快照。
  void setSearchIndex({
    bool? enabled,
    bool? indexLrc,
    bool? pinyin,
    bool? lyricsPinyin,
    bool? romajiLyrics,
    bool? initialsLyrics,
  }) {
    state = state.copyWithSearchIndex(
      enabled: enabled,
      indexLrc: indexLrc,
      pinyin: pinyin,
      lyricsPinyin: lyricsPinyin,
      romajiLyrics: romajiLyrics,
      initialsLyrics: initialsLyrics,
    );
    state.save();
    appPrefsSnapshot = state;
  }

  /// 设置开发者模式（隐藏下载接口的开关）。
  ///
  /// 会话级开关：不落盘（save() 会把整个 data 连带写盘，若持久化，
  /// 会话内其它设置变更也会把 developerMode 一起留下）。关闭应用后
  /// 下次启动自动回到关闭状态（见 build() 的强制重置）。
  ///
  /// **关闭开发者模式 = 全量关闭原则**：所有开发者组件（FPS 监控等）
  /// 一并复位，避免残留单独开启的组件。
  void setDeveloperMode(bool value) {
    var next = state.copyWithDeveloperMode(value);
    if (!value && next.devFpsMonitor) {
      next = next.copyWithDevFpsMonitor(false);
    }
    if (!value && next.devDownloadModule) {
      next = next.copyWithDevDownloadModule(false);
    }
    state = next;
  }

  /// 开发者「FPS/内存监控浮层」开关（会话级，默认关；仅在开发者模式
  /// 开启时生效——[FpsMonitorHost] 双重门控）。
  void setDevFpsMonitor(bool value) {
    state = state.copyWithDevFpsMonitor(value);
  }

  /// 开发者「下载模块」开关（会话级，默认关；仅在开发者模式开启时生效）。
  void setDevDownloadModule(bool value) {
    state = state.copyWithDevDownloadModule(value);
  }

  /// 设置节能模式总开关。
  void setPowerSaver(bool value) {
    state = state.copyWithPower(saver: value);
    state.save();
  }

  /// 设置「禁用系统休眠」。
  void setSuppressSleep(bool value) {
    state = state.copyWithPower(suppressSleep: value);
    state.save();
  }

  // ── 愚人节特供 · 奇怪的特效 ────────────────────────────────────

  /// 记录「奇怪的特效」已被开启的年份（当年设置项不再出现）。
  void setAprilFoolsUsedYear(int year) {
    state = state.copyWithAprilFoolsUsedYear(year);
    state.save();
  }

  // ── 快捷键 ────────────────────────────────────────────────────

  /// 设置某动作的快捷键绑定（空串 = 清除覆盖回默认）。
  void setShortcut(String id, String binding) {
    state = state.copyWithShortcut(id, binding);
    state.save();
  }

  /// 清除某动作覆盖（恢复默认绑定）。
  void resetShortcut(String id) {
    state = state.copyWithShortcut(id, null);
    state.save();
  }

  /// 清除全部覆盖（恢复所有默认绑定）。
  void resetAllShortcuts() {
    state = state.copyWithShortcutsCleared();
    state.save();
  }

  // ── MCP 接入（本地控制服务）──────────────────────────────────

  /// 设置 MCP 控制服务总开关（默认关；关闭即停止监听）。
  void setMcpEnabled(bool value) {
    state = state.copyWithMcpEnabled(value);
    state.save();
  }

  /// 设置监听端口（收敛 1024~65535；端口变更由宿主重启服务生效）。
  void setMcpPort(int value) {
    state = state.copyWithMcpPort(value);
    state.save();
  }

  /// 写入访问密钥（首次开启时由服务生成 128-bit 十六进制）。
  ///
  /// SEC-10：密钥权威存储为凭据保险库（[McpKeyStore]，异步写穿），同步缓存先
  /// 更新以保证服务即时取到；`prefs.json` 不再保留明文。方法保持同步（调用方
  /// 依赖），vault 写入经 [unawaited] 后台进行（失败仅告警，不影响本会话）。
  void setMcpAccessKey(String value) {
    McpKeyStore.setCached(value);
    state = state.copyWithMcpAccessKey('');
    state.save();
    unawaited(McpKeyStore.persist(resolveDataDir(), value));
  }

  /// 设置是否允许免密钥访问（默认关）。
  void setMcpAllowKeyless(bool value) {
    state = state.copyWithMcpAllowKeyless(value);
    state.save();
  }

  /// 设置是否允许局域网访问（默认关；开启后绑定 0.0.0.0）。
  void setMcpAllowLan(bool value) {
    state = state.copyWithMcpAllowLan(value);
    state.save();
  }

  /// 设置某能力组开关（默认全关）。
  void setMcpCapability(String id, bool value) {
    state = state.copyWithMcpCapability(id, value);
    state.save();
  }
}
