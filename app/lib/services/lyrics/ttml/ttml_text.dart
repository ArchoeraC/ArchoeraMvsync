// ArchoeraMvsync UI
// Copyright (C) 2026 Archoera && BetaStudio2
// SPDX-License-Identifier: AGPL-3.0-or-later

part of '../ttml_parser.dart';

// ---------------------------------------------------------------------------
// 译文语言择优
// ---------------------------------------------------------------------------

/// 从同行多个 `x-translation` 候选中挑一个。
///
/// 顺序：规范化后与 [preferredLang] 完全相同 → 基语言（`-` 前）相同 →
/// 候选全无语言标签时取第一个 → 否则无译文。
String? _pickTranslation(List<_Translation> cands, String preferredLang) {
  if (cands.isEmpty) return null;
  final want = _normalizeLang(preferredLang);
  for (final c in cands) {
    if (_hasLang(c) && _normalizeLang(c.lang!) == want) return c.text;
  }
  final wantBase = _baseLang(want);
  for (final c in cands) {
    if (_hasLang(c) && _baseLang(_normalizeLang(c.lang!)) == wantBase) {
      return c.text;
    }
  }
  if (cands.every((c) => !_hasLang(c))) return cands.first.text;
  return null;
}

bool _hasLang(_Translation c) => c.lang != null && c.lang!.trim().isNotEmpty;

String _normalizeLang(String s) => s.trim().toLowerCase().replaceAll('_', '-');

String _baseLang(String s) {
  final i = s.indexOf('-');
  return i < 0 ? s : s.substring(0, i);
}

// ---------------------------------------------------------------------------
// 背景行括号剥离
// ---------------------------------------------------------------------------

/// 剥掉背景行首个非空片段的开头 `(`/`（` 与末个非空片段的结尾 `)`/`）`。
void _stripBgParentheses(List<_Piece> pieces) {
  for (final p in pieces) {
    if (p.text.isEmpty) continue;
    final c = p.text.codeUnitAt(0);
    if (c == 0x28 || c == 0xFF08) p.text = p.text.substring(1);
    break;
  }
  for (var i = pieces.length - 1; i >= 0; i--) {
    final p = pieces[i];
    if (p.text.isEmpty) continue;
    final last = p.text.length - 1;
    final c = p.text.codeUnitAt(last);
    if (c == 0x29 || c == 0xFF09) p.text = p.text.substring(0, last);
    break;
  }
  pieces.removeWhere((p) => p.text.isEmpty);
}

// ---------------------------------------------------------------------------
// span 文本收集
// ---------------------------------------------------------------------------

/// 拼接 span 内文本，跳过嵌套的译文 / 音译 / 背景 span。
String _spanText(_XmlNode node) {
  final sb = StringBuffer();
  _collectText(node, sb);
  return sb.toString();
}

void _collectText(_XmlNode node, StringBuffer sb) {
  for (final c in node.children) {
    if (c.isText) {
      sb.write(c.text);
      continue;
    }
    if (!c.isElement || _localName(c.name!) != 'span') continue;
    final role = _attrLocal(c, 'role');
    if (role == 'x-bg' || role == 'x-translation' || role == 'x-roman') {
      continue;
    }
    _collectText(c, sb);
  }
}
