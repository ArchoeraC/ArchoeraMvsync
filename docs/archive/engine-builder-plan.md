# 音频引擎自编译框架规划（Engine Builder Plan）

> 状态：**规划中（仅记入计划，未实施）→ 已降级为可选增强并冻结，不在近期路线图中**。定位：为音频引擎建立「着色器编译」式的即时自编译能力——应用自带 tcc 编译器与 FFmpeg 头文件，运行时按系统 FFmpeg 版本指纹自动重编引擎，用户机器零工具链依赖；与 0d5b65c 内嵌 FFmpeg 运行库方案共存（内嵌库兜底，自编译增强）。
> **更正（2026-08-16，架构调整）**：项目已决策采用 **FFmpeg 默认主引擎 + Zig 内核渐进替换 + C 壳（FFI/CLI）** 路线（`docs/audio-kernel-zig.md`），`-Duse-ffmpeg` 默认开启、Zig 内核逐格式验收后按格式接管。影响：FFmpeg 仍是**默认主引擎**（动态链接 + 构建期内嵌运行库 + `RUNPATH=$ORIGIN`），「系统 FFmpeg major 升级破坏引擎」痛点依然存在；但「运行时 tcc 自编译」与 build.zig 构建链冲突，且内嵌运行库 + 构建时链接已覆盖主要场景 → **不再作为主线实施**，仅在需「跟随系统 FFmpeg 更新」时评估（届时优先「构建时链接系统 FFmpeg」而非运行时重编译）。

## 1. 背景与痛点

- **核心问题**：引擎动态链接系统 FFmpeg（`libavformat/libavcodec/libavutil/libswresample`），soname 带 major（`.so.60/.61/.62/.63` ↔ FFmpeg 6/7/8/9）；FFmpeg 官方仅保证**同 major 内** ABI 向后兼容，跨 major 的 public struct 布局会变（`AVFrame`/`AVCodecContext` 等），已编译二进制依赖的 soname 在系统升级后可能直接消失（Arch 只保留最新 major）。已实施的 0d5b65c 内嵌方案（bundle 自带构建机版本运行库 + `$ORIGIN` RUNPATH）让引擎永远自洽，但**不跟随系统**（拿不到新编解码能力）。
- **平台差异**：Linux 多数发行版自带 FFmpeg 运行库（Arch/Fedora/Ubuntu）→ 可跟随系统自编译；macOS Homebrew 常有但系统无（Apple 不内置）→ 大概率无系统 FFmpeg；**Windows 用户几乎不可能安装或知道 FFmpeg → 必须保留内嵌，自编译仅作可选**。Windows 定位：内嵌 FFmpeg 运行库（vcpkg `x64-windows-release` 已落地）是唯一可靠路径，自编译框架不做主力，只保留能力入口。

## 2. 方案总览：着色器编译式自编译

对标 GPU 驱动的 pipeline cache：产物绑定运行环境 → 首次运行编译并缓存 → 环境变化（指纹失效）→ 自动重建。bundle 新增内嵌：`engine-src/`（引擎源码，0d5b65c）、`ffmpeg-headers/{6,7,8}.x`（头文件套件，同 major 内 ABI 向后兼容）、`tcc/`（编译器二进制，自带工具链）、`native/`（预编译引擎 + 内嵌 FFmpeg 运行库，兜底，已存在）。

启动时序：① 探测系统 FFmpeg 运行库 soname（`ldconfig` / 直接 dlopen 实际 `.so.XX`）；② 算指纹 =（avformat/avcodec/avutil/swresample 各自 major）+ 引擎源码 hash；③ 命中 `~/.cache/archoera/engine/<fp>/` → 直接加载（完全跟随系统版本）；④ 未命中且有系统 FFmpeg → tcc + 对应 major 头文件编译（链接系统当前运行库）→ 缓存；⑤ 无系统 FFmpeg / 编译失败 → 回退 bundle 内嵌预编译库（永远可用）。

**为什么选 tcc（TinyCC）**：支持 libtcc 库模式或直接打包 tcc 可执行文件（x86-64 约 100KB–2MB）；Linux / macOS(x86-64+ARM64) / Windows 全支持，`-shared` 直接产 .so/dylib/dll，自带汇编器 + 链接器、**不需外部 binutils**；比 GCC 快约 9 倍（引擎 ~15 个 .c 预计 1–2 秒）；自身即完整 C 工具链、用户机器零安装；mob 分支活跃（2026 仍在提交），LGPL 与项目 AGPL 兼容。短板：优化弱于 gcc/clang（`-O2` 支持有限）、**无法编译 Rust**（tempo 模块降级）。不选 Zig cc / 打包 clang：体积（~100MB+）与分发复杂度远超 tcc，对「编译自己固定的 15 个 C 文件」属杀鸡用牛刀。

## 3. 运行时架构

**四层职责**：**Fingerprint**（Dart 侧 `engine_builder.dart`，探测实际 soname + 引擎源码 hash 产指纹）→ **Detector**（Dart 侧，指纹 ↔ 缓存目录比对，决策「加载缓存 / 触发编译 / 回退内嵌」）→ **Builder**（原生子进程，`tcc` CLI 或内嵌驱动：编译源码 → 链接系统 FFmpeg → 产物原子写入缓存）→ **Cache**（`~/.cache/archoera/engine/<fp>/`，按指纹命名与选择加载路径）。

**指纹算法**：`fp = sha256("avformat:"+major | "avcodec:"+major | "avutil:"+major | "swresample:"+major | engine_src_tree_hash)`。只取 major（同 major 内 soname 不变 → 引擎无需重建）；源码 hash 变化（应用升级）也触发重建。探测方式：Linux `ldconfig -p` 或逐个 `dlopen("libavformat.so.N")`，macOS `dlopen("libavformat.N.dylib")`，Windows 不探测。

**缓存布局**：`<fp>/libarchoera_mediaengine.so`（tcc 产物）、`<fp>/libfft.so`、`<fp>/archoera-audio-engine`、`<fp>/manifest.json`（指纹 + 编译时间 + tcc 版本）、`<fp>/.building`（编译中标记，保原子性）。启动时 `manifest.json` 指纹比对一致 → 直接加载；编译进行中（`.building` 存在且未过期）→ 本次会话回退内嵌、不重复编译；用户可清缓存（设置页入口），等价恢复官方内嵌行为。

**编译流程**：① 探测系统 FFmpeg 头文件版本 → 选 bundle 内对应 major 的 ffmpeg-headers 套件（无对应 major → 放弃自编译，回退内嵌）；② `tcc -shared -fPIC -O2 -I<ffmpeg-headers>/<major> -L<系统 lib 目录> <engine-src>/*.c -lavformat -lavcodec -lavutil -lswresample -lpthread -ldl -o <fp>/libarchoera_mediaengine.so`；③ 链接用「无版本号 `-l` 名」让 tcc 解析到系统**当前** soname → 产物 NEEDED 即系统当前版本，系统升级后指纹失效自动重编；④ 产物先写临时目录，全部成功后再 rename 到 `<fp>/`（原子替换）。

**回退链（永不裸奔）**：自编译产物可用 → 加载 `<fp>/` 产物；未命中 / 失败 → bundle 内嵌 FFmpeg 运行库 + 预编译引擎（0d5b65c，永远可用）。

## 4. 编译降级项

Rust **tempo（变速变调）在 tcc 自编译产物中不可用**（tcc 不编译 Rust），内嵌预编译产物可用 → 自编译侧 tempo 降级，其余不变；**EQ / FFT / limiter** 可用但性能略低于 gcc（热点性能需验证）；**解码 / 重采样**可用且无差异（性能在 FFmpeg 侧）。结论：自编译产物是「功能完整、tempo 降级、性能近似」的可行形态，用户无需感知差异。

## 5. 落地步骤（分四步）

① **Builder 骨架（Linux 先行）**：写 `rebuild-engine.sh` 的 tcc 变体 `build-engine-tcc.sh`；bundle 打包脚本（`package.sh` / CI）新增 `ffmpeg-headers/{6,7,8}` 与 `tcc/` 安装目标；本机验证产物可加载可播放。② **Dart 运行时接入**：新增 `app/lib/services/playback/engine_builder.dart`（Fingerprint/Detector/Cache 三层）；`audio_engine_process.dart` 启动路径改为 Detector 决策 → 按结果选路径；设置页「高级 · 引擎」显示来源/指纹、清缓存、手动重建。③ **后台异步编译**：未命中且有系统 FFmpeg → 后台进程编译（当前会话继续用内嵌库，零等待），完成写指纹、**下次启动生效**；失败打日志 + 回退内嵌并在设置页可见。④ **多平台与验证**：Linux 双 major 切换测试；macOS 有 Homebrew FFmpeg 则自编译、否则内嵌；Windows 只留能力入口；CI 三平台构建回归。

## 6. 验证方案

tcc 编译可行性（编译 → `ldd` 确认 NEEDED 指向系统 soname → 启动播放）；性能（自编译 vs 预编译的 EQ/FFT 峰值 CPU，看 `-O2` 是否够用）；指纹正确性（系统 FFmpeg 6→7→8 切换后指纹变化 → 自动重编 → 加载新产物）；回退与原子性（删除系统 FFmpeg 运行库仍能内嵌播放；编译中断不残留半成品，`.building` 清理）；Windows 回归（vcpkg 运行库 + 预编译引擎链路不受影响）。

## 7. 平台策略差异

Linux：`ldconfig -p` / dlopen soname 探测，自编译为**主力**，兜底内嵌运行库。macOS：`dlopen libavformat.N.dylib`（Homebrew），自编译**可选**（有则跟、无则内嵌），兜底内嵌运行库。**Windows：不探测、不做主力**，仅保留 `tcc -shared` 能力入口与设置页手动重建，**内嵌运行库是唯一路径**——现状已满足（vcpkg `x64-windows-release` 动态 triplet，运行时 FFmpeg DLL 已拷入 exe 根目录，见 windows/CMakeLists.txt），自编译框架在此仅承诺「不破坏现状」。

## 8. 风险与取舍

1. **tcc 优化弱**：EQ/FFT 热点若性能不达标，可对热点文件保留 gcc 预编译（混合产物），或接受近似性能（解码在 FFmpeg 侧，引擎非瓶颈）。
2. **头文件版本覆盖 / 体积**：bundle 只带 6/7/8 三套，系统 FFmpeg 若为 5.x/9.x 极端版本 → 无对应头文件 → 回退内嵌（安全，不裸奔）；三套头文件（各约 0.5–1MB）+ tcc（1–2MB）+ 引擎源码（已有），整体增幅约 3–5MB，可接受。
3. **供应链**：tcc 为 LGPL，随应用分发合规（relink 能力已由 0d5b65c engine-src 承担）。
4. **不做「强制兼容低版本」**：明确不实现 dlopen + struct accessor 封装层（ffmpeg-loader 路线）——跨 major ABI 不稳定、维护成本高，重编译是更结构化的解。

## 9. 参考（来源声明）

- [TinyCC 官方](https://www.bellard.org/tcc/)：~100KB–2MB、比 GCC 快 9 倍、libtcc 可内嵌
- [TinyCC 文档](https://github.com/TinyCC/tinycc/blob/mob/tcc-doc.texi)：三平台目标表、`-shared` 支持
- [mdk-sdk FFmpeg Runtime](https://github.com/wang-bin/mdk-sdk/wiki/FFmpeg-Runtime)：运行时按 bundle > 系统版本匹配加载（「跟随系统」参照）
- [Qt Multimedia FFmpeg stubs](https://doc.qt.io/qt-6.10/qtmultimedia-ffmpeg-stubs.html)：stub 库 + dlopen 优雅降级（回退思路参照）
- [FFmpeg 官方 ABI 说明](https://www.ffmpeg.org/doxygen/trunk/)：仅同 major 内保证向后兼容
- HN 讨论：运行时依赖解析需谨慎，必须保留 bundle 兜底

## 2026-09-06 决策：本路线已砍（随包 tcc / 跟随系统 FFmpeg 取消）

> **砍掉并清理**（2026-09-06）：不再实施「随包 tcc + 自编译跟随系统 FFmpeg」，也不在发行包内置 `engine-src` / `rebuild-engine.sh`（bundle 不再携带可重编源码）。依据：内置（bundled）FFmpeg 为唯一后端已覆盖全部场景；自研 Zig 内核按格式渐进接管；保留系统版本跟随会增加打包体积与维护面（含魔改 FFmpeg 探测/编译爆炸风险）。原 §8 激活与 §9 落地设计作废删除；如需恢复再从此设计稿重评。
