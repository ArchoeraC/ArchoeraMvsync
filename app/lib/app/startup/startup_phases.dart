// ArchoeraMvsync UI
// Copyright (C) 2026 Archoera && BetaStudio2
// SPDX-License-Identifier: AGPL-3.0-or-later

/// 启动阶段：把 `main()` 原有的一条长顺序流程拆成单一职责的命名阶段。
///
/// **顺序即契约**：`main.dart` 按声明顺序调用阶段函数（[mountSecondInstanceNotice]
/// 是阶段 5 的子步骤，由 [claimSingleInstance] 在非首实例路径调用）。每个阶段内部
/// 保留拆分前的执行顺序、跳过条件与日志文案；进程级退出（提权拒绝 / 单实例失败 /
/// 深链转发成功或失败）仍在原位置直接 `exit(...)`，不用「返回状态再统一退出」
/// 改写，避免退出语义漂移。
///
/// 返回 `false` 表示「启动到此为止」：第二实例已由本文件呈现提示页
/// （见 [mountSecondInstanceNotice]），调用方直接返回即可。
library;

import 'dart:async';
import 'dart:io';
import 'dart:ui' show PlatformDispatcher;

import 'package:material_ui/material_ui.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../apis/runtime.dart';
import '../../l10n/generated/app_localizations.dart';
import '../../l10n/l10n.dart';
import '../../services/deeplink/deep_link_router.dart';
import '../../services/log/log.dart';
import '../../services/mcp/mcp_key_store.dart';
import '../../services/platform/linux_backend.dart';
import '../../services/platform/platform_capabilities.dart';
import '../../services/platform/window_decor.dart';
import '../../services/platform/window_material.dart';
import '../../services/platform/window_resize.dart';
import '../../services/power/frame_governor.dart';
import '../../services/scanner/sqlite_preload.dart';
import '../../services/search/query_log_file.dart';
import '../../services/security/vault_process.dart';
import '../../services/streaming/streaming_store.dart';
import '../../stores/app_prefs.dart';
import '../../stores/data_dir.dart';
import '../../stores/vault_session_store.dart';
import '../../utils/app_version.dart';
import '../../widgets/common/tray_integration.dart';
import '../app.dart';
import '../elevation_gate.dart';
import '../watermark.dart';
import 'second_instance_app.dart';
import 'startup_support.dart';

/// 阶段 1 · preflight：Flutter binding / 水印锚点 / 数据目录 / 偏好。
///
/// 返回本次启动复用的偏好实例（后续阶段共享，不再重复读取）。
Future<AppPrefs> initHostEnvironment() async {
  // 全局帧节流 Binding（节能模式渲染层）：必须最先初始化——既是 Flutter
  // binding，也让后续窗口操作（原生窗口 FFI / 单实例分支）可用。
  PowerSavingFrameBinding.ensureInitialized();
  // 防伪锚点：把 'ARCHOERA DESIGNED' 编译进内核/AOT 快照字符串表
  // （见 app/watermark.dart；勿删，反编译识别非官方重新打包）。
  archoeraWatermarkAnchor();
  // 品牌改名：使用新的 ArchoeraMvsync 数据目录，不迁移旧 ArchoeraMusic
  // （旧目录原样保留；迁移跨盘/保险库文件锁不稳定，已撤掉）。
  await ensureDataDir();
  // 偏好先读一次（后面复用同一实例）：其中 `logToFile` 控制日志是否落盘。
  return AppPrefs.load();
}

/// 阶段 2 · logging：统一日志 / 崩溃捕获 / 未捕获异常纳入日志。
void initLogging(AppPrefs prefs) {
  // 统一日志：尽早初始化。原生核心（libarchoera_log）写穿 stderr（带色）
  // 与 `<dataDir>/logs/archoera.log`（单文件、硬上限 4 MiB、超限原地截断，
  // 不生成 .1/.2/.3；可在设置页关闭落盘）。Dart 与各原生层共用同一格式与
  // 落盘路径；核心缺失时降级为 Dart 等价格式化输出。
  Log.init(
    dir: '${resolveDataDir()}/logs',
    level: logLevelFromEnv(),
    fileEnabled: prefs.logToFile,
  );
  // 原生层硬崩溃（SIGSEGV / SIGBUS / SIGABRT…）不会经过任何 Dart 异常通道，
  // 统一日志只会「说到一半就没了」。安装信号级崩溃捕获后，终止前会把信号、
  // 崩溃线程、调用栈与最近日志写进 `<dataDir>/logs/crash-*.txt`，随后照常
  // 重新抛出（保留 core dump）。见 docs/troubleshooting.md §0。
  Log.installCrashHandler();
  // 启动标记：与退出标记配对，用于区分「闪退」与「被外部结束 / 正常退出」。
  Log.i(
    'startup',
    'ArchoeraMvsync startup pid=$pid platform=${Platform.operatingSystem} '
        'logLevel=${Log.minLevel.label}',
  );
  // 查询日志（本机 JSONL，供 T2-7 助词容错矩阵分析）：与「日志落盘」同一开关，
  // 关闭时不装配 sink（记录调用变成零成本 no-op）。
  QueryLogger.configure(dataDir: resolveDataDir(), prefs: prefs);
  // 未捕获异常纳入 ERROR（含 isolate/Flutter 框架错误）。不再调 presentError：
  // 完整异常+栈已由统一日志输出，presentError 会经 debugPrint 再打一遍造成重复。
  FlutterError.onError = (details) {
    Log.e('flutter', '${details.exceptionAsString()}\n${details.stack}');
  };
  PlatformDispatcher.instance.onError = (error, stack) {
    Log.e('isolate', '$error\n$stack');
    return true;
  };
}

/// 阶段 3 · capabilities：平台桥接能力（单实例 / 窗口 / 深链 / 托盘）。
PlatformCapabilities resolvePlatformCapabilities() {
  return PlatformCapabilities.instance();
}

/// 阶段 4 · elevation：提权防呆门。
///
/// 用户选择「退出」时本阶段原地 `exit(0)`（不返回）；只有未提权或用户显式
/// 「仍要继续」才继续后续阶段。
Future<void> confirmElevation(
  PlatformCapabilities platformCaps,
  AppPrefs prefs,
) async {
  // 提权防呆门：root / 管理员启动先警告并默认退出（播放/下载/凭据库都不需要提权；
  // 提权只会放大任何缺陷的影响面，并写出普通用户难以清理的属主文件）。必须在
  // 单实例仲裁、保险库与 SQLite 预加载之前，避免提权进程触碰既有实例与数据。
  // 探测失败（桥接不可用 / 后端错误）按未提权处理，不让防呆机制阻断正常启动。
  final elevation = platformCaps.processElevation();
  if (elevation != null && elevation.elevated) {
    final proceed = await runElevationGate(
      elevation,
      locale: startupLocale(prefs),
    );
    if (!proceed) {
      Log.i('startup', 'refused to start elevated (${elevation.kind?.name})');
      exit(0);
    }
    Log.w('startup', 'user confirmed continuing elevated (${elevation.kind?.name})');
  }
}

/// 阶段 5 · single_instance：单实例仲裁与第二实例提示页。
///
/// 返回 false 表示已有实例在运行：已把深链转交首实例（成功则退出）、或已呈现
/// 第二实例提示页，调用方不应继续初始化。桥接缺失时显式失败退出（旧 Dart
/// 兜底不可靠，不再静默放行）。
Future<bool> claimSingleInstance(
  PlatformCapabilities platformCaps,
  List<String> args,
  AppPrefs prefs,
) async {
  // 单实例守卫（经 Zig 平台桥接文件锁/命名互斥体，禁止多开）：已有实例则用应用
  // 自身对话框提示后退出（第二实例的 Flutter 引擎已由原生 runner 起好，直接
  // runApp 最小页）。桥接缺失时不再静默放行（旧 Dart 兜底不可靠）——显式失败。
  var firstInstance = false;
  try {
    firstInstance = platformCaps.acquireSingleInstance();
  } on StateError catch (e) {
    stderr.writeln('[single-instance] $e');
    exit(1);
  }
  if (!firstInstance) {
    // 协议唤醒：把本次 argv 中的 archoera:// 转发给首实例；成功则静默退出。
    var forwarded = 0;
    if (platformCaps.deepLinkAvailable) {
      forwarded = await platformCaps.deepLink.forward();
      if (forwarded == 1) exit(0);
    }
    // 由 deep link 唤起但转发失败：绝不能当成「重复启动」弹警告后退出——
    // 那会吞掉深链动作，用户只会看到「应用已在运行」。
    // 原生 forward 返回负值表示「命令行里有深链但转发失败」；args 兜底覆盖
    // 桥接不可用的情况。
    if (forwarded < 0 || args.any(isDeepLinkArg)) {
      Log.w('startup', 'deep link not forwarded to first instance (forward=$forwarded), exiting silently: $args');
      exit(0);
    }
    mountSecondInstanceNotice(platformCaps, prefs);
    return false;
  }
  return true;
}

/// 阶段 5b · 第二实例提示页（仅 [claimSingleInstance] 的非首实例路径）。
void mountSecondInstanceNotice(
  PlatformCapabilities platformCaps,
  AppPrefs prefs,
) {
  final locale = startupLocale(prefs);
  // 显示窗口（runner 默认隐藏常驻托盘），再呈现应用风格的警告对话框。
  // 尺寸为逻辑像素（DIP）；经原生桥接控制，桥接不可用时静默保持默认外观。
  final window = platformCaps.window;
  window.setSize(420, 260);
  window.center();
  window.setVisible(true);
  final l10n = lookupAppLocalizations(locale);
  runApp(
    SecondInstanceApp(
      title: l10n.instanceAlreadyRunningTitle,
      message: l10n.instanceAlreadyRunning,
      okLabel: l10n.vaultCrashDismiss,
      locale: locale,
    ),
  );
}

/// 阶段 6 · window：窗口装饰方案 + 最小尺寸 + 上次几何（仅首实例路径）。
void applyStartupWindow(PlatformCapabilities platformCaps, AppPrefs prefs) {
  // 按偏好应用窗口装饰方案（桌面端，仅首实例路径；第二实例的提示对话框
  // 保留原生标题栏）：system 用系统标题栏；caption 隐藏标题栏、由自绘标题条
  // （app.dart）+ 边缘缩放接管；borderless 去掉原生边框与系统窗口按钮，内容
  // 铺满、窗口按钮并入顶栏（等价 SPlayer-Next 的 frame: false）。关闭请求仍由
  // TrayIntegration 订阅桥接关闭请求接管（后台常驻语义不变）。尽早调用以减少原生
  // 装饰闪现；失败时降级为当前原生外观，绝不阻断启动。
  applyWindowDecor(prefs.windowDecor);
  applyWindowMaterial(prefs.windowMaterial);
  // 最小尺寸 + 上次窗口几何（ABI v11 `get_size` / `get_position`）：桥接不可用
  // 时静默跳过；最大化 / 全屏退出不写几何，避免下次启动先恢复成全屏尺寸。
  final startupWindow = platformCaps.window;
  startupWindow.setMinSize(kWindowMinWidth, kWindowMinHeight);
  final geometry = prefs.windowGeometry;
  if (geometry != null) {
    startupWindow.setSize(geometry.width, geometry.height);
    final gx = geometry.x;
    final gy = geometry.y;
    if (gx != null && gy != null) startupWindow.setPosition(gx, gy);
  }
}

/// 阶段 7 · native_runtime：SQLite 预加载 / 版本号 / 显示后端日志 / 全局 UA。
///
/// 这四项都必须在任何 SQLite、网络与首帧之前完成，且只做一次进程级装配。
Future<void> prepareNativeRuntime() async {
  // 预加载内置 SQLite（libe_sqlite3）：dart sqlite3 包经 hooks 配置
  // source: system 按名 dlopen("libe_sqlite3.so")，这里先按绝对路径加载，
  // 使 dart sqlite3 与 scanner-ffi 共享同一 SQLite 实例（同版本），避免
  // 双版本并行写同一 WAL 库导致删除写入丢失。必须在任何 sqlite3.open 前。
  preloadBundledSqlite();

  // 版本号自内置 pubspec.yaml 读取。
  await loadAppVersion();
  // 版本一并落日志：崩溃报告里的调用栈偏移要与对应构建的二进制对齐。
  Log.i('startup', 'version $appVersion');
  // 显示后端落日志：Linux 下「以 X11 启动」/ `--x11` 生效与否、以及缩放问题
  // 排查都靠这一行（见 docs/troubleshooting.md）。
  if (Platform.isLinux) {
    String env(String key) => Platform.environment[key] ?? '-';
    Log.i(
      'startup',
      'linux display backend: ${linuxActiveBackend() ?? 'unknown'}'
      ' (GDK_BACKEND=${env('GDK_BACKEND')}, DISPLAY=${env('DISPLAY')}, '
      'WAYLAND_DISPLAY=${env('WAYLAND_DISPLAY')})',
    );
  }
  // NT 封面 CDN 拒绝 Dart 默认 UA（403）；Image.network 经 NetworkImage
  // 以 add 语义追加自定义头，传 UA 会与默认 Dart UA 叠加成双头被拒收。
  // 改全局 HttpClient 默认 UA 为浏览器 UA，天然保证单头（第三方 CDN 需要）。
  // 第三方源的客户端标识在对应请求处单独附加，不在此覆盖全局 UA。
  HttpOverrides.global = BrowserUserAgentOverrides();
}

/// 阶段 8 · vault：会话存储与凭据预取（vault 不可用只降级，不阻断启动）。
Future<VaultSessionStore> initializeVaultAndSecrets(AppPrefs prefs) async {
  // 会话存储：vault 加密持久化（先加载/迁移旧明文，再注入宿主运行时，
  // 保证 kugou/netease 提供者首次读取时已就绪）。默认加密方案（crypto
  // 推荐 / vault 实验性）来自设置页偏好，控制惰性重建时初始化哪种方案。
  //
  // vault 启动校验（`--version` PROD 标记）必须在任何 spawn 前完成，且异步
  // 有界：失败只降级为本次启动不可用，**绝不再走同步 Process.runSync 冻住
  // 首帧**（2026-12-01「偶发启动未响应且无日志」排查结论）。
  StreamingStore.defaultScheme = prefs.credentialScheme;
  final vaultReady = await VaultProcess.prepare();
  Log.i(
    'vault',
    'startup check result: ${vaultReady ? 'available' : 'unavailable (degraded for this start)'}',
  );
  final sessionStore = VaultSessionStore(defaultScheme: prefs.credentialScheme);
  final sessionSw = Stopwatch()..start();
  await sessionStore.initialize();
  Log.i(
    'vault',
    'session store loaded (${sessionSw.elapsedMilliseconds}ms, '
        'available=${sessionStore.vaultAvailable}, '
        'needsPassword=${sessionStore.needsPassword}, '
        'needsRecovery=${sessionStore.needsRecovery})',
  );
  if (!sessionStore.vaultAvailable) {
    // 区分两种"不可用"：① m1/m2a **本会话未解锁**（启动期正常态，用户解开即可）
    // ② 真正不可用（缺二进制/损坏/份额不配对）。前者不该报 WARN——那会把正常启动
    // 刷成故障告警（2026-10-14 实录：每次启动都出现，被误读为"登录验证失败"）。
    if (sessionStore.needsPassword || sessionStore.needsRecovery) {
      Log.i('vault', 'vault awaiting unlock (this session): login state is restored after unlock, memory only until then');
    } else {
      // 凭据保险库不可用：登录态仅内存保留（不静默降级为明文持久化）
      Log.w('vault', 'vault unavailable, login state will not be persisted (login again after restart)');
    }
  }
  // 流媒体服务器凭据从 vault 预取进内存缓存（[load] 同步接口的凭据来源，
  // 首帧读取前完成，避免同步接口依赖异步会话）
  final streamSw = Stopwatch()..start();
  await StreamingStore.preloadSecrets();
  Log.i(
    'vault',
    'streaming credential prefetch done (${streamSw.elapsedMilliseconds}ms, '
        'mode=${StreamingStore.mode}, '
        'needsPassword=${StreamingStore.needsPassword}, '
        'needsRecovery=${StreamingStore.needsRecovery})',
  );
  // MCP 访问密钥（SEC-10）：权威存储于凭据保险库（uid `mcp:accessKey`），
  // 历史明文 `prefs.json` 值一次性迁移并清除。vault 不可用时回退历史值，
  // 绝不阻断启动（MCP 服务会在需要时按需重新生成密钥）。
  try {
    await McpKeyStore.load(resolveDataDir());
  } catch (e) {
    Log.w('mcp', 'MCP access key load failed (will regenerate on demand): $e');
  }
  return sessionStore;
}

/// 阶段 9 · runtime：注入宿主运行时（apis 层）+ 全局图片缓存上限。
void installApisRuntime({
  required VaultSessionStore sessionStore,
  required AppPrefs prefs,
}) {
  // 偏好实时快照 → apis 层 getSetting（TTML 开关、服务端模板等）；根组件会
  // 在偏好变化时刷新该快照，保证设置页改动即时生效（无需重启）。
  appPrefsSnapshot = prefs;
  setRuntime(
    runtime: ApisRuntime(sessionStore: sessionStore, getSetting: readAppPref),
  );
  // 全局图片解码缓存：张数上限固定（防内存碎片）；字节上限由设置
  // 「封面图片缓存上限」动态控制（默认下限 8 MiB，见 ArchoeraMvsyncApp，
  // null = 无上限仅按张数约束）。
  PaintingBinding.instance.imageCache.maximumSize = 1000;
}

/// 阶段 10 · ui：协议注册 / runApp / 首帧日志 / 深链订阅。
///
/// 深链在首帧后才 markReady：启动期到达的链接由 [DeepLinkRouter] 先缓冲。
void mountApplication(PlatformCapabilities platformCaps, AppPrefs prefs) {
  // 窗口管理（后台常驻：关闭到托盘需拦截窗口关闭事件，由 TrayIntegration
  // 在挂载后订阅桥接的关闭请求；桥接自行拦截系统关闭，不自行退出）。
  // 协议唤醒：启动前按偏好注册 archoera://（仅当前用户，免提权）。
  if (platformCaps.deepLinkAvailable && prefs.registerProtocol) {
    unawaited(platformCaps.deepLink.register('archoera'));
  }
  // 非 Widget 层的文案（API / 服务错误提示）跟随设置语言：把 l10nProvider
  // 的读取接到 l10n.dart，并在 ProviderScope 创建后（首帧前）绑定。
  runApp(
    const ProviderScope(
      child: _L10nBinding(
        child: TrayIntegration(child: ArchoeraMvsyncApp()),
      ),
    ),
  );
  // 缩放排查：首帧后记录引擎实际使用的 DPR 与物理/逻辑尺寸。GTK3 只支持
  // 整数缩放（Flutter Linux 嵌入层读 gtk_widget_get_scale_factor），合成器
  // 的分数缩放（如 1.2x）会在这里显现为「DPR=1.0 而物理尺寸变大」。
  WidgetsBinding.instance.addPostFrameCallback((_) => logRenderScale());
  // 订阅 deep link 并派发（启动期链接先缓冲，首帧后统一处理）。
  final deepLinkRouter = DeepLinkRouter(platformCaps.deepLink);
  deepLinkRouter.start();
  WidgetsBinding.instance.addPostFrameCallback(
    (_) => deepLinkRouter.markReady(),
  );
}

/// 把 `l10nProvider` 接到非 Widget 层（见 `l10n.dart` 的 `currentL10n`）。
///
/// 挂载在 `ProviderScope` 内、应用根之上：`initState` 里绑定一次，
/// 这样 API / 服务拼错误信息时也能跟随「设置 → 界面语言」。
class _L10nBinding extends ConsumerStatefulWidget {
  const _L10nBinding({required this.child});

  final Widget child;

  @override
  ConsumerState<_L10nBinding> createState() => _L10nBindingState();
}

class _L10nBindingState extends ConsumerState<_L10nBinding> {
  @override
  void initState() {
    super.initState();
    bindL10n(ref);
  }

  @override
  Widget build(BuildContext context) => widget.child;
}
