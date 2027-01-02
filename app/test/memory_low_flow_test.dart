// ArchoeraMvsync UI
// Copyright (C) 2026 Archoera && BetaStudio2
// SPDX-License-Identifier: AGPL-3.0-or-later

// M3 观测：极低内存下“启动播放流”的动作（命中拒绝→回退 URL 分支）。
// 用本机回环 HttpServer 模拟在线音源；内存门禁注入 env 压低，不依赖引擎 .so
// （拒绝分支在 store 创建前返回，无需原生库）。
import 'dart:io';

import 'package:archoera_mvsync/services/playback/store_source.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test('very low memory (CEIL 8 MiB < floor 32 MiB) -> online playback rejects memory-only and falls back to the URL', () async {
    final payload = List<int>.generate(1 << 20, (i) => i & 0xFF); // 1 MiB
    final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    final fut = server.first.then((req) async {
      req.response.headers.contentLength = payload.length;
      req.response.add(payload);
      await req.response.close();
    });
    final url = 'http://127.0.0.1:${server.port}/x.flac';
    final r = await prepareWholeTrackStore(
      url,
      gateEnv: const {'ARCHOERA_MEMORY_CEIL_MB': '8'},
    ).done;
    await fut;
    await server.close(force: true);

    expect(r.ok, isFalse, reason: 'zero whole-track cache -> no store is built and memory-only is not started');
    expect(r.store, 0);
    expect(r.error, contains('回退 URL 路径'));
    // ignore: avoid_print
    print('[M3-observe] very low memory action: ${r.error} -> player falls back to engine URL direct connection');
  });

  test('capped: CEIL 48 / FLOOR 32 -> a 20 MiB track falls back (only up to 16 MiB stays memory-only)', () async {
    final payload = List<int>.generate(20 << 20, (i) => i & 0xFF); // 20 MiB
    final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    final fut = server.first.then((req) async {
      req.response.headers.contentLength = payload.length;
      req.response.add(payload);
      await req.response.close();
    });
    final url = 'http://127.0.0.1:${server.port}/x.flac';
    final r = await prepareWholeTrackStore(
      url,
      gateEnv: const {
        'ARCHOERA_MEMORY_CEIL_MB': '48',
        'ARCHOERA_MEMORY_FLOOR_MB': '32',
      },
    ).done;
    await fut;
    await server.close(force: true);
    expect(r.ok, isFalse);
    expect(r.error, contains('> 纯内存整首驻留上限 16777216'));
    // ignore: avoid_print
    print('[M3-observe] height cap action: ${r.error}');
  });

  test('M2.3b: session superseded -> cancel aborts the in-flight download (result cancelled, no store or fallback)', () async {
    // 慢速分块服务器（让下载进行中再取消）；客户端取消后写侧吞错退出。
    final payload = List<int>.generate(8 << 20, (i) => i & 0xFF); // 8 MiB
    final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    server.first.then((req) async {
      try {
        req.response.headers.contentLength = payload.length;
        const step = 64 * 1024;
        for (var i = 0; i < payload.length; i += step) {
          final end = i + step > payload.length ? payload.length : i + step;
          req.response.add(payload.sublist(i, end));
          await req.response.flush();
          await Future<void>.delayed(const Duration(milliseconds: 5));
        }
        await req.response.close();
      } catch (_) {
        // 客户端已取消：写侧异常直接结束（测试不关心）
      }
    });
    final url = 'http://127.0.0.1:${server.port}/slow.flac';
    final fetch = prepareWholeTrackStore(url);
    await Future<void>.delayed(const Duration(milliseconds: 80)); // 让拉流进行
    fetch.cancel();
    final r = await fetch.done.timeout(const Duration(seconds: 8));
    await server.close(force: true);

    expect(r.cancelled, isTrue, reason: 'should be cancelled after cancel (no fallback or dialog)');
    expect(r.store, 0);
    expect(r.error, isNull);
    // ignore: avoid_print
    print('[M2.3b] cancel action: in-flight download aborted, no SegStore leak/fallback');
  });
}
