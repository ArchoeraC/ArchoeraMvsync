# 健壮性改进规划（基于 archoera-robustness-score.md）

> 状态：规划稿 · 2026-08-12。来源：`archoera-robustness-score.md`（综合 61/100）。定位：把评分报告路线图固化为可执行
> 计划，并标注与既有计划（凭据保险库 / 下载器身份隔离 / FFI 库布局 / 引擎事件推送降频）的衔接；2026-08-16 起引擎走
> **FFmpeg 默认主 + Zig 渐进替换**路线（`audio-kernel-zig.md`），涉及引擎的项以该路线为准。
> 目标：维持 80 分项（架构/性能/资源管理）；代码质量 65→70、运维 60→75、安全 55→80（凭据保险库承接）、错误处理
> 45→70、测试 30→55 —— 综合 61 → 第一二阶段 70+，全计划 80+。

## 方案（按投入产出比三阶段：1–4 低难度无架构改动 ｜ 5–9 中难度 ｜ 10–13 高难度）

1. **全局错误边界**（错误处理 +15）：`runZonedGuarded` + `FlutterError.onError` / `PlatformDispatcher.onError` 兜底，未捕获异常统一「记日志 + 用户可见降级提示」，不崩溃不静默。
2. **静默吞噬治理**（+10）：40+ 处 `catch (_) {}` 逐处审计，保留 UI 静默语义处改为「捕获 → debug 日志 → 静默返回」；共用统一日志入口，错误信息禁止携带 token/明文凭据。
3. **PR 触发 CI 构建**（运维 +10）：新增 `pull_request` 触发（路径过滤 `app/**`、`.github/**`），仅 compile + analyze，发布仍限 tag / `workflow_dispatch`。
4. **原子化 JSON 写入**（资源 +5）：落盘改「临时文件 + rename」，防中断产生半截文件。
5. **统一日志系统**（运维 +20）：Dart 统一入口（级别控制 + 滚动持久化 + 时长上限），原生层经 FFI 回传或独立文件、启动时合并；与错误边界/静默吞噬共用入口；token/cookie/密码自动掩码。
6. **HTTP 指数退避重试**（+10）：平台 API / 下载 / 流媒体统一「退避 + 抖动 + 上限」，仅重试网络/5xx/超时，4xx/鉴权/版权错误直达。
7. **Go Subsonic 单测**（测试 +10）：子查询/鉴权/参数化 SQL 覆盖（SQL 注入回归）。
8. **加密存储敏感凭据**（安全 +20）——**已由 `credential-vault-plan.md` 承接，不重复立项**。
9. **完善 Windows 支持**（运维 +10）——**已完成**（2026-08-11，提交 99f230b，CI 通过）：Windows 端不依赖 pkg-config，改 `find_path`/`find_library` 定位 vcpkg 库，triplet 用 `x64-windows-release` 仅编 Release，其他平台恢复 `pkg_check_modules REQUIRED`。
10. **Dart 核心业务单测**（+15）：playback_notifier / 平台 API 解析 / 队列逻辑。
11. **拆分 `PlaybackNotifier`**（质量 +10）：1274 行单文件按职责拆（播放核心 / FFT / 队列 / 事件）。
12. **依赖安全扫描**（安全 +10）——**已落地 2026-10-12（SEC-26）**：`dependabot.yml` + `security-audit.yml`（cargo audit / govulncheck / dotnet vulnerable）。
13. **提取平台 API 公共基类**（质量 +10）：酷狗/网易 API 结构相似度高，抽基类消除重复。

## 衔接、批次与验证

第 8 项由 `credential-vault-plan.md` 覆盖，第 9 项见 `ffi-libs-layout-plan.md`；`downloader-identity-plan.md` 与
`engine-event-push-plan.md` 不重叠。批次：1→2→3→4；5→6→7（凭据保险库独立推进）；10→11→12→13。

验证：`dart analyze` + `flutter test` + `cargo test` + `go test` 全绿；人为抛未捕获异常 → 不崩溃、有日志与用户提示；
`grep "catch (_)"` 显著下降且残留处有日志旁证；统一日志的级别/持久化/掩码生效；网络故障注入下退避 + 抖动 + 上限符合
预期、4xx 不重试（CI 不跑测试，门禁在本地）。
