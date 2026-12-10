// ArchoeraMvsync UI
// Copyright (C) 2026 Archoera && BetaStudio2
// SPDX-License-Identifier: AGPL-3.0-or-later

/// 声明式「键 → 平台适配器」注册表。
///
/// 收藏（`CollectionPlatform`）与评论（`CommentPlatform`）两个注册表此前各自
/// 维护同一套同构代码：一个注册顺序列表、一份 `{for (p in all) p.source: p}`
/// 索引、以及 `?? fallback` 回退。这里收敛成一份只读声明：
/// - 注册顺序 = 展示顺序（[all]）；
/// - 键 = 适配器的 `source`（与 `Track.source` 对齐）；
/// - 未注册键统一回退到构造函数声明的兜底适配器（[resolve]）。
///
/// 注册表只在启动时构建一次、之后只读，因此无需失效或并发保护。
library;

/// 不可变的平台适配器索引（键 → 适配器）。
class PlatformAdapterRegistry<T> {
  PlatformAdapterRegistry({
    required List<T> adapters,
    required String Function(T adapter) keyOf,
    required this.fallbackKey,
  }) : _all = List<T>.unmodifiable(adapters),
       _byKey = {for (final adapter in adapters) keyOf(adapter): adapter};

  final List<T> _all;
  final Map<String, T> _byKey;

  /// 未注册键回退的键（构造函数声明，启动后不变）。
  final String fallbackKey;

  /// 全部已注册适配器（注册顺序）。
  List<T> get all => _all;

  /// 按键取适配器；未注册键回退到声明的兜底适配器。
  T resolve(String key) => _byKey[key] ?? _byKey[fallbackKey]!;

  /// 按键取适配器；未注册键返回 null（写操作前置判断用）。
  T? operator [](String key) => _byKey[key];

  /// 该键是否注册了专属适配器。
  bool contains(String key) => _byKey.containsKey(key);
}
