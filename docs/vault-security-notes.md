# 凭据保险库安全说明
凭据保险库（`app/core/vault-rs`）对登录会话与流媒体服务器密码做本地加密存储。以下说明对**测试构建**与**发布产物边界**作出声明，**请勿在生产环境启用任何测试开关**。

> **安全漏洞请走私密渠道报告**（[SECURITY.md](../SECURITY.md)），禁止公开 Issue / PR / Discussion 讨论漏洞细节。
> 设计与实施细节见 [archive/credential-vault-plan.md](archive/credential-vault-plan.md)；增强方案的定稿与落地记录见 [vault-enhanced-scheme.md](vault-enhanced-scheme.md)；**已知缺口与待修复项**见 [archive/security-review-2026-10-11.md](archive/security-review-2026-10-11.md)。

## 支持的模式（现状 · 2026-10 重构后）
2026-10 的 vault 重构**移除了旧模式**：v1（OS 2-of-2）、v2（口令）、v3（设备密封 / 多封装）。随之删除 `DeviceEntropy.cs` / `Fingerprint.cs`，命令 `init` / `init-password` / `init-device` / `switch-mode` / `upgrade-device` / `rebind` / `clear-device-seal` / `set-recovery-password` / `clear-recovery-password` **全部移除**。**无迁移路径**：旧 vault 文件启动即报「vault 版本不兼容」，用户只能重置（重新登录）。

| 模式 | 代号 | 因子 | 说明 |
|---|---|---|---|
| **crypto（默认）** | `'C'` | 单因子 | 主密钥 K 整体存 **OS 安全存储**（Windows DPAPI / macOS Keychain / Linux libsecret）或 **`file` 后端**（`secret.key`，headless/Docker）；vault 文件不含密钥材料（`key_vault` 为零占位）。OS store 的键**按数据目录作用域**（`SecretKeyScope`，含 `dataDir`），修复旧版「跨数据目录 init 互相覆盖份额」的根因。 |
| **slots（`'S'` 容器）** | `'S'` | m1 / m2a / m2b | 头部槽位表以 KEK 封装 K，条目以 K 加密，尾部 `HMAC-SHA256(K, header‖entries)` 锚定（verify-before-decrypt）。因子模式由槽位集合推导，不写文件头。 |

`'S'`（slots）容器的三种因子模式：

| 因子模式 | 槽位 | 解锁因子 | 级别 / 定位 |
|---|---|---|---|
| **m1** | 口令槽 `kind=1` | 口令（Argon2id），自包含、无 OS 钥匙串 | **口令级**；口令遗忘即重置重建 |
| **m2a** | 口令+设备槽 `kind=4` + 恢复槽 `kind=3` | 口令 + 本地 `device.key`；`device.key` 丢失时用**一次性高熵 Crockford-Base32 恢复码**兜底 | **口令+本机级（最强）**；**推荐** |
| **m2b** | 设备槽 `kind=2` | 仅 `device.key`（本机免密，无口令） | **本机级（较弱）**；单因子，**不建议**用于高价值凭据 |

> **级别与建议（如实声明）**：m2b **无口令、无恢复**，安全级别仅等于本地 `device.key`（`0600`，但**同用户可读**）的存储强度——**读到 `device.key` + vault 文件即可离线解出全部条目**（已实测，单因子）。它相对 **crypto** 与 **m2a** **基本冗余且明显更弱**。项目**保留** m2b 为**受支持的弱选项**（不删除入口），但**推荐 `m1` / `m2a`**；UI 应明确标注「本机级（较弱）」。

KEK 派生（[SlotCrypto]）：口令槽 `Argon2id(口令, salt, ad = vaultId‖kind)`；设备槽 `HKDF-SHA256(deviceSecret, salt, "archoera.slot.device")`；恢复槽 `HKDF-SHA256(recoveryCodeBytes, salt, "archoera.slot.recovery")`；口令+设备槽 `HKDF-SHA256(Argon2id(口令) ‖ deviceSecret, salt, "archoera.slot.pwdev")`。

**`'S'` 容器布局**：

```
magic "AVLT" | 'S' | vaultId(16B) | createdAt(i64) | alg(1B)
             | slot 表（kind / m,t,p / salt(16) / nonce(12) / wrapped-K(ct‖tag)）
             | entry_count | entries…
             | trailer = HMAC-SHA256(K, header‖entries)
```

KDF 参数有**上限与下限**（[VaultLimits.ValidateKdf]：`m∈[8192 KiB, 256 MiB]`、`t∈[1,16]`、`p∈[1,8]`）——低于下限防「替换成极弱 KDF 槽」降级，高于上限防解锁前内存/CPU DoS。原子写（tmp → fsync → 替换）并保留一版 `.bak`；`Destroy` 删除 vault 文件 + `.bak` + `device.key` + 份额/锁定状态（**`.bak` 与 `device.key` 必须一并删，否则重置后残留可解副本**）。

### Argon2id 强度（用户可选 · init 参数 / `set-kdf`）
- **可选强度**：`init-m1` / `init-m2a` 接受 `--kdf-m <KiB> --kdf-t <迭代> --kdf-p <并行度>`（均为非密文、可走 argv；缺省默认档 `m=64 MiB / t=3 / p=1`）。`status` 对 **m1 / m2a** 以 `"kdf":{"m":…,"t":…,"p":…}` 回显当前档位（仅读文件头）；crypto / m2b 无口令 KDF 槽，省略该字段。
- **`set-kdf`（无数据损失重封装）**：`archoera-vault set-kdf <dataDir> [--kdf-m …]` 以**当前口令**（stdin 第一行）解锁口令承载槽，**保持主密钥 K 与全部条目不变**，仅以新参数、新 salt/nonce 重新封装该槽并重算尾部 HMAC（原子写 + `.bak`）。口令错误 / 槽被篡改 → AES-GCM 认证失败（fail-closed，不改动任何字节）。**m2a** 另需 `device.key`（缺失时转恢复码流）；**crypto / file / m2b 不支持**。
- **合法区间 / 应用预设**：`m∈[8192 KiB(8 MiB), 256 MiB]`、`t∈[1,16]`、`p∈[1,8]`，越界在派生前快速拒绝；预设 低 = `32 MiB/t=3`、中（默认）= `64 MiB/t=3`、高 = `256 MiB/t=4`。档位越高 = 离线暴破越贵，但**解锁越慢、单次解锁内存越多**；不改变因子结构。

### 在线退避 ≠ 抗离线暴破（如实声明）
- **在线退避是 best-effort，不是安全边界**：连续解锁失败按 `1s → 2s → … → 5min 封顶` 指数退避，锁定期间 `serve` 握手直接拒绝。slots 模式的退避状态落明文 `<dataDir>/vault.lockout`（**同用户可删 / 可改**）；crypto 模式内嵌于 `master-share` 份额。**删状态即可清零退避**，且**离线暴破根本不经过 vault 进程**。
- **真正的抗暴破杠杆只有两个**：**KDF 成本**（Argon2id 参数强度）与**口令 / 恢复码熵**。**勿把退避当作保密防线**。

## 三端：Rust 实现（2026-10）
**三端发行包**内的 `native/archoera-vault[.exe]` 统一为 `app/core/vault-rs` 的 **Rust 实现**（取代 C# NativeAOT；`app/core/vault/**` 已删除，字节兼容由 `testdata/` 黄金夹具锚定）：

- **Linux**：**静态链接**单文件（`+crt-static`；CI 走 musl 静态）。**免疫加载器注入**：静态二进制不依赖 `ld.so`，`LD_PRELOAD` / `LD_AUDIT` / `LD_LIBRARY_PATH` 对其**完全失效**。crypto 模式走 **`libsecret`（Secret Service / `org.freedesktop.Secret`）**——纯 Rust 直连 D-Bus（`src/secret_service/`，无新依赖；沙箱已放行 `AF_UNIX`），schema `archoera.vault` + 数据目录作用域 account（与 C# 时代逐字一致 → 老条目可读）；**无 D-Bus / 钥匙串锁定时明确报错（fail-closed），不静默降级**；headless 可显式选 `file` 后端（`secret.key`，0600）。slots（m1/m2a/m2b）本就自包含。
- **Windows / macOS**：Windows crypto 模式走 **DPAPI**（`CryptProtectData` / `CryptUnprotectData`，`CRYPTPROTECT_UI_FORBIDDEN`，密文落 `<dataDir>/sshare.bin`，后端指纹 `dpapi`）；macOS crypto 模式走 **Keychain**（`kSecClassGenericPassword`，service `archoera.vault`，account 按数据目录作用域 `{key}|{dataDir}`），`build-macos.sh` 按 RID 构建单架构，`.app` 与 native 库架构一致。
- **字节 / 协议兼容与打包**：容器格式（`'C'` / `'S'`）与 KDF/HKDF/AEAD 语义由 `testdata/` 的**冻结黄金夹具**锚定（`test.sh` / `test-windows.sh` 读回固定值）；构建入口 Linux `app/core/build-linux.sh`、Windows `app/core/build_windows.bat`、macOS `app/core/build-macos.sh`；SEC-08 完整性清单自动覆盖该文件。
- **验证现状**：Windows 侧**已在 Wine 上端到端实测**（DPAPI 读写、血缘校验、握手 10s / 空闲 30s / `set` 负载 30s 超时、畸形与超长输入、并发多会话、destroy 全量清理、退避状态篡改、跨 OS 互通）；会话超时与空闲自退以**内核阻塞等待**实现（**不引入轮询**）。macOS 侧**仅完成交叉编译与链接检查**，运行期仍待真机；Windows `SetProcessMitigationPolicy` 为 best-effort，Wine 下无法观测。
- **Wine 环境注意**：经 Unix 侧 `wine <vault>.exe` 直启时 Wine 不回填 `InheritedFromUniqueProcessId`（恒 0），血缘校验按「父进程缺失」拒绝运行；故 Wine 侧测试一律经 `wine cmd /c` 启动。属加载器行为而非实现缺陷。

## 测试构建（无明文后门，SEC-19 已删除）
- **三端产物**：Linux `build-test.sh`（`vault_testing` feature 条件编译）产出 `archoera-vault-test`，**仅改构建标记、存储行为与生产一致**，套件 `test.sh`（含内存护栏、安全落盘、沙箱完整性、黄金夹具四类回归）；Windows `test-windows.sh` 用 msvc-wine + LLVM `lld-link` 交叉构建后在 Wine 上跑真实产物（缺依赖时打印原因并跳过）；macOS `cross-macos.sh` 交叉构建双架构并断言 `minos` 与 `Security.framework` 链接，**仅编译期覆盖**。
- 历史上的测试专用明文存储开关 `ARCHOERA_VAULT_INSECURE_FILE_STORE`（C# `InsecureFileStore`）**已于 SEC-19 删除**。`test.sh` 与 CI 的 headless 后端改用**生产 `FileStore`**（`ARCHOERA_VAULT_BACKEND=file`），`VAULT_TESTING` 仅保留用于构建标记。测试产物 `archoera-vault-test` **绝不进入发布产物**（bundle / 安装包 / release artifact 均不含）。
- **显式明文模式 `'P'`（plain，opt-in）**：设置页第 4 张方案卡、切换前强警告、切换后须冷重启。它不是测试后门（生产二进制可用、不依赖 `VAULT_TESTING`），但语义就是**凭据以明文写入 `credentials.vault`（0600）**：任何能读数据目录的人/进程都能直接读到登录凭据，且 `.bak` 同为明文。默认仍是 `crypto`。

## 构建标记校验（防「误用测试 / 构建」混入）
> **定性**：本节机制只是**构建自报指纹校验**，用于防止**误用测试构建**，**不是**「二进制替换防护」——marker 是可自报的字符串（无签名 / 无认证），攻击者可自行编译输出 `ARCHOERA-VAULT-PROD-*` 的后门 vault 通过校验。真正的应用层二进制完整性由 **key1 签名的原生完整性清单**承接（见下节 F5，SEC-08）。

- **双重校验（fail-closed）**：① **加载前校验**：`archoera-vault --version` 输出 `ARCHOERA-VAULT-PROD-*` 才允许解析默认路径二进制；② **握手内 marker 校验**：每次 serve 会话的握手应答尾部携带构建标记 `BuildInfo.Marker`。主程序解析应答第 5 字段——默认路径解析的 vault 必须为 PROD 标记，**缺失或非 PROD → 杀进程 + 删除默认路径副本 + 拒绝解密 + 置版本异常 fatal 态**，UI 顶层 `VaultVersionGate` 全屏拦截，**仅允许用户退出**。
- 该机制可拦截**被替换为官方测试构建**（TEST 标记）的情形；**无法识别**攻击者自行编译、照旧输出 PROD marker 的后门二进制。`ARCHOERA_VAULT_BIN` 仅作为显式信任边界供测试/CI 使用（生产路径绝不设置）：它跳过 PROD 校验，但 marker 存在性仍校验，且 **SEC-08 清单校验仍适用**。

## 父进程身份校验（F3 · 无环境变量信任）
- 旧版的 `ARCHOERA_VAULT_PARENT_OK` 环境变量**已完全移除**——血缘校验不再读取任何环境变量作为信任来源；现状是 vault 比对由 **OS 提供**的父进程 pid + 父进程可执行文件路径 与「**由 vault 自身位置推导出的预期主程序路径**」：Linux `getppid` + `read_link("/proc/<ppid>/exe")`；Windows `NtQueryInformationProcess` + `OpenProcess` + `QueryFullProcessImageNameW`（路径比较**忽略大小写**，已在 Wine 实测，唯 Wine 直启不回填父 pid）；macOS `getppid` + `proc_pidpath`（libproc 经 `dlopen`/`dlsym`，优先 `libproc.dylib`、回退 `/usr/lib/libproc.dylib`，运行期**仍待真机**）。
- 仅**打包布局**（vault 位于 `<dir>/native/<vault>`，预期主程序为 `<dir>/archoera_mvsync[.exe]`）作路径绑定；dev/测试布局（目录名非 `native`）与预期主程序缺失时**放行**（仅记日志，避免自砖）。
- **残余（如实）**：同用户攻击者若在**预期主程序路径放一个自造二进制**再 spawn vault，本校验无法与「主程序被替换」区分——即威胁模型声明的硬上限，属 L4 信任根范畴。

## 进程自我保护（F4 · best-effort）
vault 进程**入口即硬化**（`main` 调 `guard::harden_process()`，**覆盖所有命令**，不只 `serve`——一次性命令 `init-*` / `set-kdf` / `destroy` / `status` 同样在内存里持有口令与主密钥）：

- **内存护栏**（[`app/core/vault-rs/src/memguard.rs`](../app/core/vault-rs/src/memguard.rs)）：主密钥 / KEK / 单条明文（`get` 结果、`set` 负载、握手口令）一律进 **`LockedBuffer`** —— Linux/Unix `mlock` + Linux `madvise(MADV_DONTDUMP)`；**Windows 改为按需原地加密 `CryptProtectMemory(CRYPTPROTECTMEMORY_SAME_PROCESS)`**，drop 时**先 zeroize 再解锁**；启动时尽力抬高额限（`RLIMIT_MEMLOCK` 软限→硬限，仅 Unix），失败则**如实告警并降级为「仅 zeroize」**（`selftest-mem` 查 `locked` / `encrypted`）。**每缓冲独占页**（页对齐），否则相邻小缓冲的 `munlock` 会把仍在使用的缓冲一并解锁。明文只经 `LockedBuffer::with_plain(...)` 闭包**短时**取得。
- **Windows 为何不用 `VirtualLock`**：它受工作集配额约束，非管理员进程经常直接失败，而为让锁定成功须先调 `SetProcessWorkingSetSize`——两者的**静态导入**同时出现正是「隐藏自身 / 反取证」的启发式画像，会让静态 ML 检测给出高分。改用 `CryptProtectMemory` 后 pagefile 里落下的是**密文**，密钥为「本次开机 + 本进程」作用域，`SAME_PROCESS` 下其它进程（含同用户 / admin）**无法解密**。**如实残留**：数据在加密前、以及调用方解密期间**仍是明文**。Windows 不再导入 `VirtualLock` / `VirtualUnlock` / `SetProcessWorkingSetSize`。
- **Linux / Windows / macOS 加固**：Linux `prctl(PR_SET_PDEATHSIG, SIGTERM)`（父死自动退出）、`RLIMIT_CORE=0`、`PR_SET_DUMPABLE=0`，以及 **seccomp-BPF denylist**：命中 `ptrace` / `process_vm_readv|writev` / `execve` / `bpf` / 内核模块 / 命名空间 / `io_uring`，以及 **`AF_INET` / `AF_INET6` 的 `socket()`** → `SECCOMP_RET_KILL_PROCESS`（`SIGSYS` 杀进程）；**`AF_UNIX` 一律放行**（libsecret / D-Bus 仍可用），`clone`/`clone3` 有意放行（避免自砖）；`selftest-seccomp list` 对每条被拒系统调用各 fork 子进程**实际调用一次**验证（实测 `killed=33/33`）。Windows `SetProcessMitigationPolicy` —— ACG、CIG、ExtensionPointDisable、StrictHandle、CFG、ImageLoad 约束，**全部 best-effort**（失败即忽略，不阻断启动）；macOS 仅 `RLIMIT_CORE=0`（无 seccomp 等价物；`ptrace(PT_DENY_ATTACH)` 已废弃且属反调试，明确不用）。
- **边界（重要）**：全部 **best-effort、fail-open**（内核不支持 / 受限容器 / 策略失败时静默降级，**绝不令 vault 启动失败**）；OS 终止（`SIGSYS` / `STATUS_DYNAMIC_CODE_BLOCKED`）经既有**崩溃标记**路径暴露，下次启动由 `VaultCrashGate` 提示，**没有实时 UI 告警**；**任何情况下都不删除用户数据**（自毁 = 进程终止 + 会话态清零，**≠ 数据销毁**）；这只是**进程自我保护**，不构成对「主程序被攻陷 / 同用户替换主程序」的防线。

## 应用层信任根：key1 签名的原生完整性清单（F5 · 取代 OS 代码签名承诺）
- **原生完整性清单 `ARCHOERA-NATIVE-MANIFEST.txt`**（构建期对 `native/` 全部文件生成 SHA-256）由 **key1 签名**为 `ARCHOERA-NATIVE-MANIFEST.sig1`（ECDSA P-256 / SHA-256）。
- 运行期 `NativeIntegrity` 用**二进制内嵌公钥**（`app/lib/app/watermark.dart`）**先验签、再比对摘要**：签名存在但不合法 → **fail-closed**（抛错、拒绝加载该库）；无签名（仅摘要）回退为 hash-only 并提示一次；开发态 / 无清单跳过并警告（保证 `flutter run` 与测试可用）。**vault 二进制在 spawn 前**亦经该清单校验（`VaultProcess._resolveBinary`），不再依靠可伪造的 `PROD-*` marker 作主防线。
- **CI 覆盖面**：流水线为 **build → sign → package** 三段；tag 发版时受保护 `release` 环境的 `sign` 作业先给原始产物注入 `.sig1`，随后 package 作业再封包，故 **deb / rpm / AppImage / flatpak / pkg.tar.zst / nixos tar / macOS DMG+zip / Windows Inno `.exe`+便携 zip** 全部内含已签名清单（外层 `<asset>.sig1` 仍由 release 作业签发）。手动 `workflow_dispatch` / Nightly 不经 release environment 签名，回退为 hash-only。
- **硬上限（如实）**：验证逻辑本身运行在**可被替换的进程**里，且 `ARCHOERA_VAULT_BIN` 显式指定时清单若缺失（dev）会跳过——**替换主程序 / 同用户运行期注入主程序不可防**，需要 OS 代码签名或硬件根（TPM / Secure Enclave）。**OS 代码签名当前不推进**（见 [supply-chain.md §2](supply-chain.md)）——因此**应用层 key1 签名清单是当前的真实性机制**：用户可用分发公钥**离线**核验 `.sig1` 与清单。

## 信任根边界（威胁模型声明）
- **应用层防线覆盖范围**：爆破主密钥（→ 强 KDF + 退避锁定 + 高熵因子）已纵深防护；**替换 vault 二进制**由 key1 签名清单覆盖（攻击者无 key1 不能同时改文件与清单），构建标记仅再兜「原样换成官方 TEST 产物 / 缺 marker」。
- **同用户攻击者不在防线内**：父进程身份校验只保证「它确实是预期主程序 / 直接父进程」，无法保证「主程序未被篡改」；同用户攻击者可自行 spawn vault 并自选会话密钥 `H/C`——血缘 / 握手只防「无主进程上下文的误用与自动化」，**不防同用户进程**。
- **信任根在主程序进程**。攻击者**同时替换主程序（Dart 可执行 / FFI 库）** 或**在其内嵌主动联网上传程序段**时，vault 视主进程为合法握手对象——此威胁超出应用层能力；**OS 代码签名不推进**（见 [supply-chain.md §2](supply-chain.md) / [security-review SEC-25](archive/security-review-2026-10-11.md)），该缺口**如实保留**。本方案无法承诺拦截「同用户权限下完全控制进程 / 按源码重实现的攻击者」（Kerckhoffs 原则，见 [credential-vault-plan §1.2](archive/credential-vault-plan.md)）。

## 凭据存储与恢复
- **crypto 模式**：K 存 OS 安全存储 / `file` 后端；OS store 键按数据目录作用域（含 `dataDir`），避免跨目录覆盖。`file` 后端为**单因子**（`secret.key` 0600），密钥文件泄露 = 凭据全泄露，选用即显式接受该降级（headless / Docker 场景）。
- **slots 模式**：m1 口令遗忘 = 数据不可解 → 重置重建；m2a `device.key` 丢失可用**恢复码**解锁（恢复码仅初始化时输出一次；**当前不提供「重新生成恢复码」命令**），口令与恢复码皆丢失 → 重置重建；m2b 仅本机 `device.key`，无口令无恢复，`device.key`（同用户可读）泄露即等于凭据全泄露。
- **恢复 / 重置**：`archoera-vault destroy <数据目录>`（或设置页「清除所有本地凭据」）会一并删除 vault 文件、`.bak`、`device.key` 与份额/锁定状态；**旧密文不可恢复，需重新登录各平台账号**。数据目录：Linux `~/.local/share/ArchoeraMvsync`，macOS/Windows 见 `resolveDataDir()`。
- **销毁语义（不自毁，实测）**：**任何攻击/失败路径都不删除用户数据**——沙箱被违反（SIGSYS）、被 `SIGKILL`/`SIGSEGV` 打爆、vault/`device.key`/`secret.key` 被篡改或截断、加载器注入被拒、重复 `init-*` 回滚，**都只 fail-closed 拒绝服务**（文件保持原样、复原后即可解锁；崩溃也不产 core）。唯一的数据销毁入口是**显式** `destroy`；应用层非预期退出只写 `crash` 标记并 `exit(86)` 终止主进程，版本异常只删除**二进制副本**。

## 环境变量与信任边界（完整清单）
> 全部影响安全面的 `ARCHOERA_VAULT_*` 变量（SEC-14）。**生产路径不得设置任何变量**（旧版 `ARCHOERA_VAULT_PARENT_OK` 已完全移除，不再由主进程自动注入）。
- `ARCHOERA_VAULT_BIN`（显式指定 vault 二进制路径）：显式信任边界，**跳过默认路径的 PROD marker 校验**（marker 存在性仍校验），SEC-08 清单校验仍适用 —— ❌ 不设置。
- `ARCHOERA_VAULT_BACKEND=file`（文件密钥后端 `secret.key`，0600；`ShareBundle` 容器，测试/CI 的 headless 后端）：**弱化**等级，单文件密钥泄露即凭据全泄露 —— ❌ 不设置。
- `ARCHOERA_VAULT_NO_ABORT=1`（崩溃联动测试豁免，仅写 `vault.marker` 不 `exit(86)`）：测试专用，设置后崩溃不在主进程侧 fail-closed —— ❌ 不设置。
- 已移除：`ARCHOERA_VAULT_SECRET_KEY`（SEC-02，改为 `init-file --key-stdin`，stdin 首行 hex64 不经 argv/env）、`ARCHOERA_VAULT_FINGERPRINT`（v3 设备绑定 / `Fingerprint.cs` / `DeviceEntropy.cs` 已删）、`ARCHOERA_VAULT_PARENT_OK`（F3）、`ARCHOERA_VAULT_INSECURE_FILE_STORE`（SEC-19，测试用生产 `FileStore`）—— ⛔ 均已移除。

## 已知安全边界与缺口（如实声明）
以下为**文档层评审已登记**的边界 / 缺口，**勿视为已防护项**。完整台账（含证据、影响、修复方向、状态与批次）见 [archive/security-review-2026-10-11.md](archive/security-review-2026-10-11.md)：

- **内置 Subsonic 服务端已移除**：相关 Go 服务端、Rust 转码器与本地 `database/user.db` 账号体系不再随应用分发；`secret.key` 仅服务 vault `file` 后端。
- **file 模式与主密钥 env**（SEC-02）：file 为单因子（K 落盘 `secret.key`），选用即显式降级；原 `ARCHOERA_VAULT_SECRET_KEY` **env 注入已移除**，改为 `init-file --key-stdin`——与 [credential-vault-plan §3.8](archive/credential-vault-plan.md)「argv / 环境不携带任何凭据」一致。
- **启动预取明文驻留**（SEC-03，**已收敛**）：`StreamingStore.preloadSecrets()` **不再**逐服务器解密——仅做 vault 惰性初始化与模式探测；凭据由 `loadSecret(id)` 按需单条解密，且**不写回长驻 UI 状态**。残余：Dart `String` 不可 zeroize、不受 mlock 保护，被解密的那一条明文在一次会话内仍会短暂存在于堆中；缓解为主进程 `PR_SET_DUMPABLE=0` + `RLIMIT_CORE=0`（实测该标志下同用户对 vault 的 `ptrace`/`process_vm_readv` 返回 `EPERM`、`/proc/<pid>/{mem,maps,smaps,environ}` 返回 `EACCES`）。
- **PROD marker 定性过高**（SEC-04）：marker 为可伪造字符串，只能防「误用测试构建」，**不能防替换二进制本身**；应用层二进制完整性改由 **key1 签名清单（F5/SEC-08）** 承接。
- **敏感文件读写规则**（SEC-37/38/44/45，`safefile.rs`）：`credentials.vault`、`.bak`、`secret.key`、`device.key`、`sshare.bin`、`vault.lockout` 统一走安全原语——**写**：`<path>.tmp.<pid>`（**进程唯一**）以 `O_CREAT|O_EXCL` 独占创建，已存在的 tmp **仅当是普通文件**才清理重建，符号链接 / FIFO / 设备一律拒绝；`.bak` 原子写；**容量上限在写入前校验**（单条 ≤ 4 MiB−16B、整库 ≤ 16 MiB，否则拒绝且不动磁盘）；**读**：`read_regular_limited` 拒绝符号链接 / FIFO / 目录，且**读之前**按元数据判长度；退避状态读取异常一律视为「无锁定」。残余（如实）：同用户仍可**删除**这些文件（DoS / 退避重置）。
- **并发语义（兼容并发，SEC-46）**：写命令（`set`/`delete`/锚点/`set-kdf`/`init`/`destroy`）以**阻塞式跨进程独占锁**保护「加载 → 改 → 保存」——`flock(LOCK_EX)` / `LockFileEx`，内核事件唤醒（**非轮询**），**崩溃自动释放**，锁范围=单条命令。锁文件 `<dataDir>/vault.lock` 内容为空、**永不删除**（删除会让持锁进程与新进程各锁不同 inode、互斥失效）。握手路径的「取/建锚点」也取一次锁，故外部长期持锁会连带阻塞握手。
- **应用层（Dart）文件访问统一收口**（SEC-47，`app/lib/utils/safe_file.dart`）：**全部**配置/状态文件（`prefs.json`、`scan_dirs.json`、`streaming_servers.json`、`netease_session.json`、`last_session.json`、`daily_shelf.json`、`download_history.json`、封面、`vault.auth` 锚点、`vault.marker` 标记、SEC-08 清单/签名/被校验库、缓存分片）走 `SafeFile` —— **读**要求「必须是普通文件」（`allowSymlink` 默认 true 以兼容软链到 dotfiles 的用户；锚点/签名/标记用 false）+ 长度上限；**写**走「同目录随机唯一临时名 → `rename`」，符号链接**只被替换、不被穿透**。**残余（仅纯 Dart 回退路径）**：`dart:io` 无 `O_NONBLOCK`/`O_NOFOLLOW`，存在极窄 TOCTOU 窗口。**已落地（关闭该残余）**：`app/native/platform` 新增原生 `open(2)` 能力（`APL_CAP_SECURE_FILE`，ABI v4：`apl_file_read` / `apl_file_write_atomic`），能力可用时 `SafeFile` 自动切到原生后端（`SafeFile.backend`）。
- **Windows 内存读取面**（SEC-39，**应用层不可封闭**）：Windows 无「禁同用户读进程内存」的等价物（ACG/CIG/StrictHandle 均不拦 `OpenProcess(PROCESS_VM_READ)` + `ReadProcessMemory`），同用户进程可在会话期读走主密钥（`mlock`/`VirtualLock` 只防换页、不防读）。DPAPI 份额**不带 `pOptionalEntropy`** → 保护只绑定 OS 用户，**同用户任意进程**可解封出主密钥（实测成功）。可信边界应视为**用户账户**而非本应用。**Wine 注意**：Wine 的 `CryptProtectData` 为固定密钥实现，**不能**用于验证「用户绑定」。
- **lockout / auth / marker 同用户可写**（SEC-05 / SEC-06 / SEC-07）：`vault.auth` 可随 vault 一并替换（锚点失效）、`vault.marker` 可伪造（伪造 `crash` 只让下次启动弹可关闭的崩溃警告，**不会**触发 `exit(86)`；伪造 `ok` 可掩盖一次真实崩溃的提示）。**这些文件不构成对同用户攻击者的防线**。退避状态加固：crypto 模式退避状态**内嵌于 `master-share` 份额槽位**；**slots 模式**份额现场派生、不入库，仍回退明文 `vault.lockout`，属已声明残余风险。KDF 参数（SEC-06，**已修复**）：头部与槽位块的 Argon2id `m / t / p` 经 `VaultLimits.ValidateKdf` 校验（`m∈[8192 KiB, 256 MiB] / t∈[1,16] / p∈[1,8]`），越界在派生前快速拒绝，`ReadHeader` 与 `Load` 均覆盖。父进程身份（SEC-07）：血缘校验不读任何 env，但同用户攻击者可在预期路径放置自造二进制再 spawn，**无法与「主程序被替换」区分**。
- **应用层完整性清单的残余**（SEC-08）：key1 签名清单能拦「安装后替换 `native/` 文件」，但**主程序自身未被校验**（进程无法自证），Dart 亦无法拦截原生传递依赖（FFmpeg / 转码器）的 `dlopen`；`ARCHOERA_VAULT_BIN` 显式指定且 dev 无清单时会跳过——这些仍须 OS 代码签名 / 安装包完整性承接。
