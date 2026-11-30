// ArchoeraMvsync Audio Framework
// Copyright (C) 2026 Archoera && BetaStudio2
// SPDX-License-Identifier: AGPL-3.0-or-later
// EraSync — ArchoeraMvsync 自研音频内核

//! 常驻内核 runtime：Master 停机/懒就绪协调 + 同质 worker 池（docs/archive/engine-master-pool-design.md §9 ②）
//!
//! 范围（用户定 2026-09-09：先完整修好内部、测试层可测，不接生产线）：
//!   - `init(cfg)`：bootstrap 同步建 Master 事件线程；`min_workers>0` 同时建对应个
//!     同质 worker（播放档 eager），`min_workers=0` 为懒就绪（§3 启动预算：首个任务由
//!     **Master 事件线程** spawn——§3.1 能力 A：线程创建执行者 = Master async）；
//!   - worker：阻塞在自身 cv 等任务（完成即领），**不自建、不自杀**；
//!   - **弹性扩容（§5.5 骨架）**：backlog 压 worker 时 Master 补建至 `max_workers`（cap），
//!     低负载不扩；worker 状态注册表（tables.WorkerTable）接入：开工 busy/完工 idle 单写自格，
//!     Master/测试 `summarize` 读状态；
//!   - Master：等待「需要补 worker」/「停机」信号；停机时置 worker_shutdown + broadcast，
//!     驱动 worker 收尾；生命周期所有者 = Master；
//!   - `shutdown()`：请求 → join Master → join 全部可 join worker（先排空队列）。
//!
//! 原语（§3 Zig 0.16）：`std.Io` 的 Mutex/Condition *Uncancelable 变体（无取消点）；
//! io 暂取 `Io.Threaded.global_single_threaded`（futex 进程内安全）。每线程独立 Io 由
//! 使用方经 `decoder.openWithIo` 传入（Reader.io 已参数化，io.zig `openPathWith`）。
//! 任务切换只在完全空闲边界（§2.1 run-to-completion）。
//!
//! §5.5 目标容量调节器（完整化）：`desired = min(running + ceil(backlog/load_factor) + spare,
//! max_workers)`；排空回落 = `max(min_workers, min(并发达峰, max_workers))` + 滞后死区
//! `keep_watermark` + 收步长 `shrink_step`；`grow_step` 限每事件扩建；`idle_timeout_ns>0`
//! 时空闲 elastic 超时降容（retiring + 锁外 join 复用槽）。**默认常量复刻既有 F1 纯事件
//! 行为**（load_factor=1 / spare=0 / 步长=0 / 死区=0 / idle=0），新能力按需显式开启。
//!
//! §5.2 层2 停滞兜底（`cfg.stall_timeout_ns > 0` 才启用，默认关 = 行为与纯事件版完全一致）：
//!   - worker 开工写 `started_ns[id]`（单调 ns），完工清零；
//!   - Master 空闲改为带超时 wait（`master_event` + `waitTimeout`，§5.1「零轮询」），超时到点
//!     做停滞扫描：busy 且开工超时的 worker → 判停滞 → **detach 线程句柄**（停机跳过其 join，
//!     绝不 join 卡死线程）+ 复位其 reg/started/inflight + `stall_count` 计数；卡死（永不返）
//!     的槽持续退役（遗留 OS 线程数 = detach 数，单次可接受并文档化）。
//!   - 被放弃 worker 若任务自返（如 stop 标志任务）：走 workerMain 停滞分支，只销毁自取节点、
//!     置 exited 即退，**不再写任何共享簿记**（Master 已代为收尾）；`shutdown` 对停滞 worker
//!     有界等待其退出，真卡死（永不返）不阻塞、留给宿主 `kernel_shutdown_force` 兜底。
//! F3（槽位容量恢复，2026-09-09）：停滞线程若随后自返（置 `exited[id]`），Master 在超时
//! 兜底 tick（`respawnRetired`）与 `appendWorker` 复用扫描中把该槽**重新拉起**：新线程覆写
//! 已 detach 句柄（**绝不 join**）、复位 reg/stalled/exited/started_ns，池恢复满编；真正卡死
//! （永不退出）的槽仍退役。公开 `busyCount()` 记账在役（reg busy）worker 数。
//! F1（hybrid 纯事件回落，2026-09-09）：worker 完工把 `inflight` 减到 0（排空）后向 Master
//! 发回收事件（唯一回收触发，正确性不依赖定时器）。Master `maybeReclaim` 只在此刻评估：
//! 目标容量 `target = max(min_workers, min(本波并发达峰, max_workers))`——**并发达峰**而非
//! 队列深度（波次真实需要的并行度；微小任务风暴即使排起长队，同时 busy 的 worker 峰值也低
//! → 排空后回落；真需要 N 路并行才保留 N）。盈余（服役数 > target）→ 对**最老空闲的**
//! worker 置 `retire[id]` 并广播唤醒；worker 在空闲边界执行 Master 命令：二次确认队列仍空
//! 后置 `retiring`/`exited` 即退（不自杀）。**防 churn**：被 retire 标记的 worker 若因新队列
//! 转忙则自清 retire（重新有用），Master 只在下个排空事件重估；退役只在排空（无任务在途）
//! 后发起 → 波次中途绝无退出→再扩容抖动。退役槽复用：`retire && exited` 锁外 join 后覆写
//! 句柄（绝不持锁 join）；`stalled && exited` 已 detach 绝不 join。`active`（原子）记账
//! 「可服役」worker 数（非 `workers.items.len`——该表从不收缩，含退役/停滞槽），submit 增长
//! 与回收判断都按它读一致容量；stall_timeout_ns==0 且无退役场景时行为与既往字节一致。

const std = @import("std");
const Thread = std.Thread;
const Io = std.Io;
const tables = @import("tables.zig");
const era_log = @import("log.zig");
const runtime_support = @import("runtime_support.zig");
const reclaimBudget = runtime_support.reclaimBudget;
const node_pool_cap = runtime_support.node_pool_cap;
const waitEventTimeout = runtime_support.waitEventTimeout;
const ioSleep = runtime_support.ioSleep;

/// runtime 配置
pub const Cfg = struct {
    /// 引导期同步建的 worker 数（>0 = eager；0 = 懒就绪，首任务由 Master spawn）
    min_workers: u16 = 1,
    /// worker 数量上限（定容；§5.4 cap，registry 表容量按此预分配）
    max_workers: u16 = 64,
    /// 每 worker 栈大小（显式设——m4a Debug 曾有约 60MB 栈帧史，勿信默认值）
    stack_size: usize = 16 * 1024 * 1024,
    /// 停滞判定阈值（§5.2 层2）：busy worker 开工超过该时长未完工 → 判停滞并 detach。
    /// 0 = 关闭（默认）：Master 保持纯事件 Condition 等待、零定时器，行为与既往完全一致。
    stall_timeout_ns: u64 = 0,

    // ---- §5.5 目标容量调节器常量（默认与既有 F1 纯事件行为逐字节兼容）----
    /// 排队任务 → 弹性需求折算：每 `load_factor` 个积压需要 1 个 worker（0/1 = 一对一）
    load_factor: u16 = 1,
    /// 预留安全垫（§5.3；空闲 elastic 保留数，提前建供应领先需求）。0 = 不留
    spare: u16 = 0,
    /// 建步长：每事件（submit 补建轮）至多新建数；0 = 不限（既有一次性补建）
    grow_step: u16 = 0,
    /// 收步长：每事件至多标 retire 数；0 = 不限（既有整波回落）
    shrink_step: u16 = 0,
    /// 滞后死区上水位：`serving > target + keep_watermark` 才回收，防「建一个收一个」抖振。
    /// 0 = 无死区（既有行为）
    keep_watermark: u16 = 0,
    /// 空闲回收降容（§5.1 next_check / §5.5 兜底）：>0 时 Master 带超时唤醒，
    /// 空闲 elastic worker 闲置超过该时长且在役数 > min_workers → 标 retiring 收尾。
    /// 0 = 关闭（默认）：纯事件、零定时器，回收仍由排空事件触发（既有行为）。
    idle_timeout_ns: u64 = 0,
};

/// 任务（phase ② 通用可执行体；Task/句柄层见 kernel/task.zig，测试与批任务用）
pub const Job = struct {
    run: *const fn (ctx: *anyopaque) void,
    ctx: *anyopaque,
};

/// AS6：内核池可观测聚合快照（`stats()` 单次只读返回；字段语义见该函数）。
pub const Stats = struct {
    active: usize = 0,
    running: usize = 0,
    idle: usize = 0,
    pinned: usize = 0,
    inflight: usize = 0,
    stall_count: usize = 0,
    spawn_count: usize = 0,
    spawn_failed_count: usize = 0,
};

const Node = struct {
    job: Job,
    next: ?*Node = null,
};

pub const Runtime = struct {
    allocator: std.mem.Allocator,
    io: Io,
    cfg: Cfg,

    // ---- 任务队列（worker 自取；完成即领）----
    mutex: Io.Mutex = .init,
    queue_head: ?*Node = null,
    queue_tail: ?*Node = null,
    jobs_avail: Io.Condition = .init,
    /// 在途任务计数（submit +1，worker 跑完 -1；waitIdle 用）
    inflight: usize = 0,
    idle_cv: Io.Condition = .init,
    /// 任务节点自由表（P3 实例内存池）：worker 完工把节点归还而非销毁，submit 优先复用，
    /// 消除「每任务一次 malloc/free」——128 并发流式播放/批量 tag 每 chunk 一次的抖动。
    /// 容量有界 `node_pool_cap`，超出销毁。**与任务队列同一 mutex 保护**（acquire/release
    /// 均在已持锁的 submit / worker 收尾临界区内），不引入新的同步原语。
    free_nodes: ?*Node = null,
    free_count: usize = 0,

    // ---- Master 协调 ----
    master_mutex: Io.Mutex = .init,
    master_cv: Io.Condition = .init,
    shutdown_requested: std.atomic.Value(bool) = std.atomic.Value(bool).init(false),
    /// 请 Master 补建 worker（submit 在积压 > 现 worker 数时置位）
    need_worker: bool = false,
    /// 请 Master 评估回收（worker 完工把 inflight 减到 0 = 排空事件时置位；唯一回收触发）。
    /// 与 need_worker 同受 master_mutex 保护、由 Master 消费清零。
    need_reclaim: bool = false,
    /// Master 驱动 worker 退出（置位后 worker 收尾返回）
    worker_shutdown: std.atomic.Value(bool) = std.atomic.Value(bool).init(false),

    workers: std.ArrayList(Thread) = .empty,
    master: ?Thread = null,

    /// worker 状态注册表（§5：每 worker 一格、单写者；Master 只读聚合）。
    /// 容量 = cfg.max_workers，init 定容预分配（§5.4 no-alloc）。
    reg: tables.WorkerTable = .{ .entries = &.{} },

    // ---- §5.2 层2 停滞兜底簿记（容量 = cfg.max_workers，init 定容）----
    /// 每 worker 开工时刻（单调 ns；0 = 空闲/未开工）。worker 自写（持锁），Master 扫描读。
    started_ns: []std.atomic.Value(u64) = &.{},
    /// 已被判停滞并 detach 的槽。停机跳过其 join（已 detach 绝不 join）；旧线程自退
    /// （exited）后该槽可复用（F3：Master respawnInto 复位本标志并覆写句柄）。卡死
    /// （永不退出）槽持续退役，遗留 OS 线程数 = detach 数。
    /// 写：Master（scanStalled / respawnInto，均持 mutex）；读：worker（持 mutex）/
    /// shutdown（join 后）/ busyCount（持 mutex）。
    stalled: []bool = &.{},
    /// worker 自退标记：停滞 worker 返回前置位（最后一条触碰 runtime 的操作）；
    /// `shutdown` 据此有界等待停滞 worker 退出，避免 deinit 后其返回路径碰已释放内存。
    /// F3：Master 据此确认旧线程已离开后方可复用该槽（置位后该槽 reg/stalled 才能复位）。
    exited: []std.atomic.Value(bool) = &.{},
    // ---- F1 hybrid 回收簿记（容量 = cfg.max_workers，init 定容）----
    /// 退役标记：Master 在排空事件后对「盈余空闲」worker 置位，worker 在空闲边界执行
    /// （队列仍空则置 exiting 退出；期间来了任务则转忙并**自清**本标记——防 churn）。
    /// 写：Master（maybeReclaim）/ worker（转忙自清 / 退出清），均持 mutex；
    /// 读：worker（持 mutex 空闲谓词）/ appendWorker 复用扫描 / shutdown join 前判 ex/stall。
    /// 槽复用（`retire && exited`，正常退役）或停滞复用（`respawnInto`）时复位。
    retire: []bool = &.{},
    // ---- AS2 长流池化：worker 亲和 pinned 1:1（§6.3；默认关，会话显式 startPinned）----
    /// 会话 pinned 槽：true = 该 worker 专属于一个长流会话，只接该会话步骤（pinned_job）、
    /// 不进全局队列、不参与回收（class=pinned）。会话关闭 releasePinned 复位回 elastic。
    /// 写：Master 路径（acquire/submit/release，均持 mutex）；读：worker（持 mutex）。
    pinned: []bool = &.{},
    /// pinned 槽的待执行步骤（单槽；会话步骤**串行 await**，故无需队列）。null = 无。
    pinned_job: []?Job = &.{},
    /// 可服役（在役）worker 计数：线程活着且未停滞/未 exited（含已标 retire 但尚未退出的
    /// worker——它们仍是真实容量，新队列来了会留下服役）。退役 -1（worker 实际退出）、
    /// 复用/新建 +1（Master）；停滞 detach -1、停滞槽 respawn +1。submit 增长与 maybeReclaim
    /// 都按它判断容量（`workers.items.len` 从不收缩，含退役/停滞槽，不能用）。
    active: std.atomic.Value(usize) = std.atomic.Value(usize).init(0),
    /// 当前并发在跑任务数（worker 开工 +1 / 完工 -1；== 服役中 busy worker 数，run-to-completion）。
    /// 与 `inflight`（排队+在途）互补；全在 mutex 内维护。停滞 abandon 也 -1。
    running: usize = 0,
    /// 本波并发达峰：worker 开工时 `running > busy_peak` 则更新；排空后 maybeReclaim 读后清零
    /// （新波次开始）。target 的容量依据（用户定 2026-09-09：峰值=实际并发度，非队列深度）。
    busy_peak: usize = 0,
    /// 停滞放弃计数（测试/可观测）。
    stall_count: std.atomic.Value(usize) = std.atomic.Value(usize).init(0),
    /// spawn/respawn 失败计数（测试/可观测；真失败（OOM/线程配额/cap）才允许出现，且不得风暴）。
    spawn_failed_count: std.atomic.Value(usize) = std.atomic.Value(usize).init(0),
    /// 累计成功创建的 worker 线程数（append 新格 + 复用槽 respawn）。压测里若远超「首波
    /// 扩容 + 复用」的量级 → churn（波波重建）复现，据此断言有界。
    spawn_count: std.atomic.Value(usize) = std.atomic.Value(usize).init(0),
    /// Master 带超时兜底唤醒 latch（§5.1：`waitTimeout` + set/reset）。仅
    /// `stall_timeout_ns>0` 时被等待；只有 Master 线程 wait/reset。
    master_event: Io.Event = .unset,
    /// AS2：pinned worker 专属条件变量。`submitPinned` signal 它、`releasePinned`
    /// broadcast 它，pinnedLoop 等它——避免唤醒共享 `jobs_avail` 上的 elastic 等待者
    /// （唤醒丢失：signal 只叫醒一名等待者，可能不是目标 pinned worker）。
    pinned_cv: Io.Condition = .init,

    /// 引导阶段（bootstrap）：建 Master；`cfg.min_workers>0` 时同步建同质 worker。
    pub fn init(allocator: std.mem.Allocator, cfg: Cfg) !*Runtime {
        if (cfg.min_workers > cfg.max_workers) return error.InvalidCfg; // 接线不匹配提前拒
        const self = try allocator.create(Runtime);
        self.* = .{
            .allocator = allocator,
            .io = Io.Threaded.global_single_threaded.io(),
            .cfg = cfg,
        };
        self.workers = std.ArrayList(Thread).empty;
        errdefer {
            // 引导失败：驱动已建 worker 退出并 join（不自建不自杀的收尾）
            self.worker_shutdown.store(true, .release);
            self.ioLockedBroadcastWorkers();
            for (self.workers.items) |w| w.join();
            self.workers.deinit(allocator);
            self.reg.deinit(allocator);
            allocator.free(self.started_ns);
            allocator.free(self.stalled);
            allocator.free(self.exited);
            allocator.free(self.retire);
            allocator.free(self.pinned);
            allocator.free(self.pinned_job);
            if (self.master) |m| m.join();
            allocator.destroy(self);
        }
        self.reg = try tables.WorkerTable.init(allocator, cfg.max_workers);
        self.started_ns = try allocator.alloc(std.atomic.Value(u64), cfg.max_workers);
        @memset(self.started_ns, std.atomic.Value(u64).init(0));
        self.stalled = try allocator.alloc(bool, cfg.max_workers);
        @memset(self.stalled, false);
        self.exited = try allocator.alloc(std.atomic.Value(bool), cfg.max_workers);
        @memset(self.exited, std.atomic.Value(bool).init(false));
        self.retire = try allocator.alloc(bool, cfg.max_workers);
        @memset(self.retire, false);
        self.pinned = try allocator.alloc(bool, cfg.max_workers);
        @memset(self.pinned, false);
        self.pinned_job = try allocator.alloc(?Job, cfg.max_workers);
        @memset(self.pinned_job, null);
        // A1：worker 句柄表**定容预分配**——运行期只用 appendAssumeCapacity，
        // 绝不 realloc；`workers.items.ptr` 恒定，并发读者不会读到被释放的旧缓冲。
        try self.workers.ensureTotalCapacity(allocator, cfg.max_workers);

        // Master 先建（此后线程生命周期归它）
        self.master = try Thread.spawn(.{
            .allocator = allocator,
            .stack_size = cfg.stack_size,
        }, masterMain, .{self});

        if (cfg.min_workers > 0) {
            var i: usize = 0;
            while (i < cfg.min_workers) : (i += 1) {
                try self.appendWorker();
            }
        }
        return self;
    }

    /// 由 Master 事件线程执行的 worker 创建（§3.1：spawn 执行者 = Master async）。
    /// F1/F3 统一复用扫描，两类退役槽都能重新拉起（扫描在 mutex 下完成——stalled/retire 为
    /// 普通内存、与 worker 写互斥）：
    ///   - `stalled[id] && exited[id]`：旧线程已 **detach**（停滞）→ **绝不 join**，直接以新
    ///     线程句柄覆写（`respawnInto`）；
    ///   - `retire[id] && exited[id]`（正常退役）：旧线程已返回（exited 保证已离开 workerMain）
    ///     → **锁外 join** 后覆写（绝不持锁 join——死锁根因）；
    /// 无复用槽且未达 cap 才追加新格；满 cap 且无复用槽返回 `error.NoCapacity`（Master 静默
    /// 跳过——任务由服役 worker 自取消化，不是可上报的 spawn 失败）。
    /// 内部 API（仅为 `runtime_tests.zig` 外移用例而公开）：非测试代码勿调用。
    pub fn appendWorker(self: *Runtime) !void {
        var reuse_id: ?usize = null;
        var must_join = false;
        var new_id: ?usize = null;
        var old_handle: ?Thread = null;
        self.mutex.lockUncancelable(self.io);
        const n = self.workers.items.len;
        for (self.workers.items, 0..) |_, id| {
            if (self.stalled[id] and self.exited[id].load(.acquire)) {
                reuse_id = id; // 停滞复用：detach 句柄，绝不 join
                must_join = false;
                break;
            }
        }
        if (reuse_id == null) {
            for (self.workers.items, 0..) |_, id| {
                if (self.retire[id] and self.exited[id].load(.acquire)) {
                    reuse_id = id; // 正常退役复用：须锁外 join
                    must_join = true;
                    break;
                }
            }
        }
        if (reuse_id) |id| {
            if (must_join) old_handle = self.workers.items[id]; // 锁内取句柄，锁外 join
        } else {
            if (n >= self.cfg.max_workers) {
                self.mutex.unlock(self.io);
                return error.NoCapacity;
            }
            new_id = n; // 预留槽位号；句柄待 spawn 后在锁内发布（len 亦在锁内增）
        }
        self.mutex.unlock(self.io);

        if (reuse_id) |id| {
            if (old_handle) |o| o.join(); // 锁外 join（旧线程已返回，立即返回）
            try self.respawnInto(id);
            return;
        }
        const id = new_id.?;
        // 线程创建在锁外（归 Master 独占）；句柄发布 `items[id]`/len 在锁内，
        // 避免与并发读者（acquirePinned/stats）在 items 上发生数据竞争。
        const w = try Thread.spawn(.{
            .allocator = self.allocator,
            .stack_size = self.cfg.stack_size,
        }, workerMain, .{ self, id });
        self.mutex.lockUncancelable(self.io);
        self.workers.appendAssumeCapacity(w); // 容量已预留 → 不变指针、不 realloc
        self.mutex.unlock(self.io);
        _ = self.active.fetchAdd(1, .monotonic); // 新增在役 worker
        _ = self.spawn_count.fetchAdd(1, .monotonic);
    }

    /// F1/F3：把已退役/停滞槽（旧线程已 exited 确认离开）重新拉起为服役 worker。旧线程
    /// 已不再触碰共享簿记：停滞槽句柄早已 detach（**绝不 join**），正常退役槽由 appendWorker
    /// 在锁外 join 后才进入本函数——本函数只以新线程句柄覆写 `workers.items[id]`。
    /// 先持 mutex 复位槽簿记（reg/retire/stalled/exited/started），后 spawn（新 worker 进场即
    /// 读写自身槽格，须见复位态）；spawn 失败回滚为仍退役/停滞，留待下轮 tick/扩容重试。
    fn respawnInto(self: *Runtime, id: usize) !void {
        self.mutex.lockUncancelable(self.io);
        const was_stalled = self.stalled[id]; // 失败回滚按原退役类型还原（停滞/正常退役）
        const was_retire = self.retire[id];
        self.reg.entries[id] = .{}; // 复位为默认 idle（reclaimable / elastic）
        self.started_ns[id].store(0, .monotonic);
        self.exited[id].store(false, .release);
        self.stalled[id] = false;
        self.retire[id] = false;
        self.pinned[id] = false; // 复用槽必定非 pinned（pinned 槽不退役，除非会话已释放）
        self.pinned_job[id] = null;
        self.mutex.unlock(self.io);
        errdefer {
            self.mutex.lockUncancelable(self.io);
            self.stalled[id] = was_stalled; // 回滚为原退役态（复用失败不虚增容量）
            self.retire[id] = was_retire;
            self.exited[id].store(true, .release);
            self.mutex.unlock(self.io);
        }
        const w = try Thread.spawn(.{
            .allocator = self.allocator,
            .stack_size = self.cfg.stack_size,
        }, workerMain, .{ self, id });
        self.mutex.lockUncancelable(self.io);
        self.workers.items[id] = w; // 锁内发布新句柄（防与并发读者竞争 items）
        self.mutex.unlock(self.io);
        _ = self.active.fetchAdd(1, .monotonic); // 槽复活为在役 worker
        _ = self.spawn_count.fetchAdd(1, .monotonic);
    }

    /// F3：Master 超时兜底 tick 里逐槽恢复——停滞且旧线程已 exited 的槽重新拉起
    /// （自返任务释放后池可恢复满编；无停滞/无退出槽为空操作）。每 tick 至多恢复一个，
    /// 低频不引发 spawn 风暴；调用者须在 `stall_timeout_ns>0` 路径内。
    /// 内部 API（仅为 `runtime_tests.zig` 外移用例而公开）：非测试代码勿调用。
    pub fn respawnRetired(self: *Runtime) void {
        if (self.cfg.stall_timeout_ns == 0) return;
        const n = self.workers.items.len;
        for (0..n) |id| {
            if (self.stalled[id] and self.exited[id].load(.acquire)) {
                self.respawnInto(id) catch {
                    _ = self.spawn_failed_count.fetchAdd(1, .monotonic);
                    era_log.emit(2, "kernel:runtime", "worker respawn failed (OOM/线程配额/cap)", .{});
                };
                return; // 低频逐个恢复
            }
        }
    }

    /// 是否还存在可复用退役槽（停滞已自退 / 正常退役已退出）。**调用方须已持 mutex**——
    /// stalled/retire 为普通内存、仅 mutex 下写读（本函数读 exited 原子）。未到 cap 时追加
    /// 新格即可；已满 cap 时只有复用槽存在才可能补 worker，据此避免「满 cap 还反复请求
    /// spawn → spawn-failed 风暴」（症状 A）。
    fn hasReusableSlotLocked(self: *const Runtime) bool {
        for (self.workers.items, 0..) |_, id| {
            if (self.exited[id].load(.acquire) and (self.stalled[id] or self.retire[id])) {
                return true;
            }
        }
        return false;
    }

    /// 还有没有补 worker 的空间（cap 未满或有可复用退役槽）。读 `workers.items.len`
    /// 须与追加同锁（appendWorker 在锁内改 len）——锁序 master_mutex → mutex，
    /// 与既有「满 cap 才持 mutex 精确扫描」一致，无反转。
    fn canSpawn(self: *Runtime) bool {
        self.mutex.lockUncancelable(self.io);
        defer self.mutex.unlock(self.io);
        if (self.workers.items.len < self.cfg.max_workers) return true;
        return self.hasReusableSlotLocked();
    }

    /// 当前已创建的 worker 槽数（≤ max_workers）。持锁读——`workers.items.len` 由
    /// Master 在锁内追加，直接读属竞态；供测试/遥测使用。
    pub fn workerCount(self: *Runtime) usize {
        self.mutex.lockUncancelable(self.io);
        defer self.mutex.unlock(self.io);
        return self.workers.items.len;
    }

    /// 遥测：某槽是否被标停滞（持锁读；`stalled` 为普通内存，锁外读属数据竞争）。
    pub fn slotStalled(self: *Runtime, id: usize) bool {
        self.mutex.lockUncancelable(self.io);
        defer self.mutex.unlock(self.io);
        return id < self.stalled.len and self.stalled[id];
    }

    /// 遥测：首个「正在跑任务」的服役槽（reg==busy，且未停滞/未自退）；无则 null。
    /// 测试用：定位承载长转任务的槽——**不得假设引导槽 id0 一定拿到首个任务**：
    /// 为撑满池而提交的后续任务会让 Master 补建新 worker，新 worker 同样从队头自领，
    /// 谁先被 OS 调度到并不确定（CI 高负载下即会换槽）。
    pub fn firstBusySlot(self: *Runtime) ?usize {
        self.mutex.lockUncancelable(self.io);
        defer self.mutex.unlock(self.io);
        for (self.reg.entries[0..self.workers.items.len], 0..) |*e, id| {
            if (self.stalled[id]) continue;
            if (self.exited[id].load(.acquire)) continue;
            if (e.state == tables.WState.busy) return id;
        }
        return null;
    }

    /// 遥测：某槽是否被标退役（持锁读；`retire` 为普通内存，锁外读属数据竞争）。
    pub fn slotRetire(self: *Runtime, id: usize) bool {
        self.mutex.lockUncancelable(self.io);
        defer self.mutex.unlock(self.io);
        return id < self.retire.len and self.retire[id];
    }

    /// 取一个任务节点（P3 池化；调用方须持 mutex）：优先复用自由表，空则分配。
    fn acquireNodeLocked(self: *Runtime) !*Node {
        if (self.free_nodes) |n| {
            self.free_nodes = n.next;
            self.free_count -= 1;
            return n;
        }
        return self.allocator.create(Node);
    }

    /// 归还任务节点（P3 池化；调用方须持 mutex）：容量内入自由表复用，超出销毁。
    fn releaseNodeLocked(self: *Runtime, n: *Node) void {
        if (self.free_count < node_pool_cap) {
            n.next = self.free_nodes;
            self.free_nodes = n;
            self.free_count += 1;
        } else {
            self.allocator.destroy(n);
        }
    }

    /// 提交任务（非阻塞；OOM 返回 false）。worker 被唤醒自取（完成即领，§5.1）。
    /// 停机后调用 → false（防停机后入队→无 worker→悬挂 inflight 的接线不匹配）。
    pub fn submit(self: *Runtime, job: Job) bool {
        if (self.shutdown_requested.load(.acquire)) return false;
        self.mutex.lockUncancelable(self.io);
        // 二次检查（停机竞态窗口内到达也拒绝）
        if (self.shutdown_requested.load(.acquire)) {
            self.mutex.unlock(self.io);
            return false;
        }
        // 节点取自池（同临界区，见 free_nodes 注释）；分配失败须在改队列前回滚。
        const node = self.acquireNodeLocked() catch {
            self.mutex.unlock(self.io);
            return false;
        };
        node.* = .{ .job = job };
        const tail = self.queue_tail;
        if (tail) |t| {
            t.next = node;
        } else {
            self.queue_head = node;
        }
        self.queue_tail = node;
        // 新波次边界：上一波已排空（inflight==0）后的首个 submit 重开一「波」——并发达峰
        // 重新起算。否则两波紧邻（排空→回收尚未跑、新任务已入队）会合并成一个峰、永不回落。
        if (self.inflight == 0) self.busy_peak = 0;
        self.inflight += 1;
        const queued_est = self.inflight; // 排队+在途 ≈ backlog 压力
        self.mutex.unlock(self.io);

        // 扩容提示（F1：容量按 `active` 可服役数，不是从不收缩的 workers.items.len）：
        // 积压 > 可服役数 且还有可建容量（未达 cap 或存在可复用退役槽）→ 请 Master 补建。
        // 热路径优化：先用纯原子读判「是否可能积压」（单流常态 queued_est ≤ active → 免锁
        // master_mutex）；确有积压才取锁查容量，避免每次 submit 都付一次 master_mutex。
        const maybe_grow = !self.shutdown_requested.load(.acquire) and
            queued_est > self.active.load(.acquire);
        if (maybe_grow) {
            self.master_mutex.lockUncancelable(self.io);
            const grow = !self.shutdown_requested.load(.acquire) and
                queued_est > self.active.load(.acquire) and
                self.canSpawn();
            if (grow) self.need_worker = true;
            self.master_mutex.unlock(self.io);
            if (grow) {
                Io.Condition.broadcast(&self.master_cv, self.io);
                // timed 兜底模式（stall_timeout_ns>0）：Master 睡在 master_event 上而非 cv
                Io.Event.set(&self.master_event, self.io);
            }
        }

        Io.Condition.signal(&self.jobs_avail, self.io);
        return true;
    }

    /// 阻塞直到在途任务全部完成（进程内等待形态；wait_event 推模式接线时取代）。
    /// worker 对 ctx/reg 的写先于其 `inflight -= 1`（持锁），本函数经同锁 acquire 读。
    pub fn waitIdle(self: *Runtime) void {
        self.mutex.lockUncancelable(self.io);
        while (self.inflight > 0) {
            Io.Condition.waitUncancelable(&self.idle_cv, self.io, &self.mutex);
        }
        self.mutex.unlock(self.io);
    }

    /// F3 in-use 记账：服役中 worker 数（reg 状态 == busy，且槽未停滞/未自退）。
    /// 停滞（detach 退役）与已退出（exited）槽不计；未启用的定容后缀格恒 idle 亦不计。
    /// 与在途**运行中**任务数一致（排队任务不算）。持 mutex 读——reg/stalled 的写都在
    /// 该锁下（respawnInto/scanStalled/workerMain），exited 为原子。
    pub fn busyCount(self: *Runtime) usize {
        self.mutex.lockUncancelable(self.io);
        var n: usize = 0;
        for (self.reg.entries, 0..) |*e, id| {
            if (self.stalled[id]) continue;
            if (self.exited[id].load(.acquire)) continue;
            if (e.state == tables.WState.busy) n += 1;
        }
        self.mutex.unlock(self.io);
        return n;
    }

    /// AS6：内核池可观测聚合（只读快照；单次续锁保证队列派生字段一致）。
    ///   - `active`：可服役 worker 数（原子）；
    ///   - `running` / `inflight`：当前在跑 / 排队+在途（mutex 保护）；
    ///   - `idle`：在役且 reg==idle 的 worker 数（不含停滞/已退出槽）；
    ///   - `pinned`：当前 pinned 槽数；
    ///   - `stall_count` / `spawn_count` / `spawn_failed_count`：累计计数（原子）。
    pub fn stats(self: *Runtime) Stats {
        self.mutex.lockUncancelable(self.io);
        defer self.mutex.unlock(self.io);
        var idle: usize = 0;
        var pin: usize = 0;
        for (self.reg.entries, 0..) |*e, id| {
            if (id >= self.workers.items.len) break; // 未启用后缀格不计
            if (self.stalled[id]) continue;
            if (self.exited[id].load(.acquire)) continue;
            if (self.pinned[id]) pin += 1;
            if (e.state == tables.WState.idle) idle += 1;
        }
        return .{
            .active = self.active.load(.monotonic),
            .running = self.running,
            .idle = idle,
            .pinned = pin,
            .inflight = self.inflight,
            .stall_count = self.stall_count.load(.monotonic),
            .spawn_count = self.spawn_count.load(.monotonic),
            .spawn_failed_count = self.spawn_failed_count.load(.monotonic),
        };
    }

    // ---- AS2 长流池化：worker 亲和 pinned 1:1（§6.3）----

    /// 为一个长流会话预留一个空闲 worker（1 流 : 1 pinned worker）。成功返回 worker id；
    /// 无空闲/全 pinned 返回 null（调用方回退全局队列）。持 mutex 判定并置位，使该 worker
    /// 之后的空闲谓词只等本会话步骤、进全局队列分支被跳过（与「自领」在同一临界区消解）。
    /// pinned 槽 class=pinned：不参与 §5.5 回收候选、不被 elastic 伸缩挤兑。
    pub fn acquirePinned(self: *Runtime) ?usize {
        self.mutex.lockUncancelable(self.io);
        defer self.mutex.unlock(self.io);
        if (self.shutdown_requested.load(.acquire)) return null;
        for (self.workers.items, 0..) |_, id| {
            if (self.pinned[id]) continue;
            if (self.stalled[id]) continue;
            if (self.exited[id].load(.acquire)) continue;
            if (self.retire[id]) continue;
            const e = &self.reg.entries[id];
            if (e.state != .idle) continue; // 只取完全空闲 worker（run-to-completion 边界）
            self.pinned[id] = true;
            e.class = .pinned;
            e.waiting = true; // pinned 会话的合法消费等待（§5.2 停滞判定排除）
            self.pinned_job[id] = null;
            // 唤醒可能正睡在共享 jobs_avail 上的该 worker，使其转向 pinnedLoop
            // （否则首个 submitPinned 的 pinned_cv 唤醒会落空）。
            Io.Condition.broadcast(&self.jobs_avail, self.io);
            return id;
        }
        return null;
    }

    /// 把会话步骤下发到 pinned worker（单槽；步骤串行 await，无队列）。返回 false =
    /// 该槽已不可用（已退役/停机/非 pinned），调用方回退全局队列或报错。
    pub fn submitPinned(self: *Runtime, id: usize, job: Job) bool {
        if (id >= self.pinned_job.len) return false;
        self.mutex.lockUncancelable(self.io);
        defer self.mutex.unlock(self.io);
        if (!self.pinned[id]) return false;
        if (self.stalled[id] or self.exited[id].load(.acquire) or self.retire[id]) return false;
        if (self.shutdown_requested.load(.acquire)) return false;
        if (self.pinned_job[id] != null) return false; // 单槽：上一步未取走（调用方须串行）
        // 与 submit 同一波次/在途记账：pinned 步骤也计入 inflight（waitIdle/排空回收依赖）。
        if (self.inflight == 0) self.busy_peak = 0;
        self.inflight += 1;
        self.pinned_job[id] = job;
        self.reg.entries[id].waiting = false; // 有活干：不再处于消费等待
        Io.Condition.signal(&self.pinned_cv, self.io); // 只唤醒 pinned worker
        return true;
    }

    /// 会话关闭：释放 pinned 槽（回 elastic 空闲，可被全局队列/回收复用）。
    pub fn releasePinned(self: *Runtime, id: usize) void {
        if (id >= self.pinned_job.len) return;
        self.mutex.lockUncancelable(self.io);
        self.pinned[id] = false;
        self.pinned_job[id] = null;
        if (!self.stalled[id] and !self.exited[id].load(.acquire)) {
            self.reg.entries[id].class = .elastic;
            self.reg.entries[id].waiting = false;
        }
        self.mutex.unlock(self.io);
        Io.Condition.broadcast(&self.pinned_cv, self.io); // 唤醒该 worker 回全局队列
    }

    /// 停机：请求 → join Master → join 全部可 join worker。
    /// 停机期可阻塞 join（事件线程已无服务对象；§3.1 能力 A）。已提交任务先排空完成。
    /// §5.2 层2：停滞（已 detach）worker 跳过 join——绝不 join 卡死线程；先有界等待其自退
    /// （stop 标志任务会很快返回并置 exited），真卡死（永不返回）不阻塞、留给宿主
    /// `kernel_shutdown_force` / 进程退出兜底（文档化遗留 OS 线程）。
    pub fn shutdown(self: *Runtime) void {
        if (self.master == null) return;
        self.master_mutex.lockUncancelable(self.io);
        self.shutdown_requested.store(true, .release);
        self.master_mutex.unlock(self.io);
        Io.Condition.broadcast(&self.master_cv, self.io);
        Io.Event.set(&self.master_event, self.io); // timed 兜底模式下唤醒睡在 event 上的 Master
        if (self.master) |m| {
            m.join();
            self.master = null;
        }
        self.waitStalledExits();
        for (self.workers.items, 0..) |w, id| {
            if (self.stalled[id]) continue; // 已 detach：绝不 join
            w.join();
        }
        self.workers.deinit(self.allocator);
        self.workers = .empty; // ArrayList.deinit 不清 items.len，显式复位
    }

    /// 释放 runtime 本体（须在 shutdown 之后）
    pub fn deinit(self: *Runtime) void {
        std.debug.assert(self.master == null);
        std.debug.assert(self.workers.items.len == 0);
        // P3：释放自由表全部驻留节点（须在 shutdown 排空、无并发 submit/release 后）
        while (self.free_nodes) |n| {
            self.free_nodes = n.next;
            self.allocator.destroy(n);
        }
        self.free_count = 0;
        self.reg.deinit(self.allocator);
        self.allocator.free(self.started_ns);
        self.allocator.free(self.stalled);
        self.allocator.free(self.exited);
        self.allocator.free(self.retire);
        self.allocator.free(self.pinned);
        self.allocator.free(self.pinned_job);
        self.allocator.destroy(self);
    }

    // ---- Master / worker 线程函数 ----

    fn masterMain(self: *Runtime) void {
        while (true) {
            // —— 等待「补 worker」/「评估回收」/停机；`stall_timeout_ns>0` 时退居带超时
            // wait（§5.1/§5.2 层2）：超时到点做停滞扫描；否则保持纯事件、零定时器——
            var stall_tick = false;
            self.master_mutex.lockUncancelable(self.io);
            while (!self.shutdown_requested.load(.acquire) and !self.need_worker and !self.need_reclaim) {
                if (!self.hasTimedTick()) {
                    Io.Condition.waitUncancelable(&self.master_cv, self.io, &self.master_mutex);
                } else {
                    // 带超时兜底：不得持 master_mutex 睡 Event → 先放锁再 wait
                    self.master_mutex.unlock(self.io);
                    const woke = waitEventTimeout(&self.master_event, self.io, self.scanPeriodNs());
                    self.master_mutex.lockUncancelable(self.io);
                    if (woke) {
                        Io.Event.reset(&self.master_event); // 消费 latch（仅 Master wait/reset）
                        continue; // 真实事件（submit 扩容 / 排空回收 / 停机）→ 重查标志
                    }
                    stall_tick = true; // 纯超时到点（或罕见虚假唤醒）→ 本轮做停滞扫描
                    break;
                }
            }
            const shutting_down = self.shutdown_requested.load(.acquire);
            var do_grow = false;
            var do_reclaim = false;
            if (!shutting_down and !stall_tick) {
                do_grow = self.need_worker; // 消费 grow / reclaim 请求（两者可同时置位）
                self.need_worker = false;
                do_reclaim = self.need_reclaim;
                self.need_reclaim = false;
            }
            self.master_mutex.unlock(self.io);

            if (shutting_down) break; // 停机优先

            if (stall_tick) {
                // 无待办工作且超时到点：§5.2 层2 停滞兜底扫描（低频，非周期热扫）。
                // 注意：此路径不清 need_worker/need_reclaim——竞态 submit/排空可能刚置位
                //（其 Event.set 在超时判定后才落），留到下一轮由主谓词消费，避免丢请求。
                self.scanStalled();
                self.respawnRetired(); // F3：自返停滞线程的槽重新拉起，池恢复满编
                self.maybeReclaim(); // 排空后也收敛容量（停滞放弃可能把 inflight 降到 0）
                self.reclaimIdle(); // §5.5 空闲回收降容（idle_timeout_ns>0 时生效）
                continue;
            }

            // 非停非超时：处理排空回收事件（先收后扩——同轮两者并存时以此刻状态为准）。
            if (do_reclaim) self.maybeReclaim();

            if (do_grow) {
                // 补建 worker（§3.1 能力 A：spawn 执行者 = Master；容量 = active 可服役数）。
                // submit 只发「提示」，Master 在此实时判容量循环补建（过期/重叠请求不会在
                // cap 上空转）：无容量（满 cap 且无复用槽）静默跳过——任务由服役 worker 自取
                // 消化，不是可上报失败；真 spawn 失败（线程配额等）才计数 + 日志。
                // §5.5：`grow_step>0` 时限每事件至多扩建 step 个（防高并发大起大落）。
                var built: usize = 0;
                const grow_step = @as(usize, self.cfg.grow_step);
                while (self.canSpawn()) {
                    if (grow_step > 0 and built >= grow_step) break;
                    self.appendWorker() catch |e| switch (e) {
                        error.NoCapacity => break, // 竞态中被并发回收/复用耗尽 → 下轮再评估
                        else => {
                            _ = self.spawn_failed_count.fetchAdd(1, .monotonic);
                            era_log.emit(2, "kernel:runtime", "worker spawn failed (OOM/线程配额)", .{});
                            break;
                        },
                    };
                    built += 1;
                    // §5.5 调节器：active 仍低于 desired（running + ceil(backlog/load_factor) + spare）
                    // → 继续补建至积压消化或容量耗尽。默认常量等价既有 `inflight > active`。
                    self.master_mutex.lockUncancelable(self.io);
                    const still_backlogged = blk: {
                        self.mutex.lockUncancelable(self.io);
                        const more = self.needsMoreLocked();
                        self.mutex.unlock(self.io);
                        break :blk more;
                    };
                    self.master_mutex.unlock(self.io);
                    if (!still_backlogged) break;
                }
            }
        }
        // Master 决定停机：置 worker_shutdown 并广播（worker 收尾返回，不自杀）
        self.worker_shutdown.store(true, .release);
        self.mutex.lockUncancelable(self.io);
        Io.Condition.broadcast(&self.jobs_avail, self.io);
        Io.Condition.broadcast(&self.pinned_cv, self.io); // AS2：pinned worker 也须收尾
        self.mutex.unlock(self.io);
    }

    fn workerMain(self: *Runtime, id: usize) void {
        const me = &self.reg.entries[id];
        while (true) {
            self.mutex.lockUncancelable(self.io);
            // AS2：本 worker 已 pinned（会话专属）→ 走 pinned 循环，不进全局队列。
            if (self.pinned[id]) {
                self.mutex.unlock(self.io);
                if (self.pinnedLoop(id)) return;
                continue;
            }
            // 空闲阻塞：队列空 且 未停机 且 未被 Master 标记退役 才睡。醒因三类：
            // 有新任务（自领）/ worker_shutdown / retire[id]（Master 排空后发的退役命令）；
            // AS2：被 acquirePinned 置 pinned 时也醒（外层路由到 pinnedLoop）。
            while (self.queue_head == null and
                !self.worker_shutdown.load(.acquire) and
                !self.retire[id] and
                !self.pinned[id])
            {
                // §5.5 idle_since：首次进入空闲时记录（空闲回收判定基准；0 = 未记录）。
                if (me.idle_since_us == 0) me.idle_since_us = self.nowUs();
                Io.Condition.waitUncancelable(&self.jobs_avail, self.io, &self.mutex);
            }
            // AS2：等待期间被 acquirePinned → 不回全局队列，外层进 pinnedLoop（
            // 与「自领」在同一临界区消解：此判定持锁，优先级高于取全局任务）。
            if (self.pinned[id]) {
                self.mutex.unlock(self.io);
                continue;
            }
            if (self.queue_head) |head| {
                // 完成即领：取一件（空闲边界换任务，§2.1 run-to-completion）
                self.queue_head = head.next;
                if (self.queue_head == null) self.queue_tail = null;
                me.markBusy(); // 状态先行（§5.1）：开工前自写 busy（持锁，Master 读同锁串行化）
                self.started_ns[id].store(self.nowNs(), .monotonic); // 停滞判定基准（§5.2 层2）
                self.retire[id] = false; // 防 churn：转忙即清退役标记（重新有用，Master 下个排空重估）
                self.running += 1;
                if (self.running > self.busy_peak) self.busy_peak = self.running;
                self.mutex.unlock(self.io);

                head.job.run(head.job.ctx);

                // 收尾（持锁写 reg/running/inflight，Master 读同锁串行化）
                self.mutex.lockUncancelable(self.io);
                if (self.stalled[id]) {
                    // §5.2 层2：本 worker 已被 Master 判停滞并 detach——放弃本任务时 Master
                    // 已代为复位 reg/started/running/inflight。任务若自返（如 stop 标志任务），
                    // 不得再写任何共享簿记（含 P3 自由表——停滞是低频异常路径，不池化）：
                    // 只销毁自取节点、置 exited 即退（exited 是最后一条触碰 runtime 的操作，
                    // shutdown 据此有界等待）。
                    self.mutex.unlock(self.io);
                    self.allocator.destroy(head);
                    self.exited[id].store(true, .release);
                    return;
                }
                self.started_ns[id].store(0, .monotonic);
                me.beginIdle(self.nowUs()); // §5.5 idle_since（回收判定基准；state→idle）
                self.running -= 1;
                self.inflight -= 1;
                self.releaseNodeLocked(head); // P3：节点在解锁前归池复用（替代 per-task free）
                const drained = (self.inflight == 0); // 排空事件 → 唯一回收触发
                // 热路径优化：仅当存在弹性超额（active > min_workers）时才可能回收；单流等
                // active==min_workers 时 Master 的 maybeReclaim 必为 `serving<=target` 空操作，
                // 故免去每次排空的 Master 唤醒（少一次 master_mutex 锁 + cv broadcast + 线程调度）。
                // 正确性：target = max(min_workers, min(peak,max)) ≥ min_workers ≥ active ⇒ 不回收。
                const might_reclaim = drained and
                    self.active.load(.acquire) > @as(usize, self.cfg.min_workers);
                self.mutex.unlock(self.io);
                Io.Condition.broadcast(&self.idle_cv, self.io);

                if (might_reclaim) self.requestReclaim(); // 排空后唤醒 Master 评估回收
                continue;
            }
            // 队列空：shutdown 或 retire 命令。退出前二次确认在**同锁**内完成（queue_head==null
            // 已证——期间来了任务必被取走并转 busy 自清 retire，此处不会误退丢任务）。
            // 决定退出：置 retiring（Master 只读状态可见收尾中）、exited（最后触碰）、
            // active -1（槽退役）。不自建不自杀——这是执行 Master 的命令。
            // 注意：**不**清 retire[id]——退役槽必须保留标记到复用（appendWorker 凭
            // `retire && exited` 识别可复用槽，锁外 join 后覆写）；槽复活由 respawnInto 复位。
            me.beginRetiring();
            self.started_ns[id].store(0, .monotonic);
            self.exited[id].store(true, .release);
            _ = self.active.fetchSub(1, .monotonic);
            self.mutex.unlock(self.io);
            return;
        }
    }

    /// AS2：pinned worker 主循环（§6.3 长流会话 1:1 亲和）。只接本会话步骤（pinned_job），
    /// **绝不进全局队列**；空闲时阻塞等本会话下一步并置 `waiting=true`（合法消费等待，
    /// §5.2 停滞判定排除）。返回 true = 线程应退出（退役/停机），false = pinned 被释放
    /// （会话关闭）→ 回全局队列（外层 workerMain 继续）。
    fn pinnedLoop(self: *Runtime, id: usize) bool {
        const me = &self.reg.entries[id];
        while (true) {
            self.mutex.lockUncancelable(self.io);
            if (!self.pinned[id]) { // releasePinned → 回全局队列
                self.mutex.unlock(self.io);
                return false;
            }
            if (self.pinned_job[id]) |job| {
                self.pinned_job[id] = null;
                me.markBusy(); // 状态先行（§5.1）
                self.started_ns[id].store(self.nowNs(), .monotonic);
                self.running += 1;
                if (self.running > self.busy_peak) self.busy_peak = self.running;
                self.mutex.unlock(self.io);

                job.run(job.ctx);

                self.mutex.lockUncancelable(self.io);
                if (self.stalled[id]) {
                    // 被 Master 判停滞并 detach：不再写共享簿记（同 workerMain 停滞分支）
                    self.mutex.unlock(self.io);
                    self.exited[id].store(true, .release);
                    return true;
                }
                self.started_ns[id].store(0, .monotonic);
                me.beginIdle(self.nowUs());
                me.class = .pinned; // beginIdle 回落 elastic；pinned 槽保持类
                me.waiting = true;
                self.running -= 1;
                self.inflight -= 1;
                const drained = (self.inflight == 0);
                self.mutex.unlock(self.io);
                Io.Condition.broadcast(&self.idle_cv, self.io);
                if (drained and self.active.load(.acquire) > @as(usize, self.cfg.min_workers)) {
                    self.requestReclaim();
                }
                continue;
            }
            if (self.retire[id] or self.worker_shutdown.load(.acquire)) {
                // 退役/停机：清 pinned 语义，收尾返回（Master 锁外 join 复用槽）
                self.pinned[id] = false;
                me.beginRetiring();
                self.started_ns[id].store(0, .monotonic);
                self.exited[id].store(true, .release);
                _ = self.active.fetchSub(1, .monotonic);
                self.mutex.unlock(self.io);
                return true;
            }
            // 合法消费等待：等本会话下一步（不接全局任务、不被回收——class=pinned）。
            // 用独立 pinned_cv：submitPinned 只唤醒 pinned worker，不惊扰 elastic 等待者。
            me.waiting = true;
            if (me.idle_since_us == 0) me.idle_since_us = self.nowUs();
            Io.Condition.waitUncancelable(&self.pinned_cv, self.io, &self.mutex);
            self.mutex.unlock(self.io); // wait 返回时已持有锁；解锁后回顶部重新判定
        }
    }

    /// 单调纳秒（worker 开工时刻 / 停滞扫描用；同源同钟，差即有界）。
    fn nowNs(self: *const Runtime) u64 {
        return @intCast(Io.Timestamp.now(self.io, .awake).nanoseconds);
    }

    /// 单调微秒（worker 空闲起点 idle_since_us / 空闲回收判定用；同源同钟）。
    fn nowUs(self: *const Runtime) u64 {
        return @intCast(@divTrunc(Io.Timestamp.now(self.io, .awake).nanoseconds, std.time.ns_per_us));
    }

    /// §5.5 目标容量调节器：在役数是否仍不足以消化积压（供 Master 补建循环）。
    /// `desired = min(running + ceil(backlog / load_factor) + spare, max_workers)`——
    /// 供应领先需求；默认 load_factor=1 / spare=0 时等价既有 `inflight > active`。
    /// 调用方持 mutex。
    /// 内部 API（仅为 `runtime_tests.zig` 外移用例而公开）：非测试代码勿调用。
    pub fn needsMoreLocked(self: *Runtime) bool {
        const backlog = self.inflight -| self.running; // 排队（inflight = 排队 + 在途）
        const lf = @max(@as(usize, self.cfg.load_factor), 1);
        const demand = (backlog + lf - 1) / lf;
        const desired = @min(
            self.running + demand + @as(usize, self.cfg.spare),
            @as(usize, self.cfg.max_workers),
        );
        return self.active.load(.monotonic) < desired;
    }

    /// §5.5 回收候选：持 mutex 把「最老空闲的 elastic worker」标 `retire`，
    /// 至多 `max_mark` 个，且不使在役数跌破 `floor`（min_workers 总量下限）。
    /// `min_age_us > 0` 时只挑空闲已满该时长者（空闲回收）；0 = 任意空闲（排空回落）。
    /// 返回标记数；只挑选 `workers.items` 范围内的活槽（未启用后缀格不参与）。
    /// 调用方负责广播唤醒（锁外）。
    /// 内部 API（仅为 `runtime_tests.zig` 外移用例而公开）：非测试代码勿调用。
    pub fn markOldestIdleLocked(
        self: *Runtime,
        floor: usize,
        max_mark: usize,
        min_age_us: u64,
        now_us: u64,
    ) usize {
        var serving = self.active.load(.monotonic);
        // 已标 retire、尚未退出的槽是「pending 退役」，终将离开，不能计入可留容量，
        // 否则 maybeReclaim 与 reclaimIdle 先后裁决时会把 floor 之下的也标掉（实测 active=0）。
        for (self.workers.items, 0..) |_, id| {
            if (self.stalled[id]) continue;
            if (self.retire[id] and !self.exited[id].load(.acquire)) serving -|= 1;
        }
        var marked: usize = 0;
        while (marked < max_mark and serving > floor) {
            var pick: ?usize = null;
            var best: u64 = std.math.maxInt(u64);
            for (self.workers.items, 0..) |_, id| {
                if (self.stalled[id]) continue;
                if (self.exited[id].load(.acquire)) continue;
                if (self.retire[id]) continue;
                const e = &self.reg.entries[id];
                if (e.state != tables.WState.idle) continue;
                if (e.class == .pinned) continue; // pinned 长流永不入回收候选
                if (min_age_us > 0) {
                    if (e.idle_since_us == 0) continue;
                    if (now_us -| e.idle_since_us < min_age_us) continue;
                }
                // idle_since_us == 0 = 尚未记录空闲起点（新槽 / 复用后未入等）→ 视为**最新**，
                // 不作为最老候选（否则刚 respawn 的槽会被优先误收，破坏槽位容量恢复）。
                const since = if (e.idle_since_us != 0) e.idle_since_us else std.math.maxInt(u64);
                if (since < best) {
                    best = since;
                    pick = id;
                }
            }
            const id = pick orelse break;
            self.retire[id] = true;
            serving -= 1;
            marked += 1;
        }
        return marked;
    }

    /// §5.5 空闲回收降容（`idle_timeout_ns>0` 时由 Master 兜底 tick 调用）：
    /// 最老空闲 elastic 闲置超时且在役数 > min_workers → 标 retiring（worker 在空闲
    /// 边界自退，Master 锁外 join 复用槽）。步长受 `shrink_step` 限（0=不限）。
    fn reclaimIdle(self: *Runtime) void {
        if (self.cfg.idle_timeout_ns == 0) return;
        const timeout_us = self.cfg.idle_timeout_ns / std.time.ns_per_us;
        const now_us = self.nowUs();
        const floor = @as(usize, self.cfg.min_workers);
        const max_mark = if (self.cfg.shrink_step > 0)
            @as(usize, self.cfg.shrink_step)
        else
            std.math.maxInt(usize);
        self.mutex.lockUncancelable(self.io);
        const marked = self.markOldestIdleLocked(floor, max_mark, timeout_us, now_us);
        self.mutex.unlock(self.io);
        if (marked > 0) Io.Condition.broadcast(&self.jobs_avail, self.io);
    }

    /// §5.5/F1：排空事件后的容量收敛（Master 唯一回收触发，纯事件、零定时器依赖）。
    /// 目标 = max(min_workers, min(本波并发达峰 busy_peak, max_workers))——并发峰值是真实
    /// 需要的并行度：微小任务风暴即使排起长队、同时 busy 峰值也低 → 排空后可回落；真需要
    /// N 路并行才保留 N。盈余（可服役 > target）→ 对**最老空闲的 elastic** worker 置
    /// retire 并广播唤醒（worker 空闲边界自退；期间来了任务则转忙自清，绝不中途误退）。
    /// §5.5 完整化：滞后死区 `keep_watermark`（serving ≤ target+keep 不动作，防抖振）+
    /// 收步长 `shrink_step`（每事件至多收 step 个，0=整波回落）。默认常量与既往一致。
    fn maybeReclaim(self: *Runtime) void {
        self.mutex.lockUncancelable(self.io);
        if (self.inflight != 0) {
            // 排空请求到达时已有新任务入队 → 波次未真正结束：保留峰，下个真排空再评估
            self.mutex.unlock(self.io);
            return;
        }
        const peak = self.busy_peak;
        self.busy_peak = 0; // 读后清零：此后为下一波次的并发达峰
        const target = @max(
            @as(usize, self.cfg.min_workers),
            @min(peak, @as(usize, self.cfg.max_workers)),
        );
        const serving = self.active.load(.monotonic); // 同锁下与 worker 退出互斥
        self.mutex.unlock(self.io);

        // §5.5 滞后死区 + 收步长：纯裁决原语（确定性可测），返回本事件回收数（0 = 不动作）
        const keep = @as(usize, self.cfg.keep_watermark);
        const over = reclaimBudget(serving, target, keep, @as(usize, self.cfg.shrink_step));
        if (over == 0) return;

        // 标最老空闲的 elastic 在役 worker（reg idle、非 stalled/exited/已在 retire、非 pinned）。
        // 锁内判写（与 worker 忙/闲、退出、转忙自清互斥）；busy/pinned 永不入候选。
        self.mutex.lockUncancelable(self.io);
        const marked = self.markOldestIdleLocked(target, over, 0, 0);
        self.mutex.unlock(self.io);
        if (marked > 0) Io.Condition.broadcast(&self.jobs_avail, self.io); // 唤醒被标记者收尾
    }

    /// F1：worker 完工把 `inflight` 减到 0（排空事件）后、锁外请求 Master 评估回收。
    /// 唯一回收触发——正确性不依赖定时器（stall_timeout_ns==0 的纯事件模式同样收敛）。
    fn requestReclaim(self: *Runtime) void {
        self.master_mutex.lockUncancelable(self.io);
        if (!self.shutdown_requested.load(.acquire)) self.need_reclaim = true;
        self.master_mutex.unlock(self.io);
        Io.Condition.broadcast(&self.master_cv, self.io);
        if (self.hasTimedTick()) Io.Event.set(&self.master_event, self.io); // timed 兜底模式
    }

    /// Master 带超时等待时长：stall / idle 两个兜底阈值的较小正值（下限 1ms，防病态小值高频空扫）。
    fn scanPeriodNs(self: *const Runtime) u64 {
        var p: u64 = 0;
        if (self.cfg.stall_timeout_ns > 0) p = self.cfg.stall_timeout_ns;
        if (self.cfg.idle_timeout_ns > 0) {
            p = if (p == 0) self.cfg.idle_timeout_ns else @min(p, self.cfg.idle_timeout_ns);
        }
        return @max(p, std.time.ns_per_ms);
    }

    /// 是否需要 Master 带超时兜底 tick（停滞扫描 / 空闲回收任一启用）。
    /// 两者皆 0 = 纯事件模式：Master 睡 Condition，零定时器，行为与既往一致。
    fn hasTimedTick(self: *const Runtime) bool {
        return self.cfg.stall_timeout_ns > 0 or self.cfg.idle_timeout_ns > 0;
    }

    /// §5.2 层2 停滞扫描（Master 带超时 wait 兜底，低频）。判定：busy worker 开工超过
    /// stall_timeout_ns 未完工 → 停滞。处理：detach 线程句柄（停机跳过 join）、复位
    /// reg/started/inflight、计 stall_count。卡死（永不退出）槽退役（遗留 OS 线程 =
    /// detach 数）；任务若自返（置 exited），槽由 F3 `respawnRetired`/`appendWorker` 复用
    /// 恢复（见上）。锁内完成全部判写（与 worker 簿记互斥）。
    /// 内部 API（仅为 `runtime_tests.zig` 外移用例而公开）：非测试代码勿调用。
    pub fn scanStalled(self: *Runtime) void {
        if (self.cfg.stall_timeout_ns == 0) return;
        const n = self.workers.items.len;
        if (n == 0) return;
        const now = self.nowNs();
        var abandoned = false;
        self.mutex.lockUncancelable(self.io);
        for (self.reg.entries[0..n], 0..n) |*e, id| {
            if (self.stalled[id]) continue;
            if (e.state != tables.WState.busy) continue;
            const started = self.started_ns[id].load(.monotonic);
            if (started == 0) continue;
            if (now -| started <= self.cfg.stall_timeout_ns) continue;
            // 停滞：放弃该 worker 与其在途任务（任务体若自返走 workerMain 停滞分支，只销毁
            // 自取节点即退，不再写任何共享簿记——此处已代为收尾）。
            self.stalled[id] = true;
            e.beginIdle(0);
            self.started_ns[id].store(0, .monotonic);
            if (self.inflight > 0) self.inflight -= 1; // 放弃任务视作已收尾
            if (self.running > 0) self.running -= 1; // 该 worker 的在跑任务同样放弃
            _ = self.active.fetchSub(1, .monotonic); // 槽退役（不复活前不计入可服役数）
            self.workers.items[id].detach(); // detach 后绝不 join
            _ = self.stall_count.fetchAdd(1, .monotonic);
            abandoned = true;
        }
        self.mutex.unlock(self.io);
        if (abandoned) Io.Condition.broadcast(&self.idle_cv, self.io); // waitIdle 等待者据此复查
    }

    /// 有界等待停滞（已 detach）worker 自退：给 stop-标志任务退出窗口，避免 deinit 后其
    /// 返回路径触碰已释放 runtime。真卡死（永不返）在预算内不阻塞、直接放行（宿主/进程兜底）。
    fn waitStalledExits(self: *Runtime) void {
        const timeout = self.cfg.stall_timeout_ns;
        if (timeout == 0) return; // 无停滞可能
        var has_stalled = false;
        for (self.workers.items, 0..) |_, id| {
            if (self.stalled[id]) {
                has_stalled = true;
                break;
            }
        }
        if (!has_stalled) return;
        const budget = @min(@max(@as(u64, 20) * std.time.ns_per_ms, timeout), @as(u64, 200) * std.time.ns_per_ms);
        const step = 2 * std.time.ns_per_ms;
        const deadline = self.nowNs() + budget;
        while (true) {
            var all_done = true;
            for (self.workers.items, 0..) |_, id| {
                if (self.stalled[id] and !self.exited[id].load(.acquire)) {
                    all_done = false;
                    break;
                }
            }
            if (all_done) return;
            const now = self.nowNs();
            if (now >= deadline) return; // 真卡死：不悬挂，留给进程级兜底
            ioSleep(self.io, @min(step, deadline - now));
        }
    }

    fn ioLockedBroadcastWorkers(self: *Runtime) void {
        self.mutex.lockUncancelable(self.io);
        Io.Condition.broadcast(&self.jobs_avail, self.io);
        Io.Condition.broadcast(&self.pinned_cv, self.io); // AS2：pinned worker 也须被叫醒
        self.mutex.unlock(self.io);
    }
};

// ---------------------------------------------------------------------------
// 测试（拆分至 runtime_tests.zig；此处仅纳入测试发现）
// ---------------------------------------------------------------------------

comptime {
    if (@import("builtin").is_test) _ = @import("runtime_tests.zig");
}
