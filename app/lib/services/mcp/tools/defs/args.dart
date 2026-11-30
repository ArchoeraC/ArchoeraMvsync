// ArchoeraMvsync UI
// Copyright (C) 2026 Archoera && BetaStudio2
// SPDX-License-Identifier: AGPL-3.0-or-later

part of '../../mcp_tools.dart';

// ── 参数解析（JSON 值 → 强类型；失败抛 invalid_argument）────────────────

Never _bad(String message) =>
    throw McpActionException('invalid_argument', message);

String? _optString(Map<String, dynamic> args, String key) {
  final v = args[key];
  if (v == null) return null;
  if (v is String) return v;
  _bad('参数 $key 必须是字符串');
}

String _reqString(Map<String, dynamic> args, String key) {
  final v = _optString(args, key);
  if (v == null || v.trim().isEmpty) _bad('缺少必填参数 $key');
  return v.trim();
}

int _optInt(
  Map<String, dynamic> args,
  String key, {
  int? min,
  int? max,
  int? fallback,
}) {
  final v = args[key];
  if (v == null) {
    if (fallback != null) return fallback;
    _bad('缺少必填参数 $key');
  }
  if (v is! num) _bad('参数 $key 必须是整数');
  final i = v.toInt();
  if (min != null && i < min) _bad('参数 $key 不能小于 $min');
  if (max != null && i > max) _bad('参数 $key 不能大于 $max');
  return i;
}

double _reqDouble(
  Map<String, dynamic> args,
  String key, {
  double? min,
  double? max,
}) {
  final v = args[key];
  if (v is! num) _bad('缺少必填数值参数 $key');
  final d = v.toDouble();
  if (min != null && d < min) _bad('参数 $key 不能小于 $min');
  if (max != null && d > max) _bad('参数 $key 不能大于 $max');
  return d;
}

bool _reqBool(Map<String, dynamic> args, String key) {
  final v = args[key];
  if (v is! bool) _bad('缺少必填布尔参数 $key');
  return v;
}

bool? _optBool(Map<String, dynamic> args, String key) {
  final v = args[key];
  if (v == null) return null;
  if (v is bool) return v;
  _bad('参数 $key 必须是布尔值');
}

/// 曲目引用参数 Schema（play_track / 收藏类工具共用）。
Map<String, Object?> _trackProperties() => {
  'ref': _stringProp('曲目引用（source:id）'),
  'track': {'type': 'object', 'description': '完整曲目对象（Track.toJson 形状）'},
  'source': _stringProp('音源（与 id 搭配）'),
  'id': _stringProp('曲目 id（与 source 搭配）'),
  'title': _stringProp('标题（无缓存时的最小曲目）'),
};

Map<String, Object?> _trackArgsSchema() => _schema(_trackProperties());

/// 工具输入 Schema 便捷构造。
Map<String, Object?> _schema(
  Map<String, Object?> properties, {
  List<String> required = const [],
}) => {
  'type': 'object',
  'properties': properties,
  'required': required,
  'additionalProperties': false,
};

Map<String, Object?> _stringProp(
  String description, {
  int? minLength,
  int? maxLength,
}) => {
  'type': 'string',
  'description': description,
  'minLength': ?minLength,
  'maxLength': ?maxLength,
};

Map<String, Object?> _intProp(
  String description, {
  int? min,
  int? max,
  int? default_,
}) => {
  'type': 'integer',
  'description': description,
  'minimum': ?min,
  'maximum': ?max,
  'default': ?default_,
};

Map<String, Object?> _numberProp(
  String description, {
  double? min,
  double? max,
}) => {
  'type': 'number',
  'description': description,
  'minimum': ?min,
  'maximum': ?max,
};

Map<String, Object?> _boolProp(String description) => {
  'type': 'boolean',
  'description': description,
};

Map<String, Object?> _enumProp(String description, List<String> values) => {
  'type': 'string',
  'description': description,
  'enum': values,
};

Map<String, Object?> _arrayProp(
  String description,
  Map<String, Object?> items,
) => {'type': 'array', 'description': description, 'items': items};
