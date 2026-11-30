// ArchoeraMvsync UI
// Copyright (C) 2026 Archoera && BetaStudio2
// SPDX-License-Identifier: AGPL-3.0-or-later

part of '../ttml_parser.dart';

// ---------------------------------------------------------------------------
// 轻量容错 XML 扫描器
// ---------------------------------------------------------------------------

/// 扫描器节点：元素（[name] 非空）或文本（[name] 为空，正文在 [text]）。
class _XmlNode {
  _XmlNode(this.name, this.attrs) : text = null;

  _XmlNode.text(this.text) : name = null, attrs = const <String, String>{};

  final String? name;
  final Map<String, String> attrs;
  final String? text;
  final List<_XmlNode> children = [];

  bool get isText => name == null;
  bool get isElement => name != null;
}

/// 极简容错 XML 扫描器：只保留元素 / 属性 / 文本，忽略注释、PI、DOCTYPE。
///
/// 不做命名空间校验、不做标签配对校验——TTML 描述性歌词不会嵌套同名标签；
/// 解析失败时调用方（[parseTtmlLyrics]）以 `try/catch` 兜底为空。
class _XmlScanner {
  _XmlScanner(this._src);

  final String _src;
  int _i = 0;

  /// 扫描整个文档，返回顶层节点序列。
  List<_XmlNode> parse() => _nodes();

  List<_XmlNode> _nodes() {
    final nodes = <_XmlNode>[];
    final sb = StringBuffer();
    while (_i < _src.length) {
      final lt = _src.indexOf('<', _i);
      if (lt < 0) {
        sb.write(_src.substring(_i));
        _i = _src.length;
        break;
      }
      if (lt > _i) {
        sb.write(_src.substring(_i, lt));
        _i = lt;
      }
      if (_src.startsWith('<!--', _i)) {
        final end = _src.indexOf('-->', _i + 4);
        _i = end < 0 ? _src.length : end + 3;
        continue;
      }
      if (_src.startsWith('<![CDATA[', _i)) {
        final end = _src.indexOf(']]>', _i + 9);
        final stop = end < 0 ? _src.length : end;
        sb.write(_src.substring(_i + 9, stop));
        _i = end < 0 ? _src.length : end + 3;
        continue;
      }
      if (_src.startsWith('<!', _i) || _src.startsWith('<?', _i)) {
        final close = _src.startsWith('<?', _i) ? '?>' : '>';
        final end = _src.indexOf(close, _i + 2);
        _i = end < 0 ? _src.length : end + close.length;
        continue;
      }
      if (_src.startsWith('</', _i)) {
        // 闭合标签：冲刷文本并交还上层（递归解析的自然边界）。
        _flush(nodes, sb);
        final end = _src.indexOf('>', _i + 2);
        _i = end < 0 ? _src.length : end + 1;
        return nodes;
      }
      final elem = _readElement();
      if (elem == null) {
        _i++;
        continue;
      }
      _flush(nodes, sb);
      nodes.add(elem);
    }
    _flush(nodes, sb);
    return nodes;
  }

  /// 读取一个起始标签（含属性），非自闭合时递归读取其子节点。
  _XmlNode? _readElement() {
    var j = _i + 1;
    final nameStart = j;
    while (j < _src.length && !_isNameEnd(_src.codeUnitAt(j))) {
      j++;
    }
    final name = _src.substring(nameStart, j);
    if (name.isEmpty) return null;

    final attrs = <String, String>{};
    var selfClosing = false;
    while (j < _src.length) {
      while (j < _src.length && _isWs(_src.codeUnitAt(j))) {
        j++;
      }
      if (j >= _src.length) break;
      final c = _src.codeUnitAt(j);
      if (c == 0x3E) {
        j++;
        break;
      }
      if (c == 0x2F) {
        selfClosing = true;
        j++;
        continue;
      }
      final aStart = j;
      while (j < _src.length) {
        final cc = _src.codeUnitAt(j);
        if (cc == 0x3D || cc == 0x3E || _isWs(cc) || cc == 0x2F) break;
        j++;
      }
      final aName = _src.substring(aStart, j);
      var aValue = '';
      while (j < _src.length && _isWs(_src.codeUnitAt(j))) {
        j++;
      }
      if (j < _src.length && _src.codeUnitAt(j) == 0x3D) {
        j++;
        while (j < _src.length && _isWs(_src.codeUnitAt(j))) {
          j++;
        }
        if (j < _src.length) {
          final q = _src.codeUnitAt(j);
          if (q == 0x22 || q == 0x27) {
            j++;
            final end = _src.indexOf(String.fromCharCode(q), j);
            final stop = end < 0 ? _src.length : end;
            aValue = _src.substring(j, stop);
            j = end < 0 ? _src.length : end + 1;
          } else {
            final vStart = j;
            while (j < _src.length &&
                !_isWs(_src.codeUnitAt(j)) &&
                _src.codeUnitAt(j) != 0x3E) {
              j++;
            }
            aValue = _src.substring(vStart, j);
          }
        }
      }
      if (aName.isNotEmpty) attrs[aName] = _decodeEntities(aValue);
    }
    _i = j;

    final node = _XmlNode(name, attrs);
    if (!selfClosing) node.children.addAll(_nodes());
    return node;
  }

  void _flush(List<_XmlNode> nodes, StringBuffer sb) {
    if (sb.isEmpty) return;
    nodes.add(_XmlNode.text(_decodeEntities(sb.toString())));
    sb.clear();
  }
}

bool _isWs(int c) =>
    c == 0x20 || c == 0x09 || c == 0x0A || c == 0x0D || c == 0x0C;

bool _isNameEnd(int c) => _isWs(c) || c == 0x2F || c == 0x3E;

/// 解码常见实体与数字实体；未识别的实体原样保留。
String _decodeEntities(String s) {
  if (!s.contains('&')) return s;
  final sb = StringBuffer();
  var i = 0;
  while (i < s.length) {
    final amp = s.indexOf('&', i);
    if (amp < 0) {
      sb.write(s.substring(i));
      break;
    }
    sb.write(s.substring(i, amp));
    final semi = s.indexOf(';', amp + 1);
    if (semi < 0) {
      sb.write(s.substring(amp));
      break;
    }
    final decoded = _decodeEntity(s.substring(amp + 1, semi));
    if (decoded == null) {
      sb.write(s.substring(amp, semi + 1));
    } else {
      sb.write(decoded);
    }
    i = semi + 1;
  }
  return sb.toString();
}

String? _decodeEntity(String e) {
  switch (e) {
    case 'amp':
      return '&';
    case 'lt':
      return '<';
    case 'gt':
      return '>';
    case 'quot':
      return '"';
    case 'apos':
      return "'";
    case 'nbsp':
      return '\u00A0';
  }
  if (e.startsWith('#x') || e.startsWith('#X')) {
    final v = int.tryParse(e.substring(2), radix: 16);
    return v == null || v < 0 || v > 0x10FFFF ? null : String.fromCharCode(v);
  }
  if (e.startsWith('#')) {
    final v = int.tryParse(e.substring(1));
    return v == null || v < 0 || v > 0x10FFFF ? null : String.fromCharCode(v);
  }
  return null;
}
