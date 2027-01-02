// ArchoeraMvsync
// Copyright (C) 2026 Archoera && BetaStudio2
// SPDX-License-Identifier: AGPL-3.0-or-later

//! 内存护栏：主密钥 / 短时明文缓冲的**防落盘 + 禁转储 + 用后零化**。
//!
//! 三端各自使用 OS 原语：
//!   - Linux/Unix：`mlock`/`munlock` 禁换页；Linux 另加 `madvise(MADV_DONTDUMP)` 禁进 core；
//!   - Windows：`CryptProtectMemory(CRYPTPROTECTMEMORY_SAME_PROCESS)` **按需原地加密**
//!     （理由见下节）；
//!   - 释放：`zeroize` 后解锁（先零化再 munlock，避免解锁后被换出）。
//!
//! **每缓冲独占页**（关键）：「两个小缓冲落在同一页」时，其中一个释放触发
//! `munlock(整页)` 会把另一个仍在使用中的缓冲**一并解锁**（实测：会话中 VmLck 归零）。
//! 故此处按页对齐分配（`align = size = 向上取整到页`），保证任一缓冲的解锁只影响自己。
//!
//! # 为什么 Windows 用按需加密而不是 `VirtualLock`
//!
//! `VirtualLock` 只防一件事——页被写进 `pagefile.sys`——而且受**工作集配额**约束：
//! 非管理员进程经常直接失败（`ERROR_WORKING_SET_QUOTA`），行为是「全有或全无」。
//! 旧实现为了让锁定成功，会先调 `SetProcessWorkingSetSize(GetCurrentProcess(), …)`
//! 抬高工作集下限；而 `VirtualLock` + `SetProcessWorkingSetSize` 这组导入同时出现在
//! 静态导入表里，正好落在「隐藏自身 / 反取证」的启发式画像内（`SetProcessWorkingSetSize`
//! 配 `(-1,-1)` 是恶意软件清空工作集、把痕迹从 RAM 抹掉的经典手法），足以让纯静态
//! ML 检测（VT 上 `Wacpew.C!ml` 一类）给出高分——**这是 Windows 侧被杀软报毒的主因**。
//!
//! `CryptProtectMemory` 是微软文档**明示用于该场景**的原语：
//! 「Encrypting the password prevents others from viewing it when the process is paged
//! out to the swap file」。密钥为**本次开机 + 本进程**作用域，`SAME_PROCESS` 下其它
//! 进程（含同为该用户、甚至 admin 的进程）**无法解密**；进程退出后 pagefile 里残留的
//! 也只是解不开的密文。因此对「离线取盘 / pagefile 抓取」这一真实威胁，它比
//! `VirtualLock` **更可靠**（后者配额不足时静默全失效）。
//!
//! **如实声明残留**（MSDN 原话）：数据在被加密前、以及调用方解密期间**仍是明文**。
//! 所以它把泄露窗口缩到「操作进行中」，而不是消除。Windows 侧的取舍是
//! 「更可靠但有窗口」（加密），而非 Unix 的「成功即窗口为零」（`mlock`）——
//! 两者都不防「同用户/admin 直接读活进程内存」（那是 `docs/vault-security-notes.md`
//! 声明的残余）。
//!
//! **降级策略（如实）**：Unix 的 `mlock` 可能因 `RLIMIT_MEMLOCK` 失败；Windows 的
//! `CryptProtectMemory` 理论上也可能失败。两者失败都只记一次 stderr 告警并降级为
//! 「仅 zeroize」——不 fail-closed 自砖。状态可用 [`LockedBuffer::is_locked`] /
//! [`LockedBuffer::is_encrypted`]（或 `archoera-vault selftest-mem`）查询。

use std::alloc::{alloc_zeroed, dealloc, handle_alloc_error, Layout};
use std::ptr::NonNull;

use zeroize::Zeroize;

/// 进程级一次性提示：护栏降级只在首次告警。
static WARNED: std::sync::atomic::AtomicBool = std::sync::atomic::AtomicBool::new(false);

/// 页大小（Unix `sysconf(_SC_PAGESIZE)`；Windows 固定 4 KiB）。
fn page_size() -> usize {
    #[cfg(unix)]
    {
        let v = unsafe { libc::sysconf(libc::_SC_PAGESIZE) };
        if v > 0 {
            return v as usize;
        }
    }
    4096
}

fn round_up_to_page(n: usize) -> usize {
    let p = page_size();
    n.max(1).div_ceil(p) * p
}

/// Windows 加密粒度（`CRYPTPROTECTMEMORY_BLOCK_SIZE = 16`）：加密区间长度必须是它的整数倍。
///
/// 取整后仍不超过分配长度：分配长度是页的整数倍且 ≥ 逻辑长度，而页本身是 16 的倍数，
/// 故 `cipher_len(len) <= layout.size()` 恒成立。
#[cfg(windows)]
fn cipher_len(n: usize) -> usize {
    n.div_ceil(16) * 16
}

/// 页对齐、已保护的敏感字节缓冲。
///
/// 逻辑长度（[`LockedBuffer::len`]）与分配长度可能不同：分配长度是向上取整到页，
/// 以保证独占页；零化与解锁都作用于整块分配区。
///
/// **访问模型**：明文只能经 [`LockedBuffer::with_plain`] 的闭包短时取得——
/// Windows 下进入闭包前解密、退出后立即重新加密；Unix 下缓冲本就由 `mlock` 钉住，
/// 闭包内直接给出借用。没有长期有效的 `&[u8]` 访问器，避免调用方把明文留在堆上。
pub struct LockedBuffer {
    ptr: NonNull<u8>,
    len: usize,
    layout: Layout,
    /// Unix：`mlock` 是否成功；Windows：恒 false（改由按需加密保护）。
    locked: bool,
    /// Windows：当前内容是否为 `CryptProtectMemory` 密文；Unix：恒 false。
    concealed: bool,
}

impl LockedBuffer {
    /// 分配并清零 [size] 字节（不写入任何敏感内容，故无需加密）。
    pub fn new(size: usize) -> Self {
        let layout =
            Layout::from_size_align(round_up_to_page(size), page_size()).expect("page-aligned layout is valid");
        // SAFETY: layout 由合法 size/align 构造；失败即 abort（与 Vec 分配失败一致）。
        let raw = unsafe { alloc_zeroed(layout) };
        let ptr = NonNull::new(raw).unwrap_or_else(|| handle_alloc_error(layout));
        let locked = lock_region(ptr.as_ptr(), layout.size());
        Self {
            ptr,
            len: size,
            layout,
            locked,
            concealed: false,
        }
    }

    /// 从字节复制构造（源缓冲由调用方自行零化；见 [`LockedBuffer::take`]）。
    pub fn from_bytes(src: &[u8]) -> Self {
        let mut buf = Self::new(src.len());
        // SAFETY: buf 分配长度 ≥ src.len()。
        unsafe { std::ptr::copy_nonoverlapping(src.as_ptr(), buf.ptr.as_ptr(), src.len()) };
        buf.conceal();
        buf
    }

    /// 接管一个 `Vec`：复制进受保护缓冲后**立即零化源缓冲**。
    /// 关键派生路径（`argon2id` / `hkdf` / AES 解密输出）一律经此收口。
    pub fn take(mut src: Vec<u8>) -> Self {
        let buf = Self::from_bytes(&src);
        src.zeroize();
        buf
    }

    /// 把多段字节**直接拼进**受保护缓冲（不产生无保护的中间 `Vec`）。
    ///
    /// 用于 m2a 的 `Argon2id(口令)‖deviceSecret` 这类 HKDF 输入拼接：若先拼成
    /// `Zeroizing<Vec<u8>>` 再传入，中间缓冲既不受 `mlock` 也不受加密保护。
    pub fn concat(parts: &[&[u8]]) -> Self {
        let total = parts.iter().map(|p| p.len()).sum();
        let mut buf = Self::new(total);
        let mut off = 0usize;
        for p in parts {
            // SAFETY: 目标区已分配 total 字节（≥ off + p.len()），源区为有效切片。
            unsafe {
                std::ptr::copy_nonoverlapping(p.as_ptr(), buf.ptr.as_ptr().add(off), p.len());
            }
            off += p.len();
        }
        buf.conceal();
        buf
    }

    /// 是否真的锁进了物理内存（Unix `mlock` 成功；Windows 恒 false）。
    pub fn is_locked(&self) -> bool {
        self.locked
    }

    /// 内容当前是否处于 `CryptProtectMemory` 密文态（Windows；Unix 恒 false）。
    pub fn is_encrypted(&self) -> bool {
        self.concealed
    }

    pub fn len(&self) -> usize {
        self.len
    }

    /// 在闭包内短时取得明文，**退出即重新保护**（Windows 加密回密文态）。
    ///
    /// 返回值不能借自缓冲（闭包签名 `FnOnce(&[u8]) -> R` 且 `R` 不受 `'a` 约束时，
    /// 编译器会拒绝把 `&[u8]` 逸出），确保明文不会以长期借用留在栈上。
    pub fn with_plain<R>(&mut self, f: impl FnOnce(&[u8]) -> R) -> R {
        self.reveal();
        // SAFETY: ptr 指向 len 个已初始化字节， lifetimes 受 &mut self 约束。
        let out = {
            let s = unsafe { std::slice::from_raw_parts(self.ptr.as_ptr(), self.len) };
            f(s)
        };
        self.conceal();
        out
    }

    /// 转为密文态（Windows）；Unix 为空操作。
    fn conceal(&mut self) {
        if self.concealed || self.len == 0 {
            return;
        }
        #[cfg(windows)]
        {
            // SAFETY: ptr 指向至少 cipher_len(len) 字节的可写分配区（见 cipher_len 注释）。
            if platform_conceal(self.ptr.as_ptr(), cipher_len(self.len)) {
                self.concealed = true;
            } else {
                warn_once("[vault] sensitive buffer encrypt failed (CryptProtectMemory): degraded to zeroize only");
            }
        }
    }

    /// 转回明文态（Windows）；Unix 为空操作。
    fn reveal(&mut self) {
        if !self.concealed {
            return;
        }
        #[cfg(windows)]
        {
            // SAFETY: 同上；解密区间必须与加密时一致（同一 cipher_len(len)）。
            if platform_reveal(self.ptr.as_ptr(), cipher_len(self.len)) {
                self.concealed = false;
            } else {
                // 解不开时**保持 concealed**（避免后续 conceal 二次加密）；调用方拿到的是
                // 密文，AEAD 校验会把它变成一次干净的失败，而不是静默给出错误明文。
                warn_once("[vault] sensitive buffer decrypt failed (CryptProtectMemory): this read is unavailable");
            }
        }
    }
}

impl Drop for LockedBuffer {
    fn drop(&mut self) {
        // 先零化整块分配区（含对齐填充），再解锁：解锁后该页可被换出。
        // SAFETY: ptr/layout 为本结构分配所得。
        unsafe {
            let region = std::slice::from_raw_parts_mut(self.ptr.as_ptr(), self.layout.size());
            region.zeroize();
        }
        if self.locked {
            unlock_region(self.ptr.as_ptr(), self.layout.size());
        }
        // SAFETY: 与分配时同一 layout。
        unsafe { dealloc(self.ptr.as_ptr(), self.layout) };
    }
}

impl std::fmt::Debug for LockedBuffer {
    fn fmt(&self, f: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
        // 绝不打印内容。
        write!(
            f,
            "LockedBuffer(len={}, locked={}, encrypted={})",
            self.len, self.locked, self.concealed
        )
    }
}

fn warn_once(msg: &str) {
    use std::sync::atomic::Ordering;
    if !WARNED.swap(true, Ordering::SeqCst) {
        eprintln!("{msg}");
    }
}

// ── Unix（Linux/macOS）：mlock / munlock ───────────────────────────

#[cfg(unix)]
fn lock_region(addr: *mut u8, len: usize) -> bool {
    if len == 0 {
        return false;
    }
    if platform_lock(addr, len) {
        platform_no_dump(addr, len);
        true
    } else {
        warn_once(
            "[vault] memory lock failed (RLIMIT_MEMLOCK limit): degraded to zeroize only; \
             consider raising the lock quota (see docs/vault-security-notes.md)",
        );
        false
    }
}

/// Windows：不再做物理锁定，保护改由按需加密承担（见模块注释），故恒 false 且不告警。
#[cfg(not(unix))]
fn lock_region(_addr: *mut u8, _len: usize) -> bool {
    false
}

#[cfg(unix)]
fn platform_lock(addr: *mut u8, len: usize) -> bool {
    unsafe { libc::mlock(addr as *const libc::c_void, len) == 0 }
}

#[cfg(unix)]
fn unlock_region(addr: *mut u8, len: usize) {
    unsafe {
        libc::munlock(addr as *const libc::c_void, len);
    }
}

/// 非 Unix：没有 `munlock` 语义（`locked` 恒 false，此函数不会被实际调用）。
#[cfg(not(unix))]
fn unlock_region(_addr: *mut u8, _len: usize) {}

/// Linux：`MADV_DONTDUMP` 使该区域不进 core（即使 RLIMIT_CORE 被外部提高）。
#[cfg(target_os = "linux")]
fn platform_no_dump(addr: *mut u8, len: usize) {
    unsafe {
        libc::madvise(addr as *mut libc::c_void, len, libc::MADV_DONTDUMP);
    }
}

/// 非 Linux 的 Unix（macOS 无 MADV_DONTDUMP）：`RLIMIT_CORE=0` 已由 guard 兜底。
#[cfg(all(unix, not(target_os = "linux")))]
fn platform_no_dump(_addr: *mut u8, _len: usize) {}

/// 提升 `RLIMIT_MEMLOCK` 软限至硬限（不越权；硬限由管理员/容器设定）。
#[cfg(unix)]
pub fn raise_lock_quota() {
    unsafe {
        let mut rl = libc::rlimit {
            rlim_cur: 0,
            rlim_max: 0,
        };
        if libc::getrlimit(libc::RLIMIT_MEMLOCK, &mut rl) == 0 && rl.rlim_cur < rl.rlim_max {
            rl.rlim_cur = rl.rlim_max;
            let _ = libc::setrlimit(libc::RLIMIT_MEMLOCK, &rl);
        }
    }
}

/// Windows / 其它平台：无需抬额（Windows 已不使用 `VirtualLock`，也不调
/// `SetProcessWorkingSetSize`——那组导入是杀软启发式的直接来源，见模块注释）。
#[cfg(not(unix))]
pub fn raise_lock_quota() {}

// ── Windows：CryptProtectMemory（原地加密）─────────────────────────

/// 原地加密（`CRYPTPROTECTMEMORY_SAME_PROCESS`）：只有本进程能解回明文。
#[cfg(windows)]
fn platform_conceal(addr: *mut u8, len: usize) -> bool {
    use windows::Win32::Security::Cryptography::{
        CryptProtectMemory, CRYPTPROTECTMEMORY_SAME_PROCESS,
    };
    unsafe {
        CryptProtectMemory(
            addr as *mut core::ffi::c_void,
            len as u32,
            CRYPTPROTECTMEMORY_SAME_PROCESS,
        )
        .is_ok()
    }
}

/// 原地解密（标志必须与加密时一致）。
#[cfg(windows)]
fn platform_reveal(addr: *mut u8, len: usize) -> bool {
    use windows::Win32::Security::Cryptography::{
        CryptUnprotectMemory, CRYPTPROTECTMEMORY_SAME_PROCESS,
    };
    unsafe {
        CryptUnprotectMemory(
            addr as *mut core::ffi::c_void,
            len as u32,
            CRYPTPROTECTMEMORY_SAME_PROCESS,
        )
        .is_ok()
    }
}
