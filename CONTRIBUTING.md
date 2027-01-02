# ArchoeraMvsync 开发规范（贡献者与协作者必读）

> **温馨提醒**：开发者可能呆但不傻，请完整阅读贡献条款，确认可以接受后再 fork / PR。

> **太长不看版**：
> 1. 提交代码即表示接受 [贡献者授权](docs/licensing.md#21-贡献者授权contributor-license-grant)（AGPL-3.0-or-later 不可撤销再许可授权）；
> 2. 提交前本地跑通 `flutter analyze` + `flutter test`（改原生模块另跑对应构建/测试），AI 生成代码同样由提交者负责并附证据；
> 3. Commit 遵循 `type(scope): 描述`（Conventional Commits，§7）；
> 4. 新增第三方依赖必须 AGPL 兼容并在模块 `THIRD-PARTY-LICENSES.md` 逐项登记（§9）；
> 5. 架构戒律（零 TCP 端口 / 纯 Dart 平台协议层 / FFI 直连 / 事件总线）不可绕过（§4）；
> 6. **红线零容忍（§2.1–2.6）**：广告 / 付费解锁 / 内网穿透 / 遥测上报 / 非 FFI 大运行时 / 平台歧视 / 代码舞弊 / 系统注入 / 私有依赖；详情见 §2；
> 7. **权限公平（§2.6）**：维护者不得借权限施压、设隐性门槛或无故拒合；谩骂类 PR / Issue 无解释直接关闭；
> 8. **安全漏洞走私密渠道**（[SECURITY.md](SECURITY.md)），正常缺陷走公开 Issue / PR。
>
> 本规范对所有协作者、贡献者生效；与许可条款冲突时以 [docs/licensing.md](docs/licensing.md) / LICENSE 为准。

**目录**：1 [许可与授权](#1-许可与贡献者授权先读这个) · 2 [红线](#2-红线零容忍) · 3 [环境与构建](#3-环境与构建基线) · 4 [架构戒律](#4-架构戒律硬性规则) · 5 [代码规范](#5-代码规范分语言) · 6 [测试门槛](#6-测试与验收门槛) · 7 [提交规范](#7-提交规范commit--pr) · 8 [文档规范](#8-文档规范) · 9 [依赖与许可](#9-第三方依赖与许可合规) · 10 [安全规范](#10-安全规范) · 11 [仓库卫生](#11-仓库卫生) · 12 [Issue](#12-issue-与缺陷报告) · 13 [维护者职责](#13-维护者职责版本--发布--决策记录)

## 1. 许可与贡献者授权（先读这个）

- 本项目整体以 **AGPL-3.0-or-later** 发布（根 `LICENSE`）。任何 PR / patch / 直接推送均视为已接受 [§2.1 贡献者授权](docs/licensing.md#21-贡献者授权contributor-license-grant)：授权版权持有者 BetaStudio2 将贡献代码连同项目整体以 AGPL-3.0-or-later 再许可、分发与修改。
- **PR 合入前必须完成 CLA 签署**：在 PR 评论 `I have read the CLA Document and I hereby sign the CLA`，机器人按 GitHub 账号记录（同账号一次；维护者/机器人白名单除外），`cla` 检查变绿才可合并。文本为 Project Harmony 官方模板 v1.0（**Option One**）：[CLA.md](CLA.md)（个人）、[docs/cla-entity.md](docs/cla-entity.md)（实体）；流程见 [docs/cla.md](docs/cla.md)。
- 贡献者署名权保留（git author / changelog），署名用真实可追溯的身份。
- 许可边界有疑问（第三方代码引入、闭源集成）：**先开 Issue 咨询再动手**。

## 2. 红线（零容忍）

以下为**不可协商红线**，适用于所有协作者、贡献者与维护者（含写权限持有者）。命中任一条的提交 / PR / Issue 一律**无解释直接关闭**，不进入其余评审；毁灭性提交另按 §2.3 处理；对红线本身的增删视同架构级决策，须经所有者书面批准（§13）。

### 2.1 内容与商业模式红线（产品形态）

- **禁止广告**：任何广告 SDK、开屏 / 横幅 / 信息流广告、推广位、赞助内容注入。
- **禁止「付费才能解锁」**：会员墙、内购、订阅、限时限次解锁、功能付费；本项目不提供闭源商业授权（[docs/licensing.md](docs/licensing.md) 使用声明）。
- **禁止内网穿透 / 隧道**：frp、ngrok 及同类反向隧道，含为其预留的接口、配置项与「可选依赖」。
- **禁止遥测 / 埋点 / 上报**：应用内统计、行为追踪、云端崩溃 SaaS；诊断只允许本地日志（`logs/`，不含敏感信息，§10）。
- **禁止捆绑与静默行为**：不捆绑无关推广内容，不静默下载/安装，不起后台常驻服务。

### 2.2 技术红线（架构形态）

- **禁止非 FFI 大运行时**：Node、Python、JVM 等无法与 Dart FFI 直连的运行时不得作为业务载体（Node 侧车已于 2026-09-06 整体废弃，不可逆）；子进程仅限 `archoera-vault`（C# NativeAOT，安全边界，stdio）。新增语言栈先走 §13。
- **禁止平台间歧视与故意兼容破坏**：不得故意不兼容某端、故意降级体验 / 触发他端缺陷 / 破坏文件关联或污染系统配置，不得贬低任何平台及其用户。**合并口径**：仅「平台硬性限制导致的局部功能不可用」可协商合并（PR 须附限制依据、文档说明与降级方式），其他跨平台冲突一律不合并。
- **禁止强制提权与高危调用**：不得要求管理员 / root（sudo / Administrator）启动，默认普通用户运行；禁止 `sudo rm -rf`、批量无差别删除、注册表/系统配置写入、杀进程等；文件操作仅限用户显式选择并确认的目录，清理限定在应用自身数据目录内。
- **禁止代码「舞弊」**：基准作弊（识别基准程序、硬编码结果、针对测试语料特判）、测试舞弊（检测测试环境改行为、伪造输出、空断言）、功能造假（假进度 / 假完成 / 假统计）。
- **禁止系统（强行）注入**：不得对其他进程或系统组件注入与挂钩（DLL/SO 注入、`LD_PRELOAD` 劫持、hook 第三方进程、模拟输入劫持）；本进程只管理自身。
- **禁止编译内依赖链攻击**：禁止构建脚本暗装后门、依赖投毒 / typosquatting、postinstall 越权、编译期联网拉取未登记产物、劫持工具链；构建期行为必须可审计、可离线复现。
- **禁止引入 / 调用非公开模块与接口**：私有 git 依赖、私有 pub / crate / go / npm 源、闭源 SDK、未公开内部接口一律禁止；依赖必须公开可获取、可审计、可复现构建（§9）。运行时调用第三方网络 API 不属此列，但仍受 §2.1 / §2.5 约束。
- **高度不建议引入第三方「预制菜」**：不在他人整套实现 / 预编译产物 / 不明来源构建结果之上开发或编译（防投毒、许可污染与黑盒）。库级依赖按 §9 登记；确需 vendored / 参考移植须来源可溯、许可合规、逐项登记并在 PR 说明理由（合规先例：AMR OpenCORE vendored 源、AMLL 以 Dart 重实现）。

### 2.3 流程红线（提交纪律）

- **不本地测试不提交**：push 前必须 `cd app && flutter analyze`（0 issue）+ `flutter test`（全绿）；改原生模块另跑对应构建/测试（§6）。CI 红了自己修，禁止「先合了再说」。
- **AI 生成代码由提交者负责**：质量与许可责任完全归属提交者；**不要求逐行理解实现**，但**未经验证的改动不予合并**。
- **代码纯净**：PR 只含与目标相关的改动，不夹带注释掉的死代码、调试 print / 临时 hack、无关重排与格式化噪音、IDE 噪音、无关依赖升级。
- **禁止附带隐性要求 / 强制许可要求**：不得附署名权变更、要求合入无关改动、利益交换等条件；**以「合并 PR」为条件的许可要求一律拒绝**并直接关闭；许可异议走 Issue 理性讨论（§1）。
- **禁止毁灭性 / 破坏性 PR**：大面积无理由删除、故意破坏构建、植入危险逻辑、污染提交历史等，无论动机一律关闭并视情况封禁。

### 2.4 对外言论与社区行为红线

- **禁止「踩一捧一」**：不得以贬低其他项目（上游 / 参考 / 同类）抬高本项目。
- **禁止不公平比对**：比较须方法对等、口径透明、优劣并陈、标注局限。**特别约束 FFmpeg vs EraAudio**：口径以仓库内基准文档为准，其「实验性参考、非发布承诺」定位与已知短板（如 flac 直解仍落后 FFmpeg 约 20×、tta/dts 内存峰值偏高）必须一并呈现，**不得选择性引用有利数据**；FFmpeg 是默认主引擎与最大依赖，保持尊重与致谢（[docs/acknowledgements.md](docs/acknowledgements.md)）。
- **禁止谩骂**：Issue / PR / 评审意见 / 代码注释 / 文档措辞中对任何项目、作者、贡献者的侮辱、人身攻击、嘲讽一律禁止；对他项目有意见走其官方渠道。
- **禁止拉仇恨 / 引战**：不发布、转发或暗示煽动对立的内容（阵营对立、许可证立场攻击、群体地图炮）。
- **高度不建议跨项目提及与传播**：不在其他项目社区提及或传播本项目与它的对比（褒贬皆不可），也不跨项目引流；推荐本项目请用自己的渠道。

> 执行口径：前四项零容忍（命中即无解释关闭 / 要求撤回）；末项「高度不建议」不自动关 PR，但维护者会公开要求修正，反复违反按零容忍处理。

### 2.5 隐私与离线红线（数据与账户）

- **代码零隐私 / 零个人数据**：不得包含真实账号 / cookie / token / 密钥、个人路径与设备名、真实用户样本与截图、含个人信息的测试夹具；测试凭据一律用明确标注的假数据。
- **禁止强制联网验证**：不得引入启动、解锁或功能可用性上的强制在线校验（激活码核验、强制登录才能进入、远程开关、云端租期）；断网必须可正常启动并使用。
- **离线全功能**：无网络时本地曲库、扫描、播放、队列、设置等核心能力完整可用（刮削 / 歌词在线源允许失败回退，不得报错阻断）；唯一例外是在线音源本身，且不得借在线能力反向限制离线功能。
- **数据存储本地化与位置标注**：新增任何存储模块（数据库 / 缓存 / 日志 / 配置 / 临时文件）必须在 PR 与文档中注明存储位置（应用数据目录下具体路径与访问方）；用户数据**必须存本地**，任何上传（含「匿名统计」「错误报告」「云同步」包装）零容忍。
- **禁止反向用户定位与非法数据获取**：不得引入设备指纹、追踪标识符（广告 ID / 持久化设备 ID / 跨会话追踪）、IP 级地理定位、隐蔽上报坐标、跨应用关联识别；不得越权读取文件 / 凭据 / 通讯录、绕过系统权限、隐蔽采集。用户显式授权的能力（如天气的系统定位）必须走平台能力层（[docs/platform-native-bridge.md](docs/platform-native-bridge.md)）：可关闭、仅用于该功能、不做二次利用。**边界（SEC-13）**：本条针对上传 / 跨应用追踪 / 服务端关联；**仅本机**的标识读取属列举例外，须满足「仅本机使用、绝不上传、可关闭或可重置、隐私政策披露」，新增前同步更新 `docs/privacy.md`。（旧 v3 设备绑定读取 `machine-id` / `MachineGuid` / `IOPlatformUUID` 的例外已随 vault 重架构移除，现行 vault 设备因子为每安装随机 `device.key`。）
- **禁止音乐平台之外的账户登录**：账户体系仅限在线音乐平台与用户自托管服务端（Subsonic / Jellyfin，凭据仅在本机与该服务端间使用）；**禁止**要求注册本项目账号、第三方云账户绑定 / 同步、厂商 ID 登录等个人数据存储类账户。

### 2.6 权限与维护红线（协作者 / 维护者）

对拥有写权限的协作者与维护者**对等适用**，违反视同红线（直至撤销权限）：

- **禁止借权限威胁**：不得以合并权限、关闭 / 锁定 Issue、打标签、CI 状态威胁、施压或报复他人。
- **禁止隐性合并要求**：标准以本文为准，不得设置未公开的口头门槛、站队要求、私人交换条件。
- **CLA 统一适用**：只按 §1 与 [CLA.md](CLA.md) 执行，不得对个别贡献者豁免或加码；白名单仅限维护者 / 机器人，调整须走 PR 并公开说明。
- **禁止故意不合并**：满足全部门槛（红线、戒律、测试、文档、许可）的 PR 不得无故搁置；不予合并须给出可追溯的书面理由（命中红线按「无解释直接关闭」执行）。
- **优质代码一视同仁**：接受包括 AI 在内的一切优质产出（仍须满足 §2.3）；合并与否只看代码质量与本规范符合度，与贡献者身份无关。

### 2.7 处理梯度与申诉

由项目所有者执行（或其书面授权维护者），对写权限持有者同样适用（§2.6）：

| 档位 | 触发 | 处理 |
|---|---|---|
| 关闭 | 违反红线 / 贡献规则 | 无解释直接关闭 |
| 警告 → 关闭 | 同类违规反复 | 警告并关闭当前 Issue 与 PR |
| 永久 | 毁灭性提交、代码舞弊、注入 / 供应链投毒、恶意程序、窃取用户数据 | 加入协作黑名单 |

## 3. 环境与构建基线

前置环境与逐模块构建命令以两处为准（不再复述）：[docs/user-build-from-source.md](docs/user-build-from-source.md)（文首有太长不看版）、[.github/workflows/build-all.yml](.github/workflows/build-all.yml)（三端并行 + `pub get / analyze / test` + Zig `build test` + vault 端到端）。

速查（Linux 日常）：

```bash
bash app/core/build-linux.sh        # 全部原生模块（幂等；内核改动后必须重跑）
cd app && flutter pub get           # 依赖变更后
cd app && flutter analyze           # 必须 0 issue
cd app && flutter test              # 单元 + Widget 测试
cd app && flutter run -d linux      # 本地调试
```

注意点：

- **构建顺序敏感**：改 Zig 内核（`app/core/audio-engine/kernel/`）须先 `zig build -Doptimize=ReleaseFast` 再 CMake 构建 audio-engine。
- **CMake 复用旧内核库陷阱**：audio-engine 的 CMake 仅在 `build/libarchoera_kernel.a` **不存在**时才从 `zig-out/lib/` 拷贝；改内核后必须 `rm -f app/core/audio-engine/build/libarchoera_kernel.a` 再构建，否则测试/引擎仍用旧内核（曾导致随机跳转测试排查走偏）。
- Windows 用 `app/core/build_windows.bat`（vcpkg + MSVC 一站式）；macOS 用 `bash app/core/build-macos.sh osx-arm64`（Apple Silicon）或 `osx-x64`（Intel），Flutter 构建用 `FLUTTER_XCODE_ARCHS=arm64|x86_64` 钉死。
- 三端行为一致性是验收标准：涉及 FFI / 平台壳 / 路径解析的改动应尽量三端验证，未覆盖的端须在 PR 说明原因与风险（戒律 #12）。

## 4. 架构戒律（硬性规则）

源自 [docs/architecture.md](docs/architecture.md) 的已确认决策，**违反即打回**；变更走决策修订流程（§13）：

| # | 戒律 | 说明 |
|---|---|---|
| 1 | **桌面端零 TCP 端口** | 不引入本地监听端口 / loopback 服务；进程间通信只用 FFI 与受控子进程（当前仅 `archoera-vault`，stdio） |
| 2 | **纯 Dart 平台协议层** | 网易云 / 酷狗 / QQ 音乐等平台签名与请求逻辑全部纯 Dart（`app/lib/apis/`、`app/lib/services/<platform>/`），不引入 Node 侧车、不起子进程跑业务 |
| 3 | **重型处理走 FFI 直连原生** | 音频引擎（C）、扫描（C#）、刮削（C++）、Songloft（Go）均进程内 FFI；新能力优先挂既有模块，不开新语言栈 |
| 4 | **UI 不直连传输层** | 引擎 / 扫描事件统一经 Dart 事件总线（`stores/event_bus`）转译为 `player:*` 等事件；UI 只消费总线与 Riverpod 状态 |
| 5 | **状态管理 Riverpod，路由 go_router** | 不混入其他状态方案；跨页状态进 `stores/`，页面局部状态留页面 |
| 6 | **下沉需证据驱动** | Dart → 原生下沉必须 `profile → 命中阈值 → 只下沉该模块 → 回归对比`，不主动重写、不预防性优化（决策 #16） |
| 7 | **存储隔离** | 媒体库 `library.db` 与用户库 `user.db` 物理隔离，均 WAL + busy_timeout；新增表/迁移写清归属与访问方（架构 §8）；配置走 `config/settings.json` 原子写 + 迁移 |
| 8 | **隐藏即静默** | 高频推送（FFT 频谱 / position / 歌词滚动）在 UI 不可见时必须停止轮询或推送（架构 §5.5） |
| 9 | **Flutter 零解析负担** | 歌词等复杂数据在 Dart 业务层解析 / 标准化，UI 只消费标准化行数组（架构 §10.2） |
| 10 | **FFI 契约零回归** | `engine_bindings` / `scanner-ffi` 等符号与行为是契约；变更须向后兼容（或两侧 + 文档 + 测试同步），行为零回归 |
| 11 | **禁大子进程 / 非 FFI 运行时** | 见 §2.2；Node 侧车已废弃不可逆，子进程仅限 `archoera-vault`，新语言栈先走 §13 |
| 12 | **多端一等公民** | 三端能力对齐；平台差异收敛到平台能力层（[docs/platform-native-bridge.md](docs/platform-native-bridge.md)）+ 每平台 adapter，能力缺失静默降级；**禁止「只在一端悄悄可用」**；平台相关改动三端审视（Windows 侧注意 ANSI 代码页 / 窄路径等编码边界），未验证的端在 PR 显式说明；合并口径见 §2.2 |
| 13 | **UI 规格单一来源** | 以 [`ArchoeraC/ArchoeraMusic-UI`](https://github.com/ArchoeraC/ArchoeraMusic-UI)（skill `archoera-music-ui`）为唯一设计原型；本仓库内部新页面不以现有 UI 源码 / 截图或历史 Web 版反推规格（此约定仅约束本仓库内部设计流程，不限制第三方依 AGPL-3.0-or-later 使用、复制、修改或分发本仓库 UI 实现、样式与截图）；落地用 Flutter 原生实现，复制其文本 / 资源时按 MIT 保留声明；AGPL 边界见 [docs/ui-design-baseline.md](docs/ui-design-baseline.md) |

## 5. 代码规范（分语言）

### 5.1 Dart / Flutter（`app/lib/`、`app/test/`）

- **Lint**：以 `app/analysis_options.yaml`（`flutter_lints`）为准，`flutter analyze` 零告警；`// ignore:` 须附原因注释。
- **目录归属**：

  | 目录 | 放什么 |
  |---|---|
  | `lib/apis/` | 纯 Dart 平台 API 协议实现（netease / kugou / qqmusic / lyric） |
  | `lib/app/` | 应用壳：bootstrap / router / shell / theme_provider |
  | `lib/pages/` `lib/widgets/` `lib/settings/` `lib/theme/` | 页面、组件、设置弹窗、主题 |
  | `lib/services/` | 业务层：playback / scanner / scraper / streaming / lyrics 等 |
  | `lib/stores/` | Riverpod 状态：app_prefs / playback_session / event_bus |
  | `lib/eta/` | 自建图标字体引用（见 `lib/eta/README.md`） |

- **文案（i18n）**：全部走 gen_l10n（`l10n.yaml`，模板 `app_zh_CN.arb`），新增 key 同步补 `app_en.arb`，禁止硬编码中英文字符串。
  - 命名参数（`use-named-parameters: true`）：带占位符的生成方法参数为命名必填，禁止位置传参。
  - ICU 转义（`use-escaping: true`）：字面单引号写作 `''`（如 `don''t`）；`'...'` 包裹内容按字面量处理。
  - 访问方式：Widget 层 `context.l10n`，非 Widget 层 `l10nProvider`；不要直调 `AppLocalizations.of(context)`，不要用单字母别名。
  - 删除功能时同步从所有 `app_*.arb` 移除不再引用的 key（含 `@key` 元数据）。
- **图标**：统一用自建 `EtaIcons`（必要时 `EtaMark`），不混用 Material 字形；新字形按 `app/eta-tools/eta_icons/` 流程生成登记，不手写字体。
- **UI 设计来源**：本仓库内部新界面只取自 `archoera-music-ui` skill（含 `references/`、`assets/tokens.json`），提交说明注明依据的 commit / tag；skill 覆盖不到的先用最接近的 token 组合并记录缺口（§4 #13）。该内部流程不限制第三方依 AGPL-3.0-or-later 使用、复制、修改或分发本仓库现有 UI。
- **注释**：公共 API（service / binding / store）给 dartdoc；协议与坑点（如 SQLite 双库并发、`source: process` 预加载）写清「为什么」。
- **日志**：不用 `print` / `debugPrint` 直出敏感信息（cookie / 密钥 / vault 内容）；含凭据的路径与 URL 先脱敏。

### 5.2 C 音频引擎（`app/core/audio-engine/`，含 Zig 内核 `kernel/`）

- 管线顺序 `decode → resample → eq → loudness → limiter → tempo → fft → encode(可选)` 不可随意调整；新增 DSP 节点需更新架构文档与 CLI 参数表（架构 §5.6）。
- 新解码格式走 **Zig 内核逐格式渐进接管**（`docs/audio-kernel-zig.md`），保持「EraAudio 优先尝试、失败回退 FFmpeg/Stable」语义与错误码契约。
- 内存安全：FFI 边界缓冲大小显式计算并注释（历史段错误：FFT 输入缓冲需 `fftSize×32 float`）；转储 / 探针工具命名 `*_dump` / `*_probe`（已被 .gitignore 覆盖，不入库）。
- Zig 内核第三方来源（参考实现 / 移植表）必须在 `docs/audio-kernel-zig.md` 登记表更新。

### 5.3 C#（`app/core/scanner/`）

- NativeAOT 约束：避免重型反射 / `dynamic` / 未注解序列化，发布模式必须可 AOT。

### 5.4 Rust（`vault-rs/`、`tempo-rs/`、`downloader/`、`scraper-crypto/`）

- 提交前 `cargo fmt --check` 与 `cargo clippy` 无新增警告；测试放 `tests/`。
- FFI 导出符号（`#[no_mangle] pub extern`）是契约（戒律 10），签名变更需同步 Dart 绑定与冒烟测试（如 `app/test/engine_config_abi_test.dart`）。
- **vault 属安全边界**：改握手协议 / marker / 份额存储 / 沙箱护栏须同步 [docs/vault-security-notes.md](docs/vault-security-notes.md)，测试改动不得把测试专用逻辑引入生产构建路径（SEC-19 已删除测试明文存储后门；`vault_testing` 仅保留构建标记）。
- 本地跑：`test.sh`（Linux 端到端）、`test-windows.sh`（Wine）、`cross-macos.sh`（交叉编译检查）、`gen_testdata.sh`（**仅确认格式未变时**重生成黄金夹具）。
- **字节兼容锚点**：容器格式与 KDF/HKDF/AEAD 语义由 `app/core/vault-rs/testdata/` 的**冻结黄金夹具**锚定（C# 活体 oracle 已于 2026-10-12 随 `app/core/vault/` 删除）。

### 5.5 C++（`app/core/scraper/`）

- CMake ≥ 3.16；新增依赖优先 header-only 并登记 `THIRD-PARTY-LICENSES.md`；新增刮削数据源须同步 [docs/local-library.md](docs/local-library.md) 数据源列表与设置页文案（i18n）。

### 5.6 Go（`app/core/songloft/`）

- 仅提供 Songloft 客户端 FFI（`libarchoera_songloft` c-shared）；协议实现放在 `songloft/` 包内。
- 只用标准库，不依赖第三方 module；不读写本地曲库数据库，不引入服务端状态。

### 5.7 FFI 资源所有权（跨语言通用）

- **谁分配谁释放**：每个跨边界分配有唯一所有权方与唯一释放点；所有权转移显式注释（`transfer` / `borrow`），禁止双侧释放或漏释放。
- **缓冲区显式化**：大小显式计算并注释依据（历史教训：FFT 输入缓冲 `fftSize×32 float`，曾因引擎块 8192 float 越界致段错误）；禁止「先给个大概值」。
- **Dart 侧生命周期**：原生资源显式 `dispose` / `stop`，`stop` 路径 join 引擎线程后再清理（对齐 `archoera_mediaengine_destroy` 语义）；Finalizer 只作兜底，不作主清理路径。
- **新增 FFI 符号三件套**：原生实现 + Dart 绑定 + 冒烟测试，缺一不合入（§6）。

## 6. 测试与验收门槛

| 层 | 位置 / 命令 | 何时必须跑 |
|---|---|---|
| Dart 静态检查 | `cd app && flutter analyze` | 每次 PR |
| Dart 单元 / Widget | `cd app && flutter test`（`app/test/`） | 每次 PR |
| 原生模块测试 | 各模块 `tests/`；Zig `zig build test`；Rust `cargo test --manifest-path app/core/<mod>/Cargo.toml` | 改动对应模块时 |
| vault 端到端 | `app/core/vault-rs/test.sh`（Linux）/ `test-windows.sh`（Wine）/ `cross-macos.sh` | 改动 vault / 会话存储时 |
| 三端构建 | `.github/workflows/build-all.yml`（tag `v*` 或手动触发） | 合入主干后由维护者触发 |
| 手动回归 | 播放 / seek / 切歌 / 登录 / 扫描 / 刮削核心路径 | 涉及播放链路与数据面改动时 |
| 基准 / 性能 | `app/core/audio-engine/tests/bench/run_suite.py`（内核单测 + ctest + 逐格式 scorecard + 池并发 + scanner）+ 内存基线对比 | 触及解码 / DSP / 播放 / 内存 / 缓存链路时 |

要求：

- **红牌机制（§2.3）**：PR 未附本地测试证据、或 CI 红仍请求合并 → 直接拒绝。
- 新功能原则上带测试（解析、状态机、store、门禁类必须有；纯 UI 布局可用 Widget 冒烟）；修 bug 先补能复现的失败测试再修到绿。
- 测试不得依赖网络真实账号登录态；平台 API 测试用可离线验证的纯函数或 mock。
- **基准与性能回归**：触及解码 / DSP / 播放 / 内存链路的 PR 须附基准对比（同机同语料 + 环境与复现命令）或说明不适用；内存改动附基线对比。
- **测试素材版权**：禁用受版权保护的音频，统一用合成语料（高熵噪声、正弦 / 扫频、合成语音）或明确可再分发的许可样本；入仓须附来源与许可说明。

## 7. 提交规范（Commit / PR）

### 7.1 Commit message

遵循 **Conventional Commits**，格式 `type(scope): 摘要`：

> 请不要以其他任何语言进行具有明显意义的攻击性描述，「作者与其他开发者呆并不代表傻」。

| type | 用途 |
|---|---|
| `feat` | 新功能 |
| `fix` | 缺陷修复 |
| `docs` | 仅文档（`docs/`、README、模块 README） |
| `refactor` | 重构（不改行为） |
| `test` | 仅测试 |
| `chore` | 构建 / 脚本 / CI / 版本号（版本号固定 `chore(version): x.y.z+n`） |

scope 用模块 / 子系统名，小写风格与历史一致，如 `playback`、`audio-engine`、`kernel`、`master-pool`、`ui`、`scraper`、`scanner`、`songloft`、`vault`、`settings`、`eta`、`test`、`engine`。

示例（取自真实历史）：

```
feat(playback): 内存播放（不落盘）模式 S2/S3 + 文档
fix(audio-engine): segstore 进程池锁改 pthread_once 惰性初始化（MSVC 兼容）
chore(version): 0.9.14+5
```

- 摘要一行 ≤ 72 字符为宜；正文补充动机、方案、验收方式。
- **一个提交一件事**：功能、格式化、文档改动不混提交；提交需可独立构建（至少不破坏 `flutter analyze` / `flutter test`）。

### 7.2 PR 要求

PR 描述须包含：

1. **动机与方案**（关联 Issue 编号，如有）；
2. **改动范围**：触及的模块（Dart / 原生 / 文档 / CI）；
3. **验收证据**：`flutter analyze` / `flutter test` 结论；原生改动附对应构建 / 测试结果；**已验证平台**（未覆盖的端说明原因与风险）；
4. **许可确认**：完成 [CLA](CLA.md) 签署（`cla` 绿；白名单除外）；敏感提交（LICENSE、发布、CI，见 §11）仍须 GPG / SSH 签名；
5. **依赖变更**：引入第三方依赖须附许可兼容性说明与 `THIRD-PARTY-LICENSES.md` 更新（§9）；
6. **提交者确认**：PR 作者须评论一条内容仅为 `/confirm` 的评论；`protect-main` 把 `author-confirm` 设为必需检查，Code Owner approval 不能替代，之后推送新提交需重新确认。维护者 bypass 仅用于紧急 / 故障场景。

评审顺序「**红线 → 架构戒律 → 测试门槛 → 文档同步 → 许可合规**」；命中红线无解释关闭，非红线的不予合并须给书面理由（§2.6）。

> 新增数据存储（数据库 / 缓存 / 日志 / 配置 / 临时文件）须按 §2.5 在描述中注明存储位置与访问方；涉及平台行为须说明三端影响，主张「平台硬性限制」须附依据（§2.2）。

## 8. 文档规范

- **设计文档**放 `docs/`，kebab-case 命名；文首带 `> 状态：<稿次> · <日期>`；决策变更加「修订块」注明日期与结论，不无痕改写历史结论（对齐 `docs/architecture.md`）。
- **影响架构决策的 PR 必须同步文档**：`docs/architecture.md`（含「附：已确认决策记录」追加条目）、受影响专题文档、README / docs 章节；只改实现不改文档视为未完成。
- **UI 规格变更**须同步 [docs/ui-design-baseline.md](docs/ui-design-baseline.md) 与 `docs/architecture.md` 决策记录。
- **面向用户的功能**（设置项、扫描 / 刮削行为、快捷操作）同步更新 docs/ 对应功能文档（如 [docs/local-library.md](docs/local-library.md)）。
- 模块内约定写模块 `README.md`（如 `app/lib/eta/README.md`），不堆进根文档；文档语言中文为主，代码 / 符号 / 命令保留原文。
- **已完结的设计稿与历史快照归档到 `docs/archive/`** 并在 `docs/archive/README.md` 登记一行理由，不留在 `docs/` 根目录。
- **基准与性能文档**必须可复现：附环境、语料、方法与复现命令；原始数据与评分存 `app/core/audio-engine/tests/bench/`；对外表述遵守 §2.4。

## 9. 第三方依赖与许可合规

> 详见 [许可与授权 §2.2](docs/licensing.md#22-第三方代码的约束)，本节为执行清单。

- **许可白名单基线**：MIT / BSD / Apache-2.0 / ISC / MIT-0 / CC0 / OFL，以及 weak-copyleft（LGPL-2.1+ / LGPL-3.0+ / MPL-2.0），逐项登记后可引入。
- **禁止引入**：GPL-2.0-only、SSPL / BSL、禁止商业使用的自定义协议、非 OSI/FSF 认可的源可用许可。
- **功能红线依赖（§2.1 / §2.2）**：广告 SDK、埋点 / 统计、付费墙 / 内购组件、内网穿透库、非 FFI 运行时绑定——许可再宽松也禁止。
- **供应链（§2.2）**：不引入整套第三方实现 / 预编译产物；依赖须来源可溯 + 许可登记 + **公开可获取**（禁私有 git / 私有 registry）；锁定文件（`app/pubspec.lock`、各模块 `Cargo.lock` / `go.sum`）随仓库提交，升级须在 PR 说明动机与 diff 审查结论；构建期不得联网拉取未登记产物。
- **登记义务**：每个直接与间接第三方依赖须在对应模块 `THIRD-PARTY-LICENSES.md` 列明上游来源、许可证、版权、涉及文件范围。
- **UI 设计规格（ArchoeraMusic-UI）**：skill 仓库现行 **MIT**（早期版本为 AGPL-3.0-or-later，按所钉 commit 的 `LICENSE` 为准），可与本仓库 AGPL 自由组合；复制其文本 / token / 预览代码 / 图片只需保留版权与许可声明，登记到 [docs/acknowledgements.md](docs/acknowledgements.md) 属溯源惯例而非许可条件。本仓库 UI 实现随应用源码整体按 AGPL-3.0-or-later 分发，第三方可依 AGPL 自由使用、复制、修改与分发。反向把本仓库 AGPL 源码放进 MIT 仓库不改变其许可：含 AGPL 代码的分发须整体满足 AGPL。详见 [docs/ui-design-baseline.md](docs/ui-design-baseline.md)。
- **字体 / 图标资源**同样受管：新字形来源与改作说明进 `app/eta-tools/` 对应 README 与 [docs/acknowledgements.md](docs/acknowledgements.md)；非 OFL 字体（MiSans / HarmonyOS Sans）不得二次分发源文件或改编。
- **品牌与 fork（品牌未授权）**：AGPL 授予代码自由，不含品牌——项目名、logo、EtaMark、官方渠道与签名不得被 fork 用于暗示官方背书。fork 再分发须更换名称与品牌标识、使用自有更新渠道、完整履行 AGPL 义务；官方产物仅以本仓库 GitHub Releases 为准，非官方渠道产物不背书、不提供支持。
- `pubspec.yaml` 的 `dependency_overrides` 属实验性区，增删需附验证结论注释。

## 10. 安全规范

- **禁止提交（§2.5 执行项）**：真实凭据、cookie、token、密钥文件、个人路径、设备名、真实账号夹具；代码与测试一律用假数据，截图先脱敏。
- **数据不出本机**：用户数据仅存本地；新增存储模块注明位置与访问方；任何向第三方上传均为红线。
- **定位与权限最小化**：系统定位等敏感能力必须走平台能力层（[docs/platform-native-bridge.md](docs/platform-native-bridge.md)）：用户显式授权、可关闭、仅限声明用途、无设备指纹与追踪标识；权限申请范围与功能声明一致。
- **漏洞上报**：安全漏洞（vault / 凭据与会话、注入 / 提权 / 数据泄露、供应链投毒）按 [SECURITY.md](SECURITY.md) 走私密渠道，禁止公开讨论；修复发布前不公开细节。正常缺陷走公开 Issue（§12）。
- **vault 边界**（[docs/vault-security-notes.md](docs/vault-security-notes.md) 为规范文本）：
  - 测试构建（`build-test.sh` → `archoera-vault-test`）与生产唯一区别是构建标记（TEST），存储后端一致（SEC-19 已删除测试明文后门，headless 测试用生产 `FileStore`）；测试产物绝不允许进入生产构建路径或发布产物。
  - 支持模式仅 **crypto（默认，`'C'`）** 与 **slots（`'S'`：m1 / m2a / m2b）**，其中 **m2b 为本机级·较弱**（单因子、无口令无恢复，推荐 m1 / m2a）；旧 v1/v2/v3 与 `init` / `init-password` / `init-device` / `switch-mode` 等命令已移除，旧 vault 无迁移（重置）。
  - PROD marker 双重校验（`--version` + 握手 marker）不得削弱，改动需同步 `docs/vault-security-notes.md` 与 `docs/archive/credential-vault-plan.md`；其定位是「防误用测试构建」而非二进制完整性防护（marker 可被自编译后门伪造），应用层完整性由 **key1 签名的原生完整性清单（F5）** 承接。
  - 新增 env 开关遵循同一信任边界：显式 env 只服务测试 / CI，生产路径不得设置（旧 `ARCHOERA_VAULT_PARENT_OK` 已完全移除，生产路径不得再设置任何 `ARCHOERA_VAULT_*`）。
- **凭据落盘**一律走 vault，禁止明文写配置 / 数据库 / 日志；`enc:v1:` 字段级加密仅供旧库迁移回退，新凭据统一以 `uid` 承载入 vault。
- 网络相关改动：桌面端零 TCP 端口（戒律 1）；出网请求只允许既有平台 API / 刮削源 / 既有原生模块范围内的新端点。

## 11. 仓库卫生

**禁止入库**（`.gitignore` 已覆盖大部分，新增临时产物先补 ignore 规则）：

- 构建产物：`app/build/`、各模块 `build/`、`target/`、`bin/`、`obj/`、`zig-out/`、`dist/`；
- 调试产物：`*_dump`、`*_probe`、`*.pcm`、`*.log`、本地截图（`issuescreenshot/`）；
- 本地参考：`reference/`（内嵌参考仓库）、`Icon化/`；
- 大文件：`*.tar.gz`、`*.apk`；确需入库的二进制资产（字体等）先在 PR 说明理由与许可。

分支约定：

- `main` 为主干，保持可构建可测试；功能开发用特性分支（`feat/xxx`、`fix/xxx`）走 PR（维护者小修可直接推但须符合提交规范）。
- **历史保护**：`main` 禁止 force push 与已推送历史的改写 / rebase；纠错走新提交（优先 `revert`）。
- **签名要求**：维护者的敏感提交（LICENSE 变更、`chore(version)` 发布、本规范与 CI 变更）必须 GPG / SSH 签名。

## 12. Issue 与缺陷报告

> **边界**：正常缺陷走公开 Issue（可见 UI Bug、未触及安全模块的调用 bug、模块间通讯异常、非正常崩溃）；**安全漏洞不走此处**，按 [SECURITY.md](SECURITY.md) 走私密渠道。

缺陷报告请包含：

1. **平台与版本**：Linux / Windows / macOS + 应用版本（设置 → 关于，或 bundle 内 `--version`）；
2. **引擎模式**：Stable(FFmpeg) / EraAudio；内存播放 / 文件模式（若涉及播放）；
3. **复现步骤**（最小化）与**期望 / 实际行为**；
4. **日志**：`logs/` 对应片段——**先脱敏**（去除 cookie / token / vault 报文）；
5. 音质 / 解码问题：附容器 / 编码 / 采样率 / 声道，必要时提供最小可复现样本。

功能请求请说明使用场景与三端范围预期；架构级提案先读 `docs/architecture.md` 决策记录，避免重复已否决方案（如侧车、libmpv 直连）。

> 社区行为约束（§2.4）同样适用于 Issue / PR 讨论：只谈事实、数据与复现步骤；引用 EraAudio 基准时附口径与局限声明。

## 13. 维护者职责（版本 / 发布 / 决策记录）

- **版本号**：`app/pubspec.yaml` 的 `version`，语义化 `x.y.z[-预发布][+构建号]`（语法约束见该文件注释）；发布流程 `chore(version): x.y.z+n` → 打 `v*` tag 触发 CI 三端构建与 Release。
- **发布前检查**：`flutter analyze` / `flutter test` 全绿；三端 CI（workflow_dispatch 手动触发一次）通过；README 版本相关基准 / 功能描述准确；`THIRD-PARTY-LICENSES.md` 与实际依赖一致。
- **决策记录**：架构决策变更（新增戒律 / 推翻既有决策）需更新 `docs/architecture.md` 决策记录追加编号条目 + 修订专题文档 + PR 显著标注，必要时开公告 Issue 收集反馈。
- **评审纪律（§2.6）**：禁止借权限威胁、禁设隐性门槛、禁无故搁置合格 PR；拒绝合并须书面理由（红线命中除外）。
- **许可变更**：须以签名提交更新 `LICENSE` 与 [许可与授权](docs/licensing.md)，并在 PR 中显著标注。
