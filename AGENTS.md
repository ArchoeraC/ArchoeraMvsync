# AGENTS.md — ArchoeraMvsync 维护与发布指引

面向在本仓库工作的 AI 助手与维护者。本文只保留**工作边界、验证门禁、构建/打包/发布**中最容易踩的实操要点；完整贡献规范见 `CONTRIBUTING.md`，架构决策见 `docs/architecture.md`。若本文与上述源文档冲突，以源文档为准并同步修正本文，不要自行放宽约束。

## 0. 先看边界

- **只处理本项目**：不修改、清理或操作仓库之外的其它项目、目录、系统配置或进程。除非任务明确要求，不改动无关文件。
- **尊重现有工作区**：动手前先 `git status`；不要回滚、覆盖用户未提交的改动，不要顺手格式化无关文件或夹带 IDE/生成物噪音。
- **未经明确要求不执行发布类动作**：不要 commit、push、打 tag、创建 PR、触发 workflow 或修改 GitHub 设置。
- **如实报告**：不伪造测试/基准结果；没跑的验证、未覆盖的平台和已知风险必须写明。

## 1. 文档地图

| 需要什么 | 先读 |
|---|---|
| 贡献规则、产品红线、代码规范、提交/PR 规范 | `CONTRIBUTING.md`（§2 红线、§4 架构戒律、§5 代码规范、§7 提交规范） |
| 进程模型、音频链路、存储、FFI 与决策记录 | `docs/architecture.md` |
| 用户自编译 / 环境依赖 / 调试 / 打包 | `docs/user-build-from-source.md`、`docs/packaging.md` |
| 界面设计规格（唯一来源） | `docs/ui-design-baseline.md` + 外部仓库 `ArchoeraC/ArchoeraMusic-UI` 的 `archoera-music-ui` skill |
| 平台能力原生桥接（`apl_*`） | `docs/platform-native-bridge.md` |
| Linux 依赖门禁与系统库允许清单 | `docs/release-dependency-guard.md` |
| 本地搜索索引器（现行规格） | `docs/search-spec-v1.md`（历史过程见 `docs/archive/`） |
| MCP 与 `archoerashell` CLI | `docs/mcp.md` |

## 2. 提交前必跑（硬性）

```bash
cd app
flutter pub get
dart analyze lib      # 0 issue
flutter test          # 全绿
```

- CI（`.github/workflows/build-all.yml`）**只做编译、静态检查、依赖守卫、启动冒烟与打包，不跑任何测试**：单测/回归门禁完全依赖本地步骤，别指望 Actions 兜底。`dart analyze lib` 属于编译级静态检查，CI 仍保留。
- 测试**不得依赖外部网络**：真实网络用例已移除（无 cookie 环境也取不到数据）；网络相关断言一律走本地 mock / 假服务端 / 固定夹具。测试凭据必须是明确标注的假数据。
- 新功能原则上带测试；修 bug 先补能复现的失败测试，再修到绿。不得用测试舞弊或空断言凑数。
- 不要用 `// ignore:` 压掉警告；确有必要时附原因注释。
- 改动原生模块时，再跑下方对应验证；未验证的平台/架构必须在 PR 或汇报中说明原因与风险。

## 3. 原生模块构建与验证

三端一站式构建入口（幂等，与 CI 同口径）：

```bash
bash app/core/build-linux.sh
bash app/core/build-macos.sh osx-arm64   # 或 osx-x64（Intel）
app\core\build_windows.bat                # Windows / MSVC + vcpkg
```

改动以下模块时，至少跑对应命令（均从仓库根目录执行）：

```bash
# 音频引擎 / Zig 内核
(cd app/core/audio-engine && zig build test)   # 内核单测（测试档默认 ReleaseSafe）
(cd app/core/audio-engine && zig build -Doptimize=ReleaseFast -Dcpu=baseline)
rm -f app/core/audio-engine/build/libarchoera_kernel.a   # 改了 Zig 内核必须先删，否则 CMake 复用旧静态库
cmake -S app/core/audio-engine -B app/core/audio-engine/build -DCMAKE_BUILD_TYPE=Release
cmake --build app/core/audio-engine/build -j
(cd app/core/audio-engine/build && ctest)

# 扫描器（.NET NativeAOT；曲目 id 为纯托管 MD5，避免运行期 dlopen libssl）
(cd app/core/scanner && ./build.sh linux-x64)
(cd app && flutter test test/scanner_direct_test.dart)

# 本地搜索索引器（.NET NativeAOT）
(cd app/core/indexer && ./build.sh linux-x64)
dotnet run --project app/core/indexer/tests/IndexerTests.csproj -c Release
(cd app && flutter test test/search_index_ffi_smoke_test.dart test/search_data_pack_check_test.dart)

# 刮削器加密后端（Rust staticlib，静态合并进 archoera_scraper）
(cd app/core/scraper-crypto && cargo test --release)
cmake -S app/core/scraper -B app/core/scraper/build -DCMAKE_BUILD_TYPE=Release
cmake --build app/core/scraper/build -j
(cd app/core/scraper/build && ctest)

# 平台桥接（末条为 ABI 契约符号守卫）
cmake -S app/native/platform -B app/native/platform/build -DCMAKE_BUILD_TYPE=Release
cmake --build app/native/platform/build -j
(cd app && flutter test test/native_platform_abi_test.dart)

# 内嵌 CLI（Rust staticlib，三端 archoerashell）
cargo test --release --manifest-path app/core/shell/Cargo.toml
for t in x86_64-pc-windows-msvc aarch64-apple-darwin x86_64-apple-darwin; do
  cargo build --release --target "$t" --manifest-path app/core/shell/Cargo.toml   # 交叉静态检查
done

# 凭据保险库
(cd app/core/vault-rs && ./build-test.sh && ./test.sh)
(cd app/core/vault-rs && ./test-windows.sh)   # Wine 上跑真实产物，缺依赖自动跳过
(cd app/core/vault-rs && ./cross-macos.sh)    # 仅编译期检查，运行期待 macOS 真机

# 下载器 / Songloft
cargo test --release --manifest-path app/core/downloader/Cargo.toml
(cd app/core/songloft && go test ./...)
```

补充约定：

- 改 `app/lib/l10n/*.arb` 后跑 `flutter gen-l10n`，并先跑一次 shell 的 `cargo test`（`build.rs` 从 ARB 生成帮助文案）。
- **设置搜索索引是生成的，不要手改**：`app/lib/settings/settings/settings_search_index.g.dart` 由 `app/tool/gen_settings_search_index.dart` 扫描设置源码生成。改设置项标题/新增设置项后跑 `cd app && dart run tool/gen_settings_search_index.dart`；各平台构建脚本也会在 `flutter build` 前自动跑。漏跑只会让新项暂时搜不到，不会「搜到跳不过」。
- Zig 内核修改后构建前必须删旧库（见上方 `rm -f build/libarchoera_kernel.a`）。发布/Linux 全量构建务必使用 `-Dcpu=baseline`，否则内核可能带上 AVX-512 指令，在普通用户 CPU 上 SIGILL。
- `app/core/vault-rs/gen_testdata.sh` 会覆盖黄金夹具，**仅在确认容器格式未变时**执行（夹具是字节兼容锚点）。
- 命令行实现只有 Rust 一份；`flutter build` 会自动编译该 staticlib。Windows REPL/脚本用 `archoerashell.exe`；细节见 `docs/mcp.md` §6。
- Windows 交叉自检：`zig build -Dtarget=x86_64-windows-gnu -Doptimize=ReleaseFast`；严格 MSVC 以 `build_windows.bat` 与 Windows CI 为准。新增 C/ABI 代码不得引入 `unistd.h` / POSIX-only API，线程原语走 `include/compat/pthread.h`。

## 4. 脚本与打包（禁止脚本混合，硬性）

- **一个平台只用它自己的脚本**：
  - macOS：`packaging/macos/build-release.sh`（`bundle` / `verify` / `package` / `all`，支持 `--arch arm64|x86_64`）。
  - Windows：`packaging/windows/build-release.ps1`（`bundle` / `verify` / `package` / `all`）+ `packaging/windows/archoera_mvsync.iss`；底层原生构建由 `app/core/build_windows.bat` 负责。
  - Linux：`packaging/linux/build-release.sh`（`build` / `prepare` / `guard` / `verify` / `smoke-appimage` / `all`；内部调用 `app/core/build-linux.sh`）+ `packaging/linux/package.sh`（`tar` / `deb` / `rpm` / `appimage` / `arch` / `nix`）+ `packaging/linux/package-flatpak.sh`。
  - 禁止在某个平台的脚本里调用另一个平台的脚本，也禁止把 macOS 步骤写回通用脚本或 workflow 内联 bash 片段。
- **不要在共享脚本里用 `if [ "$(uname)" ]` 分叉**：改 A 容易伤 B。仅纯数据/通用工具可共享（如 `gen_native_manifest.sh`）；平台特有工具链调用（`otool`/`codesign`/`hdiutil`/`dylibbundler`、`dumpbin`、`patchelf`/`readelf`）必须各自成文件。
- **校验逻辑写进对应平台的发布脚本，不单独建检查脚本**：ELF 守卫与启动冒烟在 `packaging/linux/build-release.sh`，Mach-O 守卫与 install_name 归一化在 `packaging/macos/build-release.sh`，PE 校验在 `packaging/windows/build-release.ps1`。不要在 `app/tool/` 下新增 `check_*.sh` 之类的检查脚本。
- **workflow 只负责编排**：`build-all.yml` 中 macOS/Windows/Linux 的步骤各调用一个平台脚本，不在 YAML 里写多行 shell 逻辑。
- **测试只在本地跑，CI 一行都不跑**：`flutter test` / `cargo test` / `ctest` / `go test` / `dotnet test` 等一律不得进入 `.github/workflows` 与 `.github/actions`。审阅 workflow 时人工确认没有测试步骤。
- **macOS shell 约束**：系统自带 `/bin/bash` 恒为 **3.2**（GitHub macOS runner 同样如此）。macOS 侧脚本不得使用 `mapfile`/`readarray`、`declare -A`/`-n`、`${v^^}`/`${v,,}`、`shopt -s globstar`，且不要在 `set -u` 下展开可能为空的数组。改完请在 macOS 上实跑 `bash -n` + 该脚本的 `--help`/`verify`，不要只靠 Linux 上的 `bash -n`。
- **Linux 依赖门禁**：新增系统库必须同步 `packaging/linux/build-release.sh` 的 `ALLOW_RE`、各打包格式的依赖声明，并在 `docs/release-dependency-guard.md` 说明理由与 ABI 稳定性判断；产物禁止直接依赖 `libssl` / `libcrypto` / `libcurl`。

## 5. UI 设计基准（硬性）

- **唯一设计原型**：`ArchoeraC/ArchoeraMusic-UI`（skill `archoera-music-ui`，现行 MIT）。新页面、改版、视觉评审先读其 `SKILL.md`（按需读 `references/`、`assets/tokens.json`），并在提交说明中注明依据的 commit / tag。
- **禁止把本仓库整套代码当 UI 原型**：不照抄/反推 `app/lib/**` 现有页面、组件、主题常量、动效参数；`screenshot.png`、`site/`、`docs/architecture.md` §10.7 的历史 Web/Vue 记录只是现状与沿革，不是规格。现有实现只提供行为/数据契约。
- **只转译规格**：落地用 Flutter 原生组件实现；skill 的 HTML/CSS/JS 是规格与预览载体，不是产品组件。复制其文本/代码/资源时保留 MIT 版权与许可声明即可；登记 `docs/acknowledgements.md` 属溯源惯例，不是许可前提。
- **许可边界（按 MIT / AGPL 原文，不额外加码）**：本仓库整体按 AGPL-3.0-or-later 分发，MIT → AGPL 兼容；反向把本仓库 AGPL 代码放进 MIT 仓库不会让它变成 MIT——含 AGPL 代码的分发须整体满足 AGPL，要保持该仓库纯 MIT 就不要混入。字体/图标/封面/品牌按各自条款，不随 skill 授权。
- 规格升级单独开 PR，不在功能 PR 里顺手换基准；细则与自查清单见 `docs/ui-design-baseline.md`。

## 6. 架构约定（摘要，完整规则见 `CONTRIBUTING.md` §4）

- **系统能力只走 C++ 桥接器**：一律在 `app/native/platform` 实现，Dart 仅经 `apl_*` C ABI 调用；禁止 MethodChannel/插件、`Process.run`、Dart 侧解析平台数据。新增能力流程见 `docs/platform-native-bridge.md`。
- **最小权限**：运行时不得请求管理员/root，不写 `HKLM`/系统目录，不装服务或驱动；需要提权的能力放弃或降级。唯一例外是 Windows 安装向导的可选 per-machine 模式（默认必须 per-user 免提权）。
- **模块化**：按职责拆文件、单一职责；共享逻辑放 `core.*` / `backend.h`，平台特有逻辑放各平台后端文件。
- **命名原创**：自有符号不得照搬 FFmpeg/libopus 等上游标识符；内核表与内部常量统一 `era_` 前缀。注释可引用上游作为溯源。
- **渲染性能**：高渲染压力优先 GPU（shader / `FragmentProgram`），重计算下沉后台 isolate 或原生层，UI 线程只做调度；范例见 `docs/player-render-optimization.md`。
- **内核并发**：Zig 内核为同步 run-to-completion，禁止 `await`；禁止用 `sleep`/轮询「凑」竞态断言，只断言完成后稳定的值或任意时刻成立的不变量；偶发失败要确定性化，不得靠重试掩盖。

## 7. 发布与签名

发布产物用 **key1** 做 ECDSA P-256 / SHA-256 分离签名（`<asset>.sig1`），由 CI 在受保护的 `release` Environment（人工审批）执行；公钥随发布分发（`ARCHOERA_PUBKEY.pem` / `app/tool/watermark_pub.pem`）。私钥**绝不入库/入包/打印**。

一次发布：

1. 改 `app/pubspec.yaml` 的 `version:`，并在 `CHANGELOG.md` 顶部加 `## [<version>] - <YYYY-MM-DD>`（与 tag 一致）。CHANGELOG 是 Release 说明的唯一来源，文风沿用现有条目（口语化、「喵」、编号列表）。
2. 走 PR 合并（`main` 禁直推）：`git switch -c chore/release-x` → commit → push → `gh pr create` → 自合并。按仓库保护要求完成 `/confirm`（以及适用的 CLA 检查）。
3. `git tag v<version> && git push origin v<version>`（tag 推送后不可删改）。
4. Actions 中 release 作业停在 **Waiting for review** → Approve：CI 签 `.sig1`、附公钥、按 tag 抽取 CHANGELOG 段落创建 Release（并生成 `SHA256SUMS` / SBOM / 构建溯源 attestation）。

相关文档与命令：

- 三端产物对照（deb/rpm/AppImage/flatpak/arch/nix、macOS DMG+zip、Windows 安装器+便携 zip）与本地复现见 `docs/packaging.md`。
- Linux 打包前 CI 自动跑 `packaging/linux/build-release.sh guard`（NEEDED / `$ORIGIN` / 内嵌库实际解析位置 / `libssl`·`libcrypto`·`libcurl` 禁止项）与 `verify`（Xvfb 下真实启动）；新增系统库须同步允许清单并在 `docs/release-dependency-guard.md` 说明理由。
- 验签：`bash app/tool/verify_release.sh <产物目录>`。
- 轮换密钥：本地跑 `bash app/tool/sign_watermark.sh`（CI 会拒绝），随后同步 `app/lib/app/watermark.dart`、`app/tool/watermark_pub.pem` 与 Environment secret。
- 私钥材料（切勿提交/打印）：本地 `~/.config/archoera/watermark_ec_priv.pem`；CI 用 Environment `release` 的 `ARCHOERA_WM_KEY1_PEM`。

## 8. Git 与仓库保护

- `origin` 用 SSH；提交/标签用 GPG 签名（`user.signingkey`、`commit.gpgsign true`、`tag.gpgsign true`）。发现仍在用 PAT 时，主动建议换成密钥方案。
- `main`：必须 PR，禁止强推/删除；Code Owners 覆盖 CI/签名/打包/水印；PR 作者必须评论 `/confirm`（`author-confirm` 必需检查），Code Owner 批准不能替代。维护者是 bypass actor，可自建 PR 自合并；bypass 仅用于紧急/故障场景。
- `ArchoeraOS`：长期发行版分支，禁止删除/强推，不要求 PR，也不得并入 `main` 后删除。
- `v*` tag：禁止更新/删除。

## 9. 红线

- 禁止提交/打印私钥、凭据、token、真实账号 cookie、个人路径/设备名/真实用户样本；凭据只留在本地密钥环，测试只用假数据。
- 禁止在 CI 跑 `sign_watermark.sh`；签名步骤不要开 `set -x`。
- 禁止 `pkill -x` 自杀式结束进程。
- **禁止长时间满负载跑基准**：谨慎使用 `bench` 的 `PROFILE=full`（约 15 min 满负载）日常验证用 `PROFILE=quick`；确需正式基线须显式 `ALLOW_LONG_BENCH=1`，并分段进行。已有 `metrics.json` 时只重渲染报告，不重跑基准。
- 更新提交后，首次 CI 验证必须跑全平台（`workflow_dispatch` 九项全选或 `v*` tag）；不要用未全选的手动运行冒充全平台验证。
- 产品与社区红线（广告/付费解锁/内网穿透/遥测/强制联网/非 FFI 大运行时/平台歧视/代码舞弊/谩骂引战等）零容忍，完整清单见 `CONTRIBUTING.md` §2，不得自行放宽或绕过。
