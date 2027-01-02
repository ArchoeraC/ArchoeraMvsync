# Vault 增强加密方案（已落地 / 定稿）
> 状态：**已落地 / 定稿**。结论：**砍掉 v1（OS 钥匙串）/ v3（设备熵）/ v4（文件密钥）的分层**，只保留 **①手动口令模式（m1）** 与 **②增强模式（m2a 双因子 + 恢复码 / m2b 设备单因子）**，另保留 **crypto（默认，OS 存储 / file）** 与 **plain（显式明文，opt-in，最低安全）**；并如实划清"防爆/防替换/防注入"在**无 OS 代码签名、无硬件安全模块**前提下的**可行边界**。
> 关联：[vault-security-notes.md](vault-security-notes.md) · [archive/credential-vault-plan.md](archive/credential-vault-plan.md) · [archive/security-review-2026-10-11.md](archive/security-review-2026-10-11.md)。§8/§9 的部分工程建议（二进制帧 IPC、流式解密、旧 v1–v4 读兼容）**未落地**，已就地标注。

## 0. 结论要点
1. **旧模型的问题**：v1–v4 本质是"常规 AEAD + 自持框架"的自研重写，级别不清、稳定性不足（OS 份额全局覆盖致永久失效、跨存储迁移非原子、设备指纹漂移、headless 不可用）。收敛后两种模式共用同一容器格式与同一条加解密路径。
2. **"防替换 / 防注入"没有银弹**：无 OS 签名 / 无 TPM·SecureEnclave 时**无法阻止同用户运行期替换主程序**；只能 (a) **移除可伪造的信任参数**（F3，移除 `ARCHOERA_VAULT_PARENT_OK`，改由 OS 提供 pid + 可执行文件路径），(b) 用**应用层 key1 签名清单**检测"仅替换 FFI/vault 文件"（F5，`ARCHOERA-NATIVE-MANIFEST.sig1`），(c) 把静态数据保护压到 **OS 之外的离线攻击**（强 KDF + 可选设备因子）。残余如实声明。
3. **防爆**：参数上下限（`VaultLimits` 同时设上限与下限，防降级 / 防 DoS）+ **强度用户可选**（`--kdf-m/--kdf-t/--kdf-p` + `set-kdf` 无数据损失重封装，见 §12）+ 在线退避。**未落地**：Argon2id 按设备自适应校准（默认档仍 `m=64 MiB / t=3 / p=1`）。**离线暴破无法限速**，唯一杠杆是 KDF 成本与口令熵。
4. **效率**：AEAD 用硬件加速的 **AES-256-GCM**（`alg=1`，无 ChaCha20-Poly1305 回退）；单容器最小 header；主进程不缓存口令。**未落地**：大库流式解密 / 增量写——`VaultFile.Load` 整文件读入（上限 16 MiB）。

## 1. 为什么"推翻重来"
| 现有模式 | 级别 | 主要缺陷 |
|---|---|---|
| v1 OS 钥匙串 | 未明确 | 全局命名空间无 per-app/per-dir 隔离 → 任何副本 `init` 覆盖份额 → **永久失效**；headless 不可用 |
| v2 口令 | 高（口令） | 仅单因子；遗忘即全丢 |
| v3 设备绑定 | 中 | 指纹漂移 → NEED_RECOVERY；熵文件与 vault 同目录被窃 → 降级 |
| v4 文件密钥 | 低 | 单文件泄露即全泄露；文件丢失即全丢 |

共同点：**可解性绑定在单一外部/易变状态**，且"安全级别"从未清晰定义。

## 2. 目标（收敛后的模型）
- **两种加密模式**（外加默认 crypto；另有显式明文 `plain` 供 opt-in 降级），级别清晰：
  - **crypto（默认）**：K 存 OS 安全存储 / `file`；单因子，稳定性最高。
  - **M1 口令（Portable）**：自含；跨端/换机复制 + 口令即可解。
  - **M2 增强（Device-bound）**：本机绑定（m2a 口令+设备+恢复码 / m2b 仅设备，后者**本机级·较弱**）；**m2a** 离线窃取仅得密文无法解；**m2b** 仅凭同用户可读的 `device.key` + vault 文件即可离线解出全部明文（单因子）。
  - **plain（显式明文，最低安全）**：不加密、无 KDF/钥匙串，条目直接落盘（0600）。
- **同一容器格式（`'S'`）、同一条 AEAD/条目路径**（减少体积与代码面）。
- **协议加固（去 env 信任已落地；OS peer-cred IPC 未落地）**：不再信任可伪造的 env / argv；父进程身份由 OS 提供。
- **应用层完整性**：key1 签名清单（尽力覆盖"仅替换文件"，不承诺防替换主程序）。

## 3. 密码学选型
| 组件 | 选择 | 理由 |
|---|---|---|
| 口令 KDF | **Argon2id** | 内存硬；参数用户可选（`--kdf-m/--kdf-t/--kdf-p` + `set-kdf`）；**默认档** `m=64 MiB / t=3 / p=1`（未做按设备校准） |
| 条目 AEAD | **AES-256-GCM**（仅此一种） | 有硬件加速最快；header 记录 `alg=1`；**未做 ChaCha20-Poly1305 回退** |
| 设备因子 | HKDF-SHA256(deviceSecret) | 设备密钥高熵，**不**做重 KDF；`deviceSecret` 存本地 `device.key`（0600） |
| header 认证 | HMAC-SHA256(K, header‖entries) | 防篡改/防降级/防"塞入他人 vault"（含 vaultId / 槽位 AD = vaultId‖kind） |
| 传输（IPC） | 会话一次性密钥 + 父进程身份（OS 提供） | 仍 stdio 文本行；OS peer-cred 未落地 |

> **不引入新 AEAD 自研**：只用成熟原语（AES-GCM / ChaCha20-Poly1305 / Argon2id / HKDF / HMAC）。"增强"体现在**密钥管理与协议**，而非自造密码算法。

## 4. 两种模式
### M1 口令模式（Portable，自含）
```
K = Argon2id(password, salt, params)
vault = header{magic,ver,vaultId,kdf,salt,alg} + entries(AEAD_K) + trailer(HMAC_K)
```
- 无任何外部依赖；换机复制文件 + 口令即可解。
- 丢失点：只有口令（强口令提示 + 可选提示语，不存明文）。

### M2 增强模式（Device-bound）
- **两种子模型，二选一（避免多槽膨胀）**：
  - **M2a 双因子（推荐）**：`K` 由「口令+设备」槽封装，`KEK = HKDF(Argon2id(password) ‖ deviceSecret)`。`deviceSecret` = 每安装随机 32B，落本地 `device.key`（0600，**尚未接入 OS 钥匙串**）。离线窃取只拿到 vault 文件 → 缺 deviceSecret **且**缺口令 → 不可解。
    **防丢失**：创建时生成 **高熵 recoveryKey（一次性显示；强提示抄写但可跳过）**，以独立「恢复槽」封装 K——即"双因子 + 恢复钥"共 2 条解锁路径（**不是**多槽膨胀）。跳过即"任一因子丢失 = 只能重建"；彻底不可恢复时走 **设置 → 存储 → 重置**（销毁 vault + `device.key` + `.bak`，重新登录）。**未落地**：设置页常驻提醒与"凭当前口令重新生成恢复码"（**代码中无该命令**）。
  - **M2b 设备单因子（无口令，可选 · 本机级·较弱）**：`KEK = HKDF(deviceSecret)`，仅需 `device.key`，本机免密。安全级别 = 与 `device.key` 存储同档（本地文件被窃即失守；**同用户可读**——读到 `device.key` + vault 即离线解出全部明文，已实测）；**推荐 m1/m2a**，UI **须显式告警「本机级（较弱）」**。
- **级别声明**：M1 = **口令级**；M2a = **口令+本机级**；M2b = **本机级**（无口令，明确弱于 M2a）。

> **为什么不更多槽**：每多一条解锁路径就多一个被攻击面与丢失/覆盖源。M2a 只加 1 条**高熵 recoveryKey** 路径用于防遗忘。

## 5. 协议加固（防注入的可行部分）
**问题（旧协议）**：曾用 `ARCHOERA_VAULT_PARENT_OK`（调用方注入，可伪造）+ stdin/stdout 明文行，任何同用户进程都能自造 env 并 spawn vault。
**改造（落地状态）**：① **IPC 用 OS 创建的双向通道**（socketpair / 匿名管道 / 命名管道）——**未落地**（当前仍 stdio 文本行）；会话密钥由发起方一次性随机，握手绑定（已落地）。② **父进程身份由 OS 校验**（不靠自报 env）——**已落地**（F3）：Linux 读 `/proc/<ppid>/exe` 与预期路径比对（未用 `SO_PEERCRED`）；Windows `NtQueryInformationProcess` + `QueryFullProcessImageNameW`；macOS `proc_pidpath`（未用 `LOCAL_PEERPID`）。③ **移除可伪造的信任参数**：不再接受"父进程白名单"env。④ **握手**：会话一次性 challenge + HMAC，绑定 `vaultId` / 算法（slots 的 AD = `vaultId‖kind`）。
**仍不可防（如实）**：同用户可自建"父→vault"进程对，OS 只保证"它确实是直接父进程"，无法保证"父进程未被篡改"。**这是本地方案的硬上限。**
### 5.1 评估：伪装壳 / 诱饵进程（**不建议** · 未采纳）
属诱饵进程 / 进程镂空 / 反调试反注入一类**恶意软件常见 TTP**：会被 AV/EDR 按行为型启发式查杀、破坏调试器与辅助工具链、不能真正防住同用户攻击者，也与"最小权限、不装服务/驱动"红线冲突。**结论：不采纳。**
### 5.2 建议：OS 进程缓解策略（合法、跨端、用户态即可 · **已落地 · best-effort**）
- **Linux**：`prctl(PR_SET_DUMPABLE,0)`、`PR_SET_NO_NEW_PRIVS`、`RLIMIT_CORE=0`、密钥缓冲 `madvise(MADV_DONTDUMP)`；可选 **seccomp** 阻断 `ptrace` / `process_vm_readv|writev`。
- **Windows**：`SetProcessMitigationPolicy` —— **ACG**（禁动态码）、**CIG**（仅可信镜像）、ExtensionPointDisable、StrictHandle、CFG。
- **macOS**：Hardened Runtime（**需代码签名，当前不可得**）、`PT_DENY_ATTACH`（需 entitlement，已 deprecated）、`setrlimit(RLIMIT_CORE,0)`。
- **边界**：能**实质阻断"向已启动进程注入"**（ACG/CIG/seccomp 生效时）；对"攻击者控制进程启动、直接替换主程序"仍无效。这些是**进程自我保护**，不构成恶意行为。
### 5.3 可选：蜜罐凭据（仅"检测外泄"，不阻止 · **未采纳**）
放诱饵凭据可在日后证明发生过外泄，但**不阻止**攻击、且需要上报通道（隐私取舍），价值有限。
### 5.4 建议增强：Chromium 式「辅助进程沙箱」+ OS 自我防护（**部分落地**）
> **实际落地（F4）**：只做了「**进程自我保护**」——Linux `PR_SET_DUMPABLE=0` / `RLIMIT_CORE=0` / `PR_SET_PDEATHSIG` + **seccomp-BPF denylist**（拒 `ptrace`/`process_vm_readv|writev`/`execve`/`bpf`/内核模块/命名空间/`io_uring` 及 `AF_INET`·`AF_INET6` `socket` → `SECCOMP_RET_KILL_PROCESS`；`AF_UNIX` 放行以兼容 libsecret/D-Bus）；Windows `SetProcessMitigationPolicy`（ACG/CIG/ExtensionPointDisable/StrictHandle/CFG/ImageLoad，best-effort）；macOS 仅 `RLIMIT_CORE=0`。**未落地**：Linux namespace 沙箱、Windows 受限令牌/Low IL/Job Object/AppContainer、macOS seatbelt / Hardened Runtime、"沙箱内无 socket"。下述为当时的设计建议，**勿视为现状**。

模型：vault 仍是**独立最小权限辅助进程**，启动即**自施沙箱与自保护**，只保留"读写自身数据目录 + stdin/stdout IPC"所需能力。**边界**：沙箱保护的是 **vault 辅助进程**；**主程序（需联网 + 读写音乐库）无法沙箱**且合法持有明文，主程序被攻陷时沙箱无法阻止外泄。硬上限不变。
### 5.5 评估：「被毁前先自毁 / 自崩溃」（区分两类，切勿混淆 · ① 已落地 / ② 未采纳）
**① 会话级 fail-closed 自毁**：检出异常/篡改（握手失败、锚点不符、完整性校验失败、异常终止）→ **立即零化内存密钥、终止 vault 进程、拒绝继续服务**（`exit(86)`）。**只销毁"内存中的会话态"，不碰持久数据**。
**② 持久数据自动擦除（强烈不建议）**：会 **DoS 化**（对手控制环境即可触发擦除）、**误报=灾难**（AV/EDR、调试器、崩溃、OOM 都可能被误判）、**靠不住**（能注入的对手同样能禁用该检查）。**结论**：做 ①；不做 ②（除非用户显式 opt-in 且充分知情）。
### 5.6 采纳：程序级「自毁」= 进程终止 + UI 告警，**数据不动**（**已落地**）
- **Windows ACG**：任何动态代码/注入尝试 → **OS 直接终止进程**（`STATUS_DYNAMIC_CODE_BLOCKED`）；**CIG** 阻止加载非可信镜像。
- **Linux seccomp**：触发被禁系统调用 → `SECCOMP_RET_KILL_PROCESS` → **`SIGSYS` 终止进程**。即"突破尝试 = 进程被 OS 杀死"，无需自己判定注入。
- **父进程 fail-closed + UI 告警**：vault 异常终止 / 完整性失败 / 锚点不符 → 主进程 `exit(86)` + `VaultCrashGate` 并弹**安全告警**。
- **零化内存密钥**：终止/异常退出路径 zeroize mlock 缓冲（Rust `memguard`）。
- **数据不动**：持久 vault 文件保持不变；重启后重新解锁即可。**副作用（可接受）**：误报只造成"一次重启 + 告警"。
- **硬上限**：若**主程序**被攻陷，UI 告警与终止都不可靠。**自毁 = 进程死（会话态清零）≠ 数据毁**。
### 5.7 沙箱即传感器：突破沙箱必留下可检测事件（**部分落地**）
沙箱由 **OS 内核强制**，绕过尝试必然触发 OS 可见事件：Linux 被 seccomp 拒绝的 syscall → `SIGSYS`（或配 `SECCOMP_RET_TRAP`/`LOG` 先记录）；Windows **ACG** → `STATUS_DYNAMIC_CODE_BLOCKED`、**CIG** 非可信镜像加载失败（可开 audit 只记录）；主进程按退出信号/码区分并 fail-closed + UI 告警。**边界**：只覆盖**以 vault 为目标的攻击**；攻击者直接攻陷主程序时无需触碰沙箱。"可检测"是**高概率**而非**保证**；传感器只**终止会话 + 告警**，**不擦数据**。
### 5.8 进程联动的含义：vault 死 → 主程序同死 → 告警落在"下次启动"（**已落地**）
`VaultProcess._record` 在 vault **非预期退出**时写标记并 `_abort` → 主程序 `exit(86)`，故**没有实时 UI 告警**，只能是"持久化标记 + **下次启动**的 gate"（`VaultCrashGate` 消费 `vault.marker`）。仍"连坐"的理由：vault 意外死亡时主程序内存中可能仍有**已按需解密的明文**，fail-closed 连坐可**立即回收内存**。代价：可反复触发 DoS，但**不泄露、不破坏数据**；本期维持"连坐"。

## 6. 防替换（可行部分 · **已落地**）
- **应用层 key1 签名清单**：构建期生成 `native/` 全部文件（含 vault 二进制）的 SHA-256 清单，用 key1（ECDSA P-256，离线私钥）签 `.sig1`；运行期用**内嵌公钥**校验签名 + 逐文件哈希，**fail-closed**。
- **vault 二进制**在 spawn 前用该清单校验（取代可伪造的 `ARCHOERA-VAULT-PROD-*` marker 作为主防线；marker 仅保留"防误用测试构建"的原有用途）。
- **硬上限（如实）**：**替换主程序 / 在进程内注入**不可防——验证逻辑本身在可被替换的进程里。无 OS 代码签名 / 无 TPM·SecureEnclave 时，任何"自证"都可被绕过。

> 覆盖说明：发布流水线按 **build → sign → package** 执行——sign 作业（受保护 `release` environment）先对原始 bundle / `.app` / Release 注入签名清单，package 作业再生成 deb/rpm/AppImage/flatpak/pkg.tar.zst/nixos/DMG/zip/Inno `.exe`，因此正式发布包均含已签名清单；无法/未经签名的构建（手动 workflow_dispatch、Nightly）在应用内退化为**哈希仅检**。

## 7. 防爆 / 防丢失
- **参数**：`VaultLimits` 同时设上限与**下限**（`m∈[8192 KiB, 256 MiB]`、`t∈[1,16]`、`p∈[1,8]`），越界/低于下限 → 解密前拒绝（防"替换成弱 KDF 槽"降级，也防解锁前 DoS）。
- **强度用户可选**：`init-m1`/`init-m2a` 可经 `--kdf-m/--kdf-t/--kdf-p` 选档；`set-kdf` 无数据损失重封装口令槽（保持 K 与条目；m2a 另需 `device.key`；crypto/file/m2b 不支持，见 §12）。
- **自适应（未落地）**：**未**做"按设备基准校准 KDF"；默认档为 `m=64 MiB / t=3 / p=1`。
- **在线退避（已落地，含残余）**：crypto 模式退避状态内嵌 `master-share`（删除/伪造明文 `vault.lockout` 不重置）；**slots 模式**（m1/m2a/m2b）份额现场派生、不入库，仍回退明文 `vault.lockout`——已声明残余。**退避只是在线限速、不是抗离线暴破边界**。
- **防丢失（已落地，含未落地项）**：M2a 的 recoveryKey（高熵、独立恢复槽）用于设备因子丢失/换机；原子写 + `.bak` 回滚。**未落地**：设置页常驻提醒、"凭口令重新生成恢复码"（**无该命令**）；不可恢复时经 **设置 → 存储 → 重置**（`destroy` 删除 vault + `.bak` + `device.key` + 份额/锁定状态）重建——重置须覆盖**全部**解锁材料，否则残留。

## 8. 效率 / 体积
- 单容器 + 最小 header；按需解密单条（`loadSecret(id)`）。**未落地**：大库流式解密 / 增量写——`VaultFile.Load` **整文件读入**（上限 16 MiB）。
- AEAD 用 **AES-256-GCM**（`alg=1`）。**未落地**：无 AES 指令时的 **ChaCha20-Poly1305 回退**。
- 解锁密钥在 vault 进程内短时持有于 mlock 缓冲（Rust `memguard`：每缓冲独占页 + drop 时 zeroize/munlock）；主进程不缓存口令。**未落地**：IPC 二进制帧——当前仍为 stdin/stdout **base64 文本行**协议。

## 9. 迁移 / 兼容
- **不保留**旧 v1–v4 的读兼容——`ReadHeader` 对非 `'C'`/`'S'` 版本抛「vault 版本不兼容」，**无迁移路径**；旧 vault 用户只能重置重建（重新登录）。旧明文 `sessionStore`/`session.json` 的一次性迁移仍保留。
- 不再新增 v3/v4 形态（已删除）；crypto（`'C'`）与 slots（`'S'`）为当前唯一两种容器（另有显式明文 `'P'`，opt-in）。

## 10. 决策记录（原"待评审决策"，已定）
- **D1 → 已采纳**：M1 口令 + M2 增强（M2a 双因子 / M2b 本机单因子）+ crypto（默认）；旧 v1–v3 **移除**（**非**读兼容）。
- **D2 → 已采纳**：M2a recoveryKey 一次性输出；跳过即"因子丢失 = 重置"（**未实现**重新生成）。
- **D3 → 已定**：AEAD 单用 **AES-256-GCM**（未做 ChaCha 回退）。
- **D4 → 部分采纳**：**去 env 信任**已落地（F3）；**socketpair + OS peer-cred + 二进制帧 IPC 未落地**（仍 stdio 文本行）。
- **D5 → 已落地**：应用层 key1 签名清单（F5，`ARCHOERA-NATIVE-MANIFEST.sig1`）。
- **D6 → 部分落地**：仅**进程自我保护**（F4）；完整沙箱（namespace / AppContainer / seatbelt）**未落地**，见 §5.4。

## 11. 实施路线（已执行状态）
1. **F1 收敛格式与模式**：容器统一为 crypto `'C'` / slots `'S'`（m1 / m2a / m2b），并新增显式明文 `'P'`（plain，opt-in）；最小 header + trailer MAC（plain 无 MAC）；旧模式**移除**（非读兼容）。
2. **F2 解锁/恢复**：口令槽 + 设备槽 + 高熵恢复槽；KDF 参数上下限；原子写 + `.bak`。（"重新生成恢复码"未实现。）
3. **F3 进程协议加固（部分）**：去 `ARCHOERA_VAULT_PARENT_OK` env 信任（OS 提供 pid + exe 路径）；socketpair/OS peer-cred 与二进制帧 IPC 未落地。
4. **F4 沙箱 + 自保护（部分）**：Linux（`DUMPABLE=0`/`RLIMIT_CORE=0`/`PDEATHSIG` + seccomp-BPF denylist）、Windows（`SetProcessMitigationPolicy`）、macOS（仅 `RLIMIT_CORE=0`）；namespaces / Job Object / seatbelt 未落地。
5. **F5 应用层完整性**：key1 签名清单（native/vault），spawn 前校验 vault；release 作业注入签名。
6. **F6 迁移与回归（调整）**：旧 v1–v4 **不迁移**（重置）；`test.sh` 覆盖新模式全链路 / 篡改 / 退避。
> **底线声明**：本方案能**显著**改善"离线窃取、弱口令暴破、单点丢失、部分文件替换"；**不能**在没有 OS 代码签名或硬件安全模块时防住"同用户运行期注入/替换主程序"。**当前取向**：OS 代码签名（macOS 公证 / Windows Authenticode）**不推进**，应用层以 **key1 签名清单**为真实性机制（F5），上述硬上限作为**已声明残余**保留。

## 12. 对抗测试发现（2026-10，本地实测）
对 `archoera-vault-test` 子进程做了 16 项攻击，**防御成立 14 项、发现 2 个缺口**。
**成立**：伪造 `ARCHOERA_VAULT_PARENT_OK` 无效；dev 布局放行（已声明）；`PR_SET_DUMPABLE=0` 下 `/proc/<pid>/mem`、`gcore`、`gdb -p` 全部被拒；seccomp 生效且拒绝 `AF_INET` socket（放行 `AF_UNIX`）；握手前不能注入 `get`；旧 `'P'` 格式拒绝；m2a 仅凭 `device.key` 解不开（口令仍必需）；单次错误口令 ~407ms（Argon2id 64MiB/t=3）。
**缺口 1 · slots 退避可被同用户重置（C2）**：slots 模式无份额槽 → 退避落明文 `<dataDir>/vault.lockout`，**删除即清零**。任何软件态退避在"能删状态的同用户攻击者"面前都不可强制（离线暴破本就无法限速）。**真正杠杆是 KDF 成本 + 口令/恢复码熵**。
**缺口 2 · m2b 为单因子（H2）**：m2b 仅设备槽，**读到 `device.key`（0600，同用户可读）即离线解出全部明文**（已实测）。属 m2b 定义使然。
**缺口 3/4（已修）**：Rust 移植缺 `mlock`/zeroize 覆盖（SEC-35/36）→ `memguard.rs`（每缓冲独占页）+ 全路径 `Zeroizing`/`LockedBuffer`；`.tmp`/`.bak` 符号链接穿透与 FIFO 挂死（SEC-37/38）→ `safefile.rs` 统一安全落盘。
**已定决策**：
- **(a) m2b 保留但明确标弱**：**保留为受支持的弱选项**（**不移除**入口）；UI 须明确标注「本机级（较弱）」，**推荐 `m1` / `m2a`**，高价值凭据不用 m2b。**(b) 退避缺口按低影响残障接受**：**离线暴破不走 vault 进程**，`vault.lockout` 只约束**在线 / 交互**路径；不做"加密退避"（会误伤正常客户端）；抗暴破依赖 **KDF 成本 + 口令 / 恢复码熵**。
- **(c) KDF 强度改为用户可选**：`init-m1` / `init-m2a` 支持 `--kdf-m/--kdf-t/--kdf-p`；`set-kdf` **无数据损失重封装**口令槽（保持 K 与全部条目，仅重封装口令槽并重算尾部 HMAC；m2a 另需 `device.key`；crypto/file/m2b 不支持）；应用暴露 **低 / 中 / 高** 三档预设（`32 MiB/t=3` · `64 MiB/t=3` · `256 MiB/t=4`）。
**其余固有边界（已声明，非缺陷）**：dev 布局不 pin 父进程路径（保 `flutter run`）；同用户可读 `device.key`/vault 文件；替换主程序/同用户运行期注入主程序超出本地防线。

## 13. 非常规路径与修补（摘要）
- 加载器注入（`LD_*` / `DYLD_*`）：曾经成立，已修复 —— 净化子进程环境 + 拒绝非空注入变量；Linux 改静态单文件，`ld.so` 不参与。
- 环境变量 / `/proc` 读取：已被进程硬化拒绝 —— `PR_SET_DUMPABLE=0`（Linux）；口令不经 env 传递。
- 伪造 vault 二进制：曾经成立，已修复 —— release 忽略覆盖路径 + 签名清单 + 父进程身份校验；伪造"主程序"满足父进程 pin：本地防线已知上限，属"替换主程序"残余，依赖 OS 签名/信任根。
- 静态链接：已落地（Rust 静态单文件，三端统一），消除 `ld.so` 参与。

> 具体复现步骤不在公开文档展开；漏洞报告请按 [SECURITY.md](../SECURITY.md) 走私密渠道。

## 14. 多端"需真机验证"清单（本地仅交叉编译 / 单测）
**三端现均为 Rust 版**（`app/core/vault-rs`）：`test.sh` + `testdata/` 黄金夹具（冻结的容器格式锚点）在 Linux/Wine 两侧读回一致；macOS / Windows 目标已双架构/双工具链构建。`test-windows.sh` 在 Wine 上跑**真实 Windows 产物**（msvc-wine + LLVM `lld-link`；须经 `wine cmd /c` 启动）；`cross-macos.sh` 用 macOS SDK + `ld64.lld` 交叉构建双架构并 `lipo` 合包，**仅编译期**。
**已由 Wine 实测**：DPAPI 读写 `<dataDir>/sshare.bin` 与免密握手；父进程路径绑定（预期放行 / 非预期拒绝 / 大小写不敏感）；`crt-static` exe 在无 MSVC 运行时的启动；会话超时（握手 10s、空闲 30s 自退、`set` 负载 30s）；各模式 init/serve/destroy、退避锁定、KDF 重键、畸形与超长输入、并发多会话；双向跨 OS 互通。
**本轮红队复验后已修补**（SEC-35/36/37/38，证据见 [security-review §8.5](archive/security-review-2026-10-11.md)）：内存护栏（`memguard.rs`：Linux `mlock` + `MADV_DONTDUMP`、**Windows `CryptProtectMemory`（按需原地加密，非 `VirtualLock`）**、每缓冲独占页、drop 时 zeroize + 解锁）；zeroize 覆盖（`get`/`set` 明文、响应串、会话主密钥收口 `LockedBuffer`/`Zeroizing`，stdout/stdin 改原始句柄）；安全落盘（`safefile.rs`：写 `O_CREAT|O_EXCL` 独占 tmp + `.bak` 原子写，读 `read_regular_limited` 拒绝符号链接/FIFO/目录 + 长度上限）；容量上限写入侧前置校验（SEC-43：单条 ≤ 4 MiB−16 B、整库 ≤ 16 MiB）；App 层文件访问收口（SEC-47，`lib/utils/safe_file.dart`）；并发语义（SEC-46：`flock`/`LockFileEx` 阻塞式跨进程独占锁，锁文件 `vault.lock` 永不删除）。
**沙箱覆盖与完整性**（SEC-41）：硬化已提到 `main` 入口——**所有命令**（含 `init-*`/`set-kdf`/`destroy`/`status`）都装载 `mlock` 配额 / `RLIMIT_CORE=0` / `PR_SET_DUMPABLE=0` / seccomp / Windows 缓解；`selftest-seccomp list` 对 denylist **逐条**实际调用验证（实测 33/33 被 `SIGSYS` 终止）；「打爆沙箱」实测**不会自毁数据**，唯一销毁入口是显式 `destroy`。
**仍不可在应用层封闭**：Windows 无「禁同用户读进程内存」等价物（`mlock` 防换页不防读），且 DPAPI 份额无 `pOptionalEntropy` → 同用户任意进程可解封主密钥并直解 vault（SEC-39）；Wine 的 DPAPI 为固定密钥实现，**不能**用于验证用户绑定，须真机复验。
**仍待真机**：
- **macOS**：`proc_pidpath` 在 Apple Silicon 的运行期解析；Keychain（`kSecClassGenericPassword` / `SecItem*`）读写与作用域 account；universal 双架构在 `.app` 单一 `native/` 目录下的端到端打包与加载；`DYLD_INSERT_LIBRARIES` 拒绝与 `RLIMIT_CORE=0`。
- **Windows**：`SetProcessMitigationPolicy` 运行期的生效 / 降级（Wine 下无法观测）；真机上的 DPAPI 用户绑定语义。**Linux aarch64**：seccomp denylist 与 `/proc/<ppid>/exe` 校验（x86_64 已测）；静态二进制（musl / crt-static）在不同发行版上的加载。
- **三端**：加载器注入拒绝（Linux 已测；macOS `DYLD_INSERT_LIBRARIES` 待真机）；`ARCHOERA_VAULT_BIN` 在 release 被忽略（需打包后验证）。
