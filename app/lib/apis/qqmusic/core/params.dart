// ArchoeraMvsync UI
// Copyright (C) 2026 Archoera && BetaStudio2
// SPDX-License-Identifier: AGPL-3.0-or-later

/// QM 模块入参读取与缺参返回（模块层共用的小 helper）。
///
/// [QmParams] 是调用方传入的非受控数据；这里只做读取，语义与各模块原写法
/// （`'${params[key] ?? ''}'`、`(params[key] as num?)?.toInt() ?? fallback`）
/// 完全一致——不 trim、不吞异常，避免悄悄改变参数校验结果。
library;

import 'types.dart';

/// [QmParams] 的共用读取扩展。
extension QmParamsRead on QmParams {
  /// 字符串参数：`'${params[key] ?? ''}'`（缺省为空串）。
  String text(String key) => '${this[key] ?? ''}';

  /// 数字参数：`(params[key] as num?)?.toInt() ?? [fallback]`。
  int number(String key, [int fallback = 0]) =>
      (this[key] as num?)?.toInt() ?? fallback;
}

/// 缺少必填参数时的 400 返回体。
///
/// 结构与各模块历史返回一致（`{code: 400, message: ...}`），调用方据此提示。
Map<String, dynamic> qmMissingParam(String message) => <String, dynamic>{
  'code': 400,
  'message': message,
};
