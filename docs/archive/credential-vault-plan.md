# 凭据保险库规划（归档）

> 状态：**已实施**（vault-1～vault-4 + 口令模式，2026-08-12 完成；2026-10 重构为 crypto/slots 双模式）。
> 实现迁移（2026-10-12）：vault 由 **C# NativeAOT 迁移为 Rust**（`app/core/vault-rs`，三端）；
> `app/core/vault/`（C#）**已删除**，字节/协议兼容改由 `app/core/vault-rs/testdata/` 的**冻结黄金夹具**锚定
> （活体 oracle `cross_parity.sh` 一并删除）。下文「C# NativeAOT」为当时设计与状态记录。
> 定位：把本地凭据（流媒体密码、网易/酷狗 session）从「明文落盘 + 进程存活期明文」改造为
> **静态加密存储 + 按需流式解密 + 运行时内存保护 + 一键销毁**。缺口台账见 `security-review-2026-10-11.md`，
> 现行声明以 `vault-security-notes.md` / `vault-enhanced-scheme.md` 为准。

## 0. 模式沿革（先读这段）

旧 **v1（OS 2-of-2 拆分）/ v2（口令）/ v3（设备密封·多封装）** 三档与 v4-file 分层**已全部移除**——
`DeviceEntropy`/`Fingerprint` 删除，命令 `init`/`init-password`/`init-device`/`switch-mode`/`upgrade-device`/
`rebind`/`clear-device-seal`/`set-recovery-password`/`clear-recovery-password` 全部移除，
`ARCHOERA_VAULT_PARENT_OK`/`_FINGERPRINT`/`_SECRET_KEY`/`_INSECURE_FILE_STORE` 一并移除；旧 vault 文件报
「vault 版本不兼容」，**无迁移**（用户重置重建）。2-of-2 份额拆分（`K_vault ⊕ S`）同时废弃，
`key_vault` 字段改为 32B 零占位。

现行两种容器（version 字段 = 模式字母）：

- **crypto（默认，`'C'`）**：主密钥 K 整体存 OS 安全存储（DPAPI / Keychain / libsecret）或 `file` 后端
  （`secret.key` 0600）；vault 文件不含密钥材料；**单因子**；OS store 键按数据目录作用域。
- **slots（`'S'`）**：头部槽位表封装 K，条目以 K 加密，尾部 `HMAC-SHA256(K, header‖entries)`
  （verify-before-decrypt）。三种因子模式：**m1** 口令 · **m2a** 口令 + 本地 `device.key` + 一次性恢复码 ·
  **m2b** 仅 `device.key`（免密，本机级·较弱，推荐 m1/m2a）。槽位是 **OR 语义**（多解锁路径而非 AND），
  但 m2a 内部口令与 deviceSecret 是 **AND**，恢复槽为 OR 兜底。

本轮同时落地 **F3** 父进程身份校验（移除 env 豁免）、**F4** 进程自我保护、**F5** key1 签名的原生完整性
清单（应用层信任根，取代 OS 代码签名承诺）。

## 1. 安全边界（方案前提）

1. **明文最终必进内存**：请求头、签名、FFI 传参都要明文，流式解密只能缩短驻留与减少副本；加密防「静态
   泄露」不防「运行期读内存」（后者由 OS 隔离承担）；**密钥绝不硬编码**，须来自 OS 安全存储或口令派生。
2. **开源约束（Kerckhoffs）**：安全不得依赖算法保密——签名盐混淆、握手「协议保密」都不是支柱；OS 安全
   存储仍是纵深关键一层（拦得住静态磁盘泄露/备份/取证/其他用户）；本地防线逐层叠加：OS 安全存储、
   Argon2id 口令、解锁失败退避、凭据短时效 + 平台吊销、系统账户边界。
3. **信任根边界**：全部防线建立在「主进程可信」上。**OS 代码签名不推进**（成本与步骤不可得），应用层
   信任根 = **key1 签名清单**（`ARCHOERA-NATIVE-MANIFEST.sig1`，内嵌公钥先验签再比对摘要，vault spawn 前
   校验）；分发渠道靠包管理器签名 / 外层 `.sig1`。**残余硬上限**：替换主程序或同用户运行期注入不可防
   （验证逻辑在被替换的进程里）。详见 `supply-chain.md` §2。

## 2. 存储布局与槽位封装

`dataDir/` 下：`credentials.vault`（密文 + 模式头/槽位表/尾部 HMAC）、`credentials.vault.bak`（原子写保留，
Destroy 一并删）、`device.key`（slots m2a/m2b 设备因子，0600）、`secret.key`（仅 file 后端）。容器布局：
`'C'` = `magic "AVLT" | 'C' | reserved | key_vault(32B 零占位) | backend 指纹 | 条目表`；`'S'` = `magic
"AVLT" | 'S' | vaultId | createdAt | alg | 槽位表 | 条目表 | trailer(HMAC)`。每条凭据独立 nonce/salt，
支持单条更新/删除（重写 + 原子写 + `.bak`）。统一承载流媒体服务器密码、本地 Subsonic 账号
（`uid=subsonic:<username>`，服务端经 `archoera_subsonic_set_credentials` 注入内存表，`user.db` 只留空串
占位）、网易/酷狗 session。

**槽位封装**：加密时随机 K，每槽以其 KEK 做 AES-256-GCM 封装（`ad = vaultId‖kind`）——kind=1 口令
（Argon2id）、kind=2 设备（HKDF(deviceSecret)）、kind=3 恢复（HKDF(recoveryCodeBytes)）、kind=4 口令+设备
（HKDF(Argon2id(口令)‖deviceSecret)）。约束：**KEK 熵源必须锚定在攻击者拿不到的地方**（口令记忆 /
`device.key` / 一次性恢复码），不能只是本机随机生成后保存；vault 文件不含 deviceSecret，故仅窃取 vault
不足解密。KDF 参数设上下限（`m∈[8192 KiB, 256 MiB]`、`t∈[1,16]`、`p∈[1,8]`）：低于下限防「弱 KDF 槽」
降级、高于上限防解锁前 DoS；默认 `64 MiB/t=3/p=1`，应用暴露低/中/高预设 `32/3`·`64/3`·`256/4`；
`set-kdf` 以当前口令**保持 K 与全部条目不变**只重封装口令槽。

## 3. 主密钥模式对比

| 模式 | 机制 | 体验 | 安全 |
|---|---|---|---|
| crypto（默认） | K 存 OS 安全存储 / `file` 后端 | 用户无感，随系统账户解锁 | 单因子；钥匙串被攻破或 `secret.key` 泄露即全泄露；`file` 为显式降级（headless/Docker） |
| m1 口令 | KEK = Argon2id(口令) | 解锁时输口令 | 自包含无 keyring 依赖；口令弱则全破；遗忘即重置 |
| m2a 口令+设备+恢复 | KEK = HKDF(Argon2id(口令)‖deviceSecret)，恢复码解锁恢复槽 | 本机免密；换机用恢复码 | 双因子 + 兜底（最强） |
| m2b 设备 | KEK = HKDF(deviceSecret) | 本机完全免密 | 单因子；级别 = `device.key` 存储强度，读到它 + vault 即离线全解（实测） |

Linux 无 Secret Service 时可选 `file` 后端（headless）或 slots（自包含）。

## 4. 按需解密、销毁与迁移

登录成功即写 vault；下载/请求前按 `platform_id` 解密**单条**返回 Dart，立即注入 FFI
（`setKugouSession`/`setNeteaseCookie`）后引用置空；Rust 侧缓冲用后 `zeroize`。Dart 侧只注入那一行持有明文、
不进状态对象、不落日志。**已收敛（SEC-03）**：`preloadSecrets()` 不再批量解密，`loadSecret(id)` 按需单条且
不写回长驻 UI 状态；`save()` 对未知凭据跳过、绝不写空覆盖。**残余**：Dart `String` 不可 zeroize，
单条明文一次会话内短暂驻留堆（架构性）。

- 全量销毁：删 vault + `.bak` + `device.key` + 清进程内凭据 + 调平台登出 + 清份额/锁定状态；单条登出则重写
  vault 去该条。销毁后旧密文不可恢复（明文从未落盘）。
- 首启检测旧明文 sessionStore：一次性加密迁移后**彻底删除明文**（含备份路径）；迁移失败（keyring 不可用）
  → 保留明文并显著警示，不静默降级。**旧 vault 模式不迁移**，报「版本不兼容」由用户重置。

## 5. 运行时内存保护与崩溃联动

体系：mlock/VirtualLock 禁 swap、`MADV_DONTDUMP` + release 禁 core、禁调试读取、密钥不落用户内存。
落地：主密钥用**独占页** `LockedBuffer`（防相邻缓冲 munlock 误解除；销毁时 zeroize + munlock）；Rust 下载器
明文缓冲同样保护；release 启动设限制、**debug 构建豁免**（否则断点调试失效）。边界：把「意外/静态途径
拷贝」门槛提升到需 root/内核模块/物理访问；同用户 root 与内核攻击不在范围内。

**崩溃联动（fail-closed）**：vault 为按需会话进程，会话结束由主进程 `waitpid` 校验退出状态。**非预期退出**
（信号终止 / 空闲超时未退 / 会话中途消失且无正常 shutdown）→ 主进程立即 `abort()`（内存随系统回收，
配合 `RLIMIT_CORE=0` 无 dump）并写 crash 标记；**正常退出**写 clear 标记、不联动。下次启动读标记，非预期则
显著警告并可直接跳转重置。前提：必须与 core/DUMPABLE 限制配套（连带崩溃是最后一层而非替代）；仅
「非预期退出」触发。权衡：凭据模块异常会中断播放，属安全优先的接受项。

## 6. 按需启动与握手

- **不常驻**：spawn 会话进程 → 握手 → 执行 → 自退；空闲超时兜底自退；进程不存在即无攻击面；握手完成前
  不加载/不解密任何凭据。
- **拒绝独立启动**：父进程身份由 **OS** 提供（Linux `/proc/<ppid>/exe`、macOS `proc_pidpath`、Windows
  `QueryFullProcessImageNameW`）与「由 vault 位置推导的预期主程序路径」比对（dev/测试布局放行）；Linux 加
  `PR_SET_PDEATHSIG`；仅经匿名管道收发命令，argv/环境不携带凭据与握手材料。
- **握手**：主进程给会话密钥 H + challenge C（m1/m2a 另带口令/恢复码），vault 应答 `HMAC-SHA256(H, C)` + 构建
  marker；双因子 = 进程身份 + 主密钥持有；密钥一次性防重放；字段数 crypto/m2b 3、m1/m2a 4、m2a 恢复 5 个。
- **定位（勿高估）**：血缘校验防「无主进程上下文的误用与自动化」，**不防同用户**（可在预期路径放自造
  二进制）；marker 只是可自报字符串指纹（无签名/认证），**仅防测试构建误用**，二进制完整性由 key1 清单承接。
- **进程自我保护（F4，best-effort）**：Linux `PR_SET_PDEATHSIG` + `RLIMIT_CORE=0` + `PR_SET_DUMPABLE=0` +
  seccomp-BPF denylist（拒 ptrace/进程内存/execve/bpf/内核模块/命名空间/`io_uring` 与 `AF_INET(6)` socket，
  `AF_UNIX` 放行以兼容 libsecret/D-Bus）；Windows `SetProcessMitigationPolicy`（ACG/CIG 等）；macOS 仅
  `RLIMIT_CORE=0`。全部 fail-open、绝不删用户数据；`main` 所有命令入口先硬化（不止 `serve`）。通信全链路
  事件驱动无轮询：阻塞读、带 timeout 的单次 `poll/select` 自退、EOF + `waitpid` 感知退出。

## 7. 落地状态

全部已落地：vault 核心（两种容器、AES-256-GCM、四种密钥承载、尾部 HMAC、销毁、`memguard.rs`、`safefile.rs`、
容量上限前置校验）、Dart 注入/登录/清除（写穿缓存 + `loadSecret` 按需、不落明文状态、接 `destroy`）、Rust
`memsec.rs`、旧明文一次性迁移覆写删除、`VaultCrashGate` 启动告警跳转重置、模式收敛（crypto/slots、KDF 上下限、
`init-crypto`/`init-file`/`init-m1`/`init-m2a`/`init-m2b`，移除旧命令与设备指纹）、应用层信任根 F5（构建期清单 +
key1 签名 + 运行期验签，打包态 fail-closed）、解锁失败退避（指数 1s→5min；crypto 内嵌 `master-share`，
slots 回退明文 `vault.lockout`＝残余）。

## 8. 风险与验证（结论）

已缓解/已接受：Linux 无 keyring → `file` 或 slots；遗忘口令 → 恢复码或销毁重建；解密开销可忽略（AES-GCM
微秒级，Argon2id 仅解锁一次）；mlock 受 `RLIMIT_MEMLOCK` 限制 → 启动提额或只锁关键小区域；爆破 → 退避 +
Argon2id + 短时效凭据；恶意 vault 文件 → `VaultLimits`（文件 ≤16 MiB / 条目 ≤10 万 / 单条 ≤4 MiB）快速拒绝；
恶意 KDF 参数 → 上下限解析阶段拒绝（SEC-06）。

验证结论：磁盘无明文（全盘 grep）；真实凭据端到端（网易 VIP FLAC / 酷狗 flac24bit 解锁、匿名对照被拒）；
销毁后不可恢复；三平台 keyring 真机验证（2026-10-14 补 Linux libsecret + KDE 实跑，无桌面钥匙串自动跳过，
headless 用生产 `FileStore`）；崩溃联动（SIGKILL 会话 → crash 标记契约；`kill -SEGV` 不适用，NativeAOT
接管 SIGSEGV 会挂起）；按需启动（独立运行/错误握手/锚点不一致均被拒，密钥一次性）；Argon2id RFC 9106 §5.3
四组向量自检通过。**攻击面演练（2026-08-13）**：随机字节/截断库、篡改 1 字节、条目数 2³¹、单条 2GB、
1GB 稀疏库、uid 路径遍历（`../../tmp/pwned`）、非法 UTF-8 uid —— 均被拒绝或无害；由此修复
`VaultFile.Load` 无上限导致的加载型 DoS（1GB 稀疏库曾膨胀为 ~1677 万条目 / ~1.5 GB 内存）。
