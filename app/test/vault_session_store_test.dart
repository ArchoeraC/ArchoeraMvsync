// ArchoeraMvsync UI
// Copyright (C) 2026 Archoera && BetaStudio2
// SPDX-License-Identifier: AGPL-3.0-or-later

import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:archoera_mvsync/services/security/vault_process.dart';
import 'package:archoera_mvsync/services/streaming/streaming_store.dart';
import 'package:archoera_mvsync/services/streaming/streaming_types.dart';
import 'package:archoera_mvsync/stores/vault_session_store.dart';

/// vault 会话存储端到端冒烟测试（对真实 `archoera-vault` NativeAOT 二进制）：
///   1. save → 落盘 → 重建 store 回读一致（写穿缓存 + 串行持久化）
///   2. clear → vault 条目删除 → 重建后为空
///   3. 旧明文 `netease_session.json` 首启迁移进 vault 并删除明文文件
///   4. destroy 后 vault 文件消失（密文不可恢复）
///   5. 'S' slots：m1（口令）/ m2a（口令 + 恢复码）/ m2b（本机免密）解锁 + 往返
///
/// 运行前提（headless 无 Secret Service 时）：
///   ARCHOERA_VAULT_BIN=core/vault-rs/build/archoera-vault-test
///   ARCHOERA_VAULT_BACKEND=file
///   （指向测试构建 + 选择生产 FileStore 文件密钥后端；先跑 core/vault-rs/build-test.sh。
///   生产二进制与测试构建存储行为一致、仅构建标记不同，VaultProcess 默认路径校验
///   PROD 标记，测试二进制只能经显式 ARCHOERA_VAULT_BIN 供测试/CI 使用。
///   SEC-19 后不再有测试明文存储后门。）
/// 二进制经 dev 兜底解析：cwd=app/ → app/core/vault-rs/build/archoera-vault。
void main() {
  // 测试二进制标记校验需要 ARCHOERA_VAULT_BIN 指向 TEST 构建（见文件头运行前提）；
  // 未设置时 dev 兜底会解析到 PROD 二进制 → 标记断言必然失败，跳过该用例（CI 会设）。
  final skipNoTestBin = Platform.environment['ARCHOERA_VAULT_BIN'] == null
      ? '需要 ARCHOERA_VAULT_BIN 指向测试构建（见文件头运行前提）'
      : null;

  final skipNoVault = Platform.environment['ARCHOERA_VAULT_BIN'] == null
      ? '需要 ARCHOERA_VAULT_BIN 指向测试构建'
      : null;

  Future<Directory> makeTmp(String prefix) async {
    final tmp = await Directory.systemTemp.createTemp(prefix);
    addTearDown(() => tmp.deleteSync(recursive: true));
    return tmp;
  }

  test('save/clear persist + read back consistently after rebuild', () async {
    final tmp = await makeTmp('vault_store_test');

    final store = VaultSessionStore(dataDir: tmp.path);
    await store.initialize();
    if (!store.vaultAvailable) {
      markTestSkipped('vault unavailable (missing binary or OS secure storage), skipping persistence assertion');
      return;
    }

    store.save('kugou', {'token': 'tok-1', 'userid': '42'});
    store.save('netease', {'MUSIC_U': 'cookie-x'});
    await store.flush();

    // 重建 store（模拟重启）：从 vault 解密加载
    final reloaded = VaultSessionStore(dataDir: tmp.path);
    await reloaded.initialize();
    expect(reloaded.get('kugou'), {'token': 'tok-1', 'userid': '42'});
    expect(reloaded.get('netease'), {'MUSIC_U': 'cookie-x'});

    // 磁盘无明文（credentials.vault 与份额文件均不含明文串）
    final files = tmp.listSync(recursive: true).whereType<File>();
    for (final f in files) {
      final bytes = f.readAsBytesSync();
      final text = utf8.decode(bytes, allowMalformed: true);
      expect(text.contains('tok-1'), isFalse, reason: '${f.path} must not contain plaintext');
      expect(text.contains('cookie-x'), isFalse, reason: '${f.path} must not contain plaintext');
    }

    // clear → 条目删除
    store.clear('kugou');
    await store.flush();
    final reloaded2 = VaultSessionStore(dataDir: tmp.path);
    await reloaded2.initialize();
    expect(reloaded2.get('kugou'), isEmpty);
    expect(reloaded2.get('netease'), {'MUSIC_U': 'cookie-x'});
  });

  test('crypto scheme (LEGACY): lazy init-crypto by default -> crypto mode + read-back round trip + no plaintext', () async {
    final tmp = await makeTmp('vault_crypto_store');

    // 默认 defaultScheme='crypto'（推荐稳定）：未初始化库惰性走 init-crypto
    final store = VaultSessionStore(dataDir: tmp.path);
    await store.initialize();
    if (!store.vaultAvailable) {
      markTestSkipped('vault unavailable, skipping persistence assertion');
      return;
    }
    expect(store.mode, 'crypto', reason: 'the default prefs initialize the LEGACY crypto scheme');

    store.save('kugou', {'token': 'crypto-tok'});
    store.save('netease', {'MUSIC_U': 'crypto-cookie'});
    await store.flush();

    // 重建 store（模拟重启）：模式保持 crypto，数据回读一致
    final reloaded = VaultSessionStore(dataDir: tmp.path);
    await reloaded.initialize();
    expect(reloaded.mode, 'crypto');
    expect(reloaded.get('kugou'), {'token': 'crypto-tok'});
    expect(reloaded.get('netease'), {'MUSIC_U': 'crypto-cookie'});

    // 磁盘无明文（vault 文件与份额文件均不含明文串）
    for (final f in tmp.listSync(recursive: true).whereType<File>()) {
      final text = utf8.decode(f.readAsBytesSync(), allowMalformed: true);
      expect(text.contains('crypto-tok'), isFalse, reason: '${f.path} must not contain plaintext');
      expect(
        text.contains('crypto-cookie'),
        isFalse,
        reason: '${f.path} must not contain plaintext',
      );
    }
  });

  test('m2a scheme + missing library: no silent downgrade to crypto, waits for explicit init', () async {
    final tmp = await makeTmp('vault_m2a_missing');
    final store = VaultSessionStore(dataDir: tmp.path, defaultScheme: 'm2a');
    await store.initialize();
    if (!store.vaultAvailable) {
      markTestSkipped('vault unavailable, skipping');
      return;
    }
    // 关键：绝不 auto-init 成单因子 crypto（安全降级 + pref/容器不一致）
    expect(
      File('${tmp.path}/credentials.vault').existsSync(),
      isFalse,
      reason: 'm2a needs a user factor, so no container may be auto-initialized when the library is missing',
    );
    expect(store.mode, isNull, reason: 'stays uninitialized and leaves it to the UI init gate');
    expect(store.needsPassword, isTrue, reason: 'should prompt for a passphrase (explicit user init/unlock) instead of silently creating a vault');
  }, skip: skipNoVault);

  test('m2a locked: save() does not write and is not marked failed (2026-10-14 incident: the startup failure was misread)', () async {
    final tmp = await makeTmp('vault_locked_write');
    await VaultProcess.initM2a(
      tmp.path,
      'pw-123',
      kdfM: 8192,
      kdfT: 1,
      kdfP: 1,
    );

    // 新会话（未解锁）：m2a → needsPassword
    final store = VaultSessionStore(dataDir: tmp.path, defaultScheme: 'm2a');
    await store.initialize();
    expect(store.needsPassword, isTrue, reason: 'm2a not unlocked in this session');

    store.save('netease', {'MUSIC_U': 'locked-write-should-not-persist'});
    await store.flush();

    // ① 库内**没有**写入该条目（锁定态不落盘，登录态仅内存）
    expect(
      await VaultProcess.get(tmp.path, 'session:netease', password: 'pw-123'),
      isNull,
      reason: 'locked-state writes must be skipped silently (nothing persisted)',
    );
    // ② 状态未被污染：仍需解锁、未标为可用
    expect(store.needsPassword, isTrue);
    expect(store.vaultAvailable, isFalse, reason: 'the locked-state failure must not mark the vault broken/unusable');
  }, skip: skipNoVault);

  test('m2a scheme + missing library: the write path must not silently create a crypto vault (safe downgrade + pref/container mismatch)', () async {
    final tmp = await makeTmp('vault_missing_write');
    final store = VaultSessionStore(dataDir: tmp.path, defaultScheme: 'm2a');
    await store.initialize();
    store.save('netease', {'MUSIC_U': 'x'});
    await store.flush();
    expect(
      File('${tmp.path}/credentials.vault').existsSync(),
      isFalse,
      reason: 'schemes needing a user factor: the write path must not lazily create a crypto vault when the library is missing',
    );
  }, skip: skipNoVault);

  test(
    'file scheme: defaultScheme=file lazily init-file -> crypto mode + backend file + round trip',
    () async {
      final tmp = await makeTmp('vault_file_store');

      final store = VaultSessionStore(dataDir: tmp.path, defaultScheme: 'file');
      await store.initialize();
      if (!store.vaultAvailable) {
        markTestSkipped('vault unavailable, skipping persistence assertion');
        return;
      }
      expect(store.mode, 'crypto');
      expect(
        await VaultProcess.backend(tmp.path),
        'file',
        reason: 'the file scheme backend fingerprint should be file',
      );

      store.save('kugou', {'token': 'file-tok'});
      await store.flush();
      final reloaded = VaultSessionStore(
        dataDir: tmp.path,
        defaultScheme: 'file',
      );
      await reloaded.initialize();
      expect(reloaded.get('kugou'), {'token': 'file-tok'});
    },
  );

  test('the legacy plaintext netease_session.json migrates on first launch and is deleted', () async {
    final tmp = await makeTmp('vault_migrate_test');

    // 预置旧明文文件（旧 FileSessionStore 格式：platform → cookies）
    final legacy = File('${tmp.path}/netease_session.json');
    legacy.writeAsStringSync(
      jsonEncode({
        'kugou': {'token': 'legacy-token', 'userid': '7'},
        'netease': {'MUSIC_U': 'legacy-cookie'},
      }),
    );

    final store = VaultSessionStore(dataDir: tmp.path);
    await store.initialize();
    if (!store.vaultAvailable) {
      markTestSkipped('vault unavailable, skipping migration assertion');
      return;
    }

    // 迁移后：内存可见 + 明文文件已删 + 重建仍可回读（已入 vault）
    expect(store.get('kugou'), {'token': 'legacy-token', 'userid': '7'});
    expect(store.get('netease'), {'MUSIC_U': 'legacy-cookie'});
    expect(legacy.existsSync(), isFalse, reason: 'a successful migration deletes the legacy plaintext file');

    final reloaded = VaultSessionStore(dataDir: tmp.path);
    await reloaded.initialize();
    expect(reloaded.get('kugou'), {'token': 'legacy-token', 'userid': '7'});
    expect(reloaded.get('netease'), {'MUSIC_U': 'legacy-cookie'});
  });

  test('vault files are gone after destroy (ciphertext unrecoverable)', () async {
    final tmp = await makeTmp('vault_destroy_test');

    final store = VaultSessionStore(dataDir: tmp.path);
    await store.initialize();
    if (!store.vaultAvailable) {
      markTestSkipped('vault unavailable, skipping destroy assertion');
      return;
    }
    store.save('kugou', {'token': 't', 'userid': '1'});
    await store.flush();
    final vaultFile = File('${tmp.path}/credentials.vault');
    expect(vaultFile.existsSync(), isTrue);

    // 全量销毁（安全设置页「清除会话」同一链路：删授权侧份额 + vault 文件）
    await VaultProcess.destroy(tmp.path);
    expect(vaultFile.existsSync(), isFalse, reason: 'destroy deletes the vault files');

    // destroy 后重建 store：无会话可加载
    final reloaded = VaultSessionStore(dataDir: tmp.path);
    await reloaded.initialize();
    expect(reloaded.get('kugou'), isEmpty);
  });

  test('slots m1: initM1 + passphrase unlock + read back + wrong passphrase rejected', () async {
    final tmp = await makeTmp('vault_m1_store');
    if (!VaultProcess.available) {
      markTestSkipped('vault unavailable (missing binary), skipping m1 assertion');
      return;
    }

    const pw = '会话-口令-42';
    await VaultProcess.initM1(tmp.path, pw);
    // 注意：Store 读取的 uid 带 `session:` 前缀（VaultSessionStore._uidFor）
    await VaultProcess.set(
      tmp.path,
      'session:kugou',
      jsonEncode({'token': 'tok-m1s'}),
      password: pw,
    );

    // 重建 store（模拟重启）：m1 未解锁 → needsPassword（不静默降级）
    final store = VaultSessionStore(dataDir: tmp.path);
    await store.initialize();
    expect(store.mode, 'm1');
    expect(store.needsPassword, isTrue, reason: 'm1 locked state sets needsPassword');
    expect(store.vaultAvailable, isFalse);
    expect(store.get('kugou'), isEmpty);

    // 正确口令 → 解锁成功，数据从 vault 回读
    expect(await store.unlockWithPassword(pw), isTrue);
    expect(store.needsPassword, isFalse);
    expect(store.vaultAvailable, isTrue);
    expect(store.get('kugou'), {'token': 'tok-m1s'});

    // 解锁后持久化带口令：清空落盘 → 重建后解锁回读为空
    store.clear('kugou');
    await store.flush();
    final reloaded = VaultSessionStore(dataDir: tmp.path);
    await reloaded.initialize();
    expect(reloaded.needsPassword, isTrue);
    expect(await reloaded.unlockWithPassword(pw), isTrue);
    expect(reloaded.get('kugou'), isEmpty);

    // 错误口令 → 解锁失败，保持 needsPassword（最后：触发退避不影响后续）
    expect(await reloaded.unlockWithPassword('wrong'), isFalse);
    expect(reloaded.needsPassword, isTrue);
  });

  test('slots m2a: passphrase unlock + recovery code unlock after device.key loss + persistence after recovery', () async {
    final tmp = await makeTmp('vault_m2a_store');
    if (!VaultProcess.available) {
      markTestSkipped('vault unavailable (missing binary), skipping m2a assertion');
      return;
    }

    const pw = 'm2a-会话-7';
    final res = await VaultProcess.initM2a(tmp.path, pw);
    expect(res.recoveryCode, isNotEmpty);
    await VaultProcess.set(
      tmp.path,
      'session:kugou',
      jsonEncode({'token': 'tok-m2a'}),
      password: pw,
    );

    // 口令路径解锁
    final store = VaultSessionStore(dataDir: tmp.path);
    await store.initialize();
    expect(store.mode, 'm2a');
    expect(store.needsPassword, isTrue);
    expect(await store.unlockWithPassword(pw), isTrue);
    expect(store.get('kugou'), {'token': 'tok-m2a'});

    // 删除 device.key：口令路径转 NEED_RECOVERY（不误报解锁成功）
    File('${tmp.path}/device.key').deleteSync();
    final broken = VaultSessionStore(dataDir: tmp.path);
    await broken.initialize();
    expect(await broken.unlockWithPassword(pw), isFalse);
    expect(
      broken.needsRecovery,
      isTrue,
      reason: 'a missing device.key sets needsRecovery',
    );

    // 恢复码解锁 → 数据回读；恢复后持久化随恢复码落库
    expect(await broken.recover(res.recoveryCode), isTrue);
    expect(broken.needsRecovery, isFalse);
    expect(broken.get('kugou'), {'token': 'tok-m2a'});
    broken.save('kugou', {'token': 'tok-m2a-2'});
    await broken.flush();

    final re = VaultSessionStore(dataDir: tmp.path);
    await re.initialize();
    expect(await re.recover(res.recoveryCode), isTrue);
    expect(re.get('kugou'), {'token': 'tok-m2a-2'});
  });

  test('slots m2b: initM2b machine-bound passwordless load + persistence round trip', () async {
    final tmp = await makeTmp('vault_m2b_store');
    if (!VaultProcess.available) {
      markTestSkipped('vault unavailable (missing binary), skipping m2b assertion');
      return;
    }

    await VaultProcess.initM2b(tmp.path);
    await VaultProcess.set(
      tmp.path,
      'session:kugou',
      jsonEncode({'token': 'tok-m2b'}),
    );

    final store = VaultSessionStore(dataDir: tmp.path);
    await store.initialize();
    expect(store.mode, 'm2b');
    expect(store.needsPassword, isFalse);
    expect(store.vaultAvailable, isTrue);
    expect(store.get('kugou'), {'token': 'tok-m2b'});

    store.save('netease', {'MUSIC_U': 'm2b-cookie'});
    await store.flush();
    final reloaded = VaultSessionStore(dataDir: tmp.path);
    await reloaded.initialize();
    expect(reloaded.get('netease'), {'MUSIC_U': 'm2b-cookie'});
  });

  test('StreamingStore m1: preload sets needsPassword, credentials readable after unlock', () async {
    final tmp = await makeTmp('vault_ss_m1');
    addTearDown(StreamingStore.resetForTest);

    if (!VaultProcess.available) {
      markTestSkipped('vault unavailable (missing binary), skipping streaming m1 assertion');
      return;
    }

    const pw = '流媒体-口令-7';
    await VaultProcess.initM1(tmp.path, pw);

    // 先解锁再保存：凭据带会话口令入 vault
    StreamingStore.resetForTest();
    StreamingStore.dataDirOverride = tmp.path;
    expect(await StreamingStore.unlockWithPassword(pw), isTrue);
    expect(StreamingStore.needsPassword, isFalse);
    StreamingStore.save([
      StreamingServerConfig(
        id: 'srv1',
        name: 'Demo',
        type: StreamingServerType.subsonic,
        host: '192.168.1.2',
        username: 'alice',
        password: 'pw-x',
      ),
    ], 'srv1');
    await StreamingStore.flush();

    // 模拟重启（内存态清空）：m1 未解锁 → needsPassword
    StreamingStore.resetForTest();
    StreamingStore.dataDirOverride = tmp.path;
    await StreamingStore.preloadSecrets();
    expect(
      StreamingStore.needsPassword,
      isTrue,
      reason: 'm1 locked preload sets needsPassword',
    );

    // 正确口令解锁：解锁本身不批量解密（SEC-03），凭据经 loadSecret 惰性回读
    expect(await StreamingStore.unlockWithPassword(pw), isTrue);
    expect(StreamingStore.needsPassword, isFalse);
    expect(
      StreamingStore.load().servers.first.password,
      isEmpty,
      reason: 'unlock must not decrypt in bulk',
    );
    await StreamingStore.loadSecret('srv1');
    final loaded = StreamingStore.load().servers.first;
    expect(loaded.password, 'pw-x');

    // 错误口令 → 解锁失败，保持 needsPassword（最后：触发退避不影响后续）
    StreamingStore.resetForTest();
    StreamingStore.dataDirOverride = tmp.path;
    await StreamingStore.preloadSecrets();
    expect(
      await StreamingStore.unlockWithPassword('wrong'),
      isFalse,
      reason: 'a wrong passphrase must not report a successful unlock',
    );
    expect(StreamingStore.needsPassword, isTrue);
  });

  test('uninitialized: mode() returns null (prefs provide the fallback, crypto by default)', () async {
    final tmp = await makeTmp('vault_mode_uninit');
    if (!VaultProcess.available) {
      markTestSkipped('vault unavailable (missing binary), skipping uninitialized assertion');
      return;
    }
    expect(await VaultProcess.isInitialized(tmp.path), isFalse);
    // 未登录/全新数据目录：vault 尚未初始化，模式为 null（不虚构默认），
    // 具体加密方案由 prefs 偏好（默认 crypto）兜底展示
    expect(await VaultProcess.mode(tmp.path), isNull);
  });

  test('plain scheme: lazily initializes the plaintext vault -> plain mode + round trip + plaintext readable on disk', () async {
    final tmp = await makeTmp('vault_plain_store');
    final store = VaultSessionStore(dataDir: tmp.path, defaultScheme: 'plain');
    await store.initialize();
    if (!store.vaultAvailable) {
      markTestSkipped('vault unavailable (missing binary), skipping plain assertion');
      return;
    }
    expect(store.mode, 'plain', reason: 'defaultScheme=plain lazily initializes the plaintext vault');

    store.save('kugou', {'token': 'plain-tok', 'userid': '7'});
    await store.flush();

    final reloaded = VaultSessionStore(
      dataDir: tmp.path,
      defaultScheme: 'plain',
    );
    await reloaded.initialize();
    expect(reloaded.mode, 'plain');
    expect(reloaded.get('kugou'), {'token': 'plain-tok', 'userid': '7'});

    // 明文模式的语义就是「磁盘可直接读」——不是故障。
    final raw = utf8.decode(
      File('${tmp.path}/credentials.vault').readAsBytesSync(),
      allowMalformed: true,
    );
    expect(raw, contains('plain-tok'));
    expect(raw, contains('userid'));
  });

  test('test binary marker check: marked TEST and not PROD (conditional compilation and production check semantics)', () async {
    if (!VaultProcess.available) {
      markTestSkipped('vault unavailable (missing binary), skipping');
      return;
    }
    final bin = VaultProcess.binary; // ARCHOERA_VAULT_BIN 指向测试二进制
    final r = await Process.run(bin, ['--version']);
    expect(r.exitCode, 0);
    final out = r.stdout as String;
    // 测试构建须为 TEST 标记；生产标记校验（contains PROD）据此拒绝测试二进制
    expect(out, contains('ARCHOERA-VAULT-TEST'));
    expect(out, isNot(contains('ARCHOERA-VAULT-PROD')));
  }, skip: skipNoTestBin);
}
