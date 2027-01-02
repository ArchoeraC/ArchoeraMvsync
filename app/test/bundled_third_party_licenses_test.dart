// ArchoeraMvsync UI
// Copyright (C) 2026 Archoera && BetaStudio2
// SPDX-License-Identifier: AGPL-3.0-or-later

/// 随包第三方开源依赖与其许可正文（`assets/licenses/`）回归测试：
/// 资源随包可得、分组聚合正确，且满足「第三方开源许可」弹窗的排版约定。
library;

import 'package:flutter/services.dart' show rootBundle;
import 'package:flutter_test/flutter_test.dart';

import 'package:archoera_mvsync/licenses/bundled_third_party_licenses.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('the third-party manifest is complete with non-empty metadata', () {
    expect(bundledThirdPartyLicenses, isNotEmpty);
    for (final license in bundledThirdPartyLicenses) {
      expect(license.name.trim(), isNotEmpty, reason: 'the component name must not be empty');
      expect(license.licenseId.trim(), isNotEmpty, reason: 'the license id must not be empty');
      expect(license.homeUrl.trim(), isNotEmpty, reason: 'the upstream url must not be empty');
    }
    // 覆盖随包原生 / 托管依赖的关键组件。
    final names = bundledThirdPartyLicenses.map((l) => l.name).toList();
    // scanner / indexer
    expect(names, contains('ToolGood.Words'));
    expect(names, contains('Microsoft.Data.Sqlite'));
    expect(names, contains('TagLibSharp'));
    // 运行库
    expect(names, contains('libopus'));
    expect(names, contains('FFmpeg'));
    expect(names, contains('Unicode'));
    // audio-engine 逐项
    expect(names, contains('mbedTLS'));
    expect(names, contains('WavPack'));
    expect(names, contains('dsd2pcm'));
    expect(names, contains('kissfft'));
    expect(names, contains('signalsmith-stretch'));
    expect(names, contains('OpenCORE / PV-AMR'));
    expect(names, contains('minimp3'));
    expect(names, contains('stb_vorbis'));
    expect(names, contains('miniaudio'));
    // scraper（加密后端为内嵌 Rust staticlib，不再声明系统 OpenSSL）
    expect(names, contains('libcurl'));
    expect(
      names,
      contains('scraper — Rust crates（aes/md-5/sha1/num-bigint/getrandom）'),
    );
    expect(names, contains('SQLite3'));
    expect(names, contains('nlohmann_json'));
    // songloft（Go 运行时）分组条目
    expect(names.any((n) => n.startsWith('songloft —')), isTrue);
    expect(names, contains('memchr'));
    expect(names, contains('ncm-api-rs'));
  });

  test('entries with a non-empty assetPath have bundled assets with non-empty bodies', () async {
    for (final license in bundledThirdPartyLicenses) {
      final path = license.assetPath;
      expect(
        path,
        anyOf(isNull, startsWith('assets/licenses/')),
        reason: 'the ${license.name} license body must live under assets/licenses/',
      );
      if (path == null) continue;
      final body = await rootBundle.loadString(path);
      expect(body.trim(), isNotEmpty, reason: '"$path" body must not be empty');
    }
  });

  test('the generic license text list (bundledLicenseTextAssets) is fully bundled', () async {
    // 13 类随包许可正文（含本程序第一方 AGPL-3.0；字体 / 图标正文由「字体署名」弹窗负责，不在此列）。
    expect(bundledLicenseTextAssets, hasLength(13));
    for (final path in bundledLicenseTextAssets) {
      expect(path, startsWith('assets/licenses/'));
      final body = await rootBundle.loadString(path);
      expect(body.trim(), isNotEmpty, reason: '"$path" body must not be empty');
    }
  });

  test('native dependency groups: merged by license body with the body starting with a newline', () async {
    final sections = await loadBundledThirdPartyLicenseSections();
    expect(sections, isNotEmpty);

    final titles = sections.map((s) => s.$1).toList();
    // Apache-2.0 组应合并 ToolGood.Words、SQLitePCLRaw（及 mbedTLS / Rust 加密 crates …）。
    final apache = titles.firstWhere((t) => t.startsWith('Apache-2.0'));
    expect(apache, contains('ToolGood.Words'));
    expect(apache, contains('SQLitePCLRaw（core / bundle / config / provider）'));
    expect(apache, contains('mbedTLS'));
    expect(apache, contains('scraper — Rust crates'));
    // BSD-3-Clause 组应合并 libopus / WavPack / kissfft 等。
    final bsd = titles.firstWhere((t) => t.startsWith('BSD-3-Clause'));
    expect(bsd, contains('libopus'));
    expect(bsd, contains('WavPack'));
    expect(bsd, contains('kissfft'));

    final all = sections.map((s) => s.$2).join('\n');
    expect(all, contains('Apache License'));
    expect(all, contains('MIT License'));
    expect(all, contains('GNU LESSER GENERAL PUBLIC LICENSE'));
    expect(all, contains('UNICODE LICENSE V3'));
    expect(all, contains('Redistribution and use in source and binary forms'));
    expect(all, contains('Mozilla Public License Version 2.0'));

    for (final (title, body) in sections) {
      expect(title.trim(), isNotEmpty);
      expect(body.trim(), isNotEmpty, reason: '"$title" body must not be empty');
      expect(body.startsWith('\n\n'), isTrue, reason: 'the body must start with a newline (sectioned rendering with the title)');
    }
  });

  test('empty assetPath entries land in the "public domain / no bundled text" note without crashing', () async {
    final noText = bundledThirdPartyLicenses
        .where((l) => l.assetPath == null)
        .toList();
    // 公有领域 / 系统库动态链接：SQLite、miniaudio、libcurl 等。
    expect(noText, isNotEmpty);
    expect(noText.map((l) => l.name), contains('libcurl'));

    final sections = await loadBundledThirdPartyLicenseSections();
    final titles = sections.map((s) => s.$1).toList();
    final noteTitle = titles.firstWhere(
      (t) => t.startsWith('公有领域 / 无随包正文'),
      orElse: () => '',
    );
    expect(noteTitle, isNotEmpty, reason: 'empty assetPath entries must land in the note section');

    final note = sections.firstWhere((s) => s.$1 == noteTitle).$2;
    for (final license in noText) {
      expect(
        note,
        contains(license.name),
        reason: '"${license.name}" must appear in the note for entries without a body',
      );
    }
  });

  test('13 bundled license texts: either referenced by a component or listed as a fallback at the dialog end', () async {
    final sections = await loadBundledThirdPartyLicenseSections();
    final titles = sections.map((s) => s.$1).toList();

    for (final path in bundledLicenseTextAssets) {
      final referenced = bundledThirdPartyLicenses.any(
        (l) => l.assetPath == path,
      );
      final name = path.split('/').last.replaceFirst(RegExp(r'\.txt$'), '');
      if (!referenced) {
        // 未被任何组件引用者，必须在弹窗末尾兜底列出。
        expect(
          titles,
          contains('其他随包许可正文 — $name'),
          reason: 'an unreferenced "$path" must be listed at the end of the dialog',
        );
      }
    }
    // ISC 当前未被任何随包原生组件直接引用 → 走兜底分支。
    expect(titles, contains('其他随包许可正文 — ISC'), reason: 'the ISC body must be listed as a fallback');
  });

  test('Dart/Flutter package groups are parseable (may be empty under test)', () async {
    // LicenseRegistry 在测试环境通常无登记；此调用不得抛异常。
    final sections = await loadFlutterPackageLicenseSections();
    for (final (title, body) in sections) {
      expect(title.trim(), isNotEmpty);
      expect(body.startsWith('\n\n'), isTrue);
    }
  });
}
