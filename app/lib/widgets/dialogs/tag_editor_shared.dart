// ArchoeraMvsync UI
// Copyright (C) 2026 Archoera && BetaStudio2
// SPDX-License-Identifier: AGPL-3.0-or-later

/// 单曲 / 批量元数据（标签）编辑弹窗的共享声明式构件。
///
/// 两个弹窗的表单骨架、封面草稿、单行提示与保存后刷新逻辑高度同构，差异只在
/// 「编辑对象（单曲 vs 多曲补丁）」与「字段可编辑性」。本库把这些同构部分收拢
/// 为一组声明式构件：宿主持有状态（文本控制器 / 封面草稿），只按**字段规格
/// 列表**声明本弹窗需要的行，差异以参数表达。
///
/// 注意：本库是独立 library（不是任一宿主弹窗的 `part`）。跨库符号一律公开
/// 命名，避免两个宿主的私有符号在各自的 part 域内重名冲突；仅供本库内部使用
/// 的构件仍保持 `_` 私有。
library;

import 'dart:async';
import 'dart:typed_data';

import 'package:file_selector/file_selector.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../../l10n/generated/app_localizations.dart';
import '../../services/scanner/library_store.dart';
import '../player/s_controls.dart';

import 'package:archoera_mvsync/eta/icon/eta_icons.dart';

part 'tag_editor_shared/tag_editor_fields.dart';
part 'tag_editor_shared/tag_editor_cover.dart';
part 'tag_editor_shared/tag_editor_chrome.dart';
