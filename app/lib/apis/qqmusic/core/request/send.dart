// ArchoeraMvsync UI
// Copyright (C) 2026 Archoera && BetaStudio2
// SPDX-License-Identifier: AGPL-3.0-or-later

part of '../request.dart';

/// 重试次数与退避。
///
/// **只对传输级瞬时错误重试，且仅 1 次**：旧实现 `_maxRetry = 2`（共 3 次），
/// 叠加上层模块自己的 2 次重试，一次用户搜索最多能打出 9 个请求。实测同一
/// 出口连打 4 次即进入 `inner=2001` 风控，因此这里收到 1 次，并交给
/// [qmPaced] 统一限速。
const _maxRetry = 1;
const _retryBackoffMs = 400;

Future<void> _delay(int ms) => Future.delayed(Duration(milliseconds: ms));

/// 发送一次 musicu.fcg 请求，返回 request.data 的业务数据段。
///
/// [session] 为 false 时不先取匿名 session（热搜/评论/搜索等非必要接口）；
/// [comm] 可追加 comm 字段（如登录扫描接口的 tmeLoginType）。
Future<T> qmRequest<T>(
  String module,
  String method,
  Map<String, dynamic> param, {
  bool session = true,
  Map<String, dynamic>? comm,
}) async {
  // 全局风控冷却：命中过 risk 后的一段时间内直接失败，**不联网**。
  // 继续重试只会把限流阈值/处罚时间刷得更长（实测 2001 会持续数十秒）。
  final cooling = qmRiskCooldownRemaining();
  if (cooling > Duration.zero) {
    throw QmRequestException(
      currentL10n().qqErrRiskCooling(seconds: cooling.inSeconds + 1),
      kind: QmErrorKind.risk,
      inner: qmRiskInnerCode,
    );
  }
  if (session) await _ensureSession();

  Map<String, dynamic> buildBody() {
    final uin = qmGetQQMusicUin();
    final cookies = qmGetQQMusicCookies();
    final musickey = cookies['qm_keyst'] ?? cookies['qqmusic_key'];
    final loginType = qmLoginType();
    final baseComm = <String, Object>{
      ...qmGetCommonParams(),
      if (uin.isNotEmpty && uin != '0') ...{'uin': uin, 'qq': uin},
      if (musickey != null && musickey.isNotEmpty) ...{
        'authst': musickey,
        // 按实际登录类型（1=微信 / 2=QM）发送，而不是一律按 QM。
        'tmeLoginType': loginType,
      },
      if (session && _session.uid != null) 'uid': _session.uid!,
      if (session && _session.sid != null) 'sid': _session.sid!,
      if (session && _session.userip != null) 'userip': _session.userip!,
      ...?comm,
    };
    return {
      'comm': baseComm,
      'request': {'module': module, 'method': method, 'param': param},
    };
  }

  // 瞬时网络错误自动重试（带退避）；业务码错误：
  // - inner/outer = 2001（风控/限流）或 `meta.is_filter<0`（额外验证/风控过滤）
  //   **均不自动重试**，直接抛 risk 并记全局冷却（[qmNoteRisk]）；
  // - 鉴权失败（1000 未登录 / 2001 会话异常）先尝试刷新 musickey 重试一次；
  // - 其余非零业务码**不重试**（旧实现重试 2 次，与上层重试叠加过度）。
  Object? lastErr;
  var triedRefresh = false;
  for (var attempt = 0; attempt <= _maxRetry; attempt++) {
    try {
      final data = await qmPostRaw(buildBody());
      final outerCode = _codeOf(data['code']);
      final request = data['request'];
      final innerCode = request is Map ? _codeOf(request['code']) : 0;
      if (outerCode == 0 && innerCode == 0) {
        final reqData = request is Map ? request['data'] : null;
        final filterValue = _isFilterValueOf(reqData);
        if (filterValue != null) {
          // 服务端以 code 0 放行的「额外验证 / 风控过滤」响应（搜索/浏览类
          // 接口带 meta.is_filter）。归一到 qmRiskInnerCode 同一风控族，
          // 让 UI 冷却与「停止自动重试」逻辑一致；真实原因保留在 message。
          qmNoteRisk();
          throw QmRequestException(
            currentL10n().qqErrRiskFilter(filter: filterValue),
            kind: QmErrorKind.risk,
            outer: outerCode,
            inner: qmRiskInnerCode,
          );
        }
        qmNoteSuccess();
        return reqData as T;
      }
      // 鉴权失败：刷新凭据后重试一次（对齐上游 autoRefresh 语义）
      final isAuthError =
          qmGetQQMusicUin() != '0' &&
          outerCode == 0 &&
          (innerCode == 1000 || innerCode == qmRiskInnerCode);
      if (isAuthError && !triedRefresh) {
        triedRefresh = true;
        _invalidateSession();
        if (await refreshQMCredential()) {
          attempt = -1;
          continue;
        }
      }
      final risk = outerCode == qmRiskInnerCode || innerCode == qmRiskInnerCode;
      if (risk) {
        qmNoteRisk();
        throw QmRequestException(
          currentL10n().qqErrRiskBlocked(outer: outerCode, inner: innerCode),
          kind: QmErrorKind.risk,
          outer: outerCode,
          inner: innerCode,
        );
      }
      // 业务码错误不重试：参数错/无权限/资源不存在都不会因为重试而恢复，
      // 重试只会增加风控计数。
      throw QmRequestException(
        currentL10n().qqErrApiCode(outer: outerCode, inner: innerCode),
        kind: QmErrorKind.code,
        outer: outerCode,
        inner: innerCode,
      );
    } on QmRequestException {
      // 已归一为最终错误（risk 立即抛）：不再自动重试
      rethrow;
    } catch (err) {
      // 传输级（网络/超时/JSON）错误
      lastErr = err;
      if (attempt < _maxRetry) {
        await _delay(_retryBackoffMs * (attempt + 1));
        continue;
      }
    }
  }
  throw QmRequestException(
    currentL10n().qqErrRequestFailed(err: '$lastErr'),
    kind: QmErrorKind.transient,
    retryable: false,
  );
}
