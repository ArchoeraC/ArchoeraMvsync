// ArchoeraMvsync UI
// Copyright (C) 2026 Archoera && BetaStudio2
// SPDX-License-Identifier: AGPL-3.0-or-later

part of '../request.dart';

/// QM 错误分类（请求层归一后供上层展示/重试决策）。
enum QmErrorKind {
  /// 网络错误 / 超时 / 非 JSON 等瞬时问题（可自动重试后仍失败的最终态）。
  transient,

  /// 其它非零业务码（outer/inner 非 0 且未被识别为风控）。
  code,

  /// 风控 / 限流拦截（实测 inner=2001：`meta.is_filter=-12` + 空结果体）。
  risk,
}

/// QM 请求层异常：携带 outer/inner 业务码与分类。
///
/// - [retryable] 仅表示「请求层已做自动重试」的最终态；对风控（risk）错误，
///   请求层**不自动重试**（重试只会刷高风控阈值），交由上层提示后手动重试。
class QmRequestException implements Exception {
  const QmRequestException(
    this.message, {
    this.kind = QmErrorKind.code,
    this.outer,
    this.inner,
    this.retryable = false,
  });

  final String message;
  final QmErrorKind kind;
  final int? outer;
  final int? inner;
  final bool retryable;

  /// 展示用错误码（优先内码，其次外码）。
  int? get code => inner ?? outer;

  @override
  String toString() => message;
}

/// 风控 / 限流内码（实测 search 被拦时 `request.code=2001`，
/// `data.meta.is_filter=-12`、结果体为空）。供桌面等异构响应归一复用。
const int qmRiskInnerCode = 2001;

/// 探测「额外验证 / 风控过滤」响应：外层/内层 code 均为 0，但
/// `data.meta.is_filter` 为负（实测 -2 需额外验证 / -12 风控限流）且结果体被
/// 过滤为空。返回负的 is_filter 值；正常响应返回 null。
///
/// 不加此探测时，这类响应会被当作「成功空结果」静默返回，既不提示用户也
/// 不会进入 20s 冷却，容易造成反复重试把风控阈值刷得更高。
int? _isFilterValueOf(Object? reqData) {
  if (reqData is! Map) return null;
  final meta = reqData['meta'];
  if (meta is! Map) return null;
  final v = meta['is_filter'];
  if (v is num) {
    final iv = v.toInt();
    if (iv < 0) return iv;
  }
  return null;
}

/// 业务码解析：JSON 数字可能为 int/double，统一转 int。
int _codeOf(Object? v) => v is num ? v.toInt() : (int.tryParse('$v') ?? 0);
