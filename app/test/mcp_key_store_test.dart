// ArchoeraMvsync UI
// Copyright (C) 2026 Archoera && BetaStudio2
// SPDX-License-Identifier: AGPL-3.0-or-later

// SEC-10：MCP 访问密钥存储单测——偏好 getter 的缓存优先/历史回退、
// prefs.json 历史明文清理，以及 X-Archoera-Key 日志脱敏。
import 'dart:convert';
import 'dart:io';

import 'package:archoera_mvsync/services/log/log.dart';
import 'package:archoera_mvsync/services/mcp/mcp_key_store.dart';
import 'package:archoera_mvsync/stores/app_prefs.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  setUp(McpKeyStore.reset);

  test('uidFor points at vault entry mcp:accessKey', () {
    expect(McpKeyStore.uidFor, 'mcp:accessKey');
  });

  test('the mcpAccessKey getter returns the vault cache first', () {
    McpKeyStore.setCached('vault-key');
    final prefs = AppPrefs(initialData: {mcpAccessKeyKey: 'legacy-key'});
    expect(prefs.mcpAccessKey, 'vault-key');
  });

  test('falls back to the legacy plaintext value in prefs.json when uncached (trimmed)', () {
    final prefs = AppPrefs(initialData: {mcpAccessKeyKey: '  legacy-key  '});
    expect(prefs.mcpAccessKey, 'legacy-key');
  });

  test('empty string when there is neither cache nor legacy value', () {
    final prefs = AppPrefs();
    expect(prefs.mcpAccessKey, '');
  });

  test('copyWithMcpAccessKey no longer writes the key back into data (SEC-10)', () {
    final prefs = AppPrefs(initialData: {mcpAccessKeyKey: 'old'});
    final next = prefs.copyWithMcpAccessKey('new-secret');
    expect(next.data.containsKey(mcpAccessKeyKey), isFalse);
    // 缓存/历史均无 → 空串（不会把 'new-secret' 明文留在偏好里）。
    expect(next.mcpAccessKey, '');
  });

  test('readLegacy / clearLegacy only remove the legacy plaintext key and keep other preferences', () {
    final dir = Directory.systemTemp.createTempSync('mcp-key-store');
    addTearDown(() => dir.deleteSync(recursive: true));
    final f = File('${dir.path}/prefs.json');
    f.writeAsStringSync(
      jsonEncode({mcpAccessKeyKey: 'legacy-key', 'mcp.port': 1234}),
    );

    expect(McpKeyStore.readLegacy(dir.path), 'legacy-key');

    McpKeyStore.clearLegacy(dir.path);
    final json = jsonDecode(f.readAsStringSync()) as Map<String, dynamic>;
    expect(json.containsKey(mcpAccessKeyKey), isFalse);
    expect(json['mcp.port'], 1234);
    // 幂等：再次清理不报错。
    McpKeyStore.clearLegacy(dir.path);
  });

  test('readLegacy returns null for missing / corrupted files', () {
    final dir = Directory.systemTemp.createTempSync('mcp-key-store-empty');
    addTearDown(() => dir.deleteSync(recursive: true));
    expect(McpKeyStore.readLegacy(dir.path), isNull);
    File('${dir.path}/prefs.json').writeAsStringSync('{ not json');
    expect(McpKeyStore.readLegacy(dir.path), isNull);
  });

  test('Log.scrub masks the X-Archoera-Key request header (SEC-10)', () {
    final out = Log.scrub('X-Archoera-Key: MCPSEKRIT');
    expect(out.contains('MCPSEKRIT'), isFalse);
    expect(out.startsWith('X-Archoera-Key: '), isTrue);
  });
}
