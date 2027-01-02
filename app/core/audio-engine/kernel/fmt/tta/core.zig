// ArchoeraMvsync Audio Framework
// Copyright (C) 2026 Archoera && BetaStudio2
// SPDX-License-Identifier: LGPL-2.1-or-later
// EraSync — ArchoeraMvsync 音频内核
//
// ⚠ 衍生作品：移植 / 转录自 FFmpeg（LGPL-2.1-or-later）对应源文件。
// 上游版权归 FFmpeg 作者所有；本文件中移植部分及本项目改动均按
// LGPL-2.1-or-later 分发，逐文件溯源见 audio-engine/THIRD-PARTY-LICENSES.md。

const std = @import("std");
const Error = @import("../../error.zig").Error;

/// 与 验收基准 tta_decode_init 一致：channels 1..16
pub const MAX_CHANNELS: usize = 16;

/// ff_tta_shift_1（2^0..2^30、0x80000000×9、0xFFFFFFFF）的算术等价实现：
/// 仅在 k 变化等冷路径调用，省掉常量表与查表钳位（取值与 C 表 41 项及表尾补齐一致）。
inline fn sh1(i: u32) u32 {
    if (i <= 30) return @as(u32, 1) << @intCast(i);
    return if (i <= 39) 0x80000000 else 0xFFFFFFFF;
}
/// ff_tta_shift_16 = ff_tta_shift_1 + 4
inline fn sh16(i: u32) u32 {
    return sh1(i + 4);
}

/// LSB-first 位读取（对齐 get_bits / get_unary 的 LE 语义）
pub const BitReader = struct {
    data: []const u8,
    /// 绝对位游标：下一个未消费位在 `data` 中的位下标（bit_pos/8 为字节号，&7 为位内偏移）
    bit_pos: usize = 0,
    /// 位缓存：低 `bits_avail` 位为未消费位，下一位在 bit 0（LSB-first）；
    /// 高于 bits_avail 的位恒为 0（readUnary 的 ctz(~cache) 依赖此不变量）
    cache: u64 = 0,
    /// 缓存中未消费位数（0..64）
    bits_avail: u32 = 0,

    pub fn init(data: []const u8) BitReader {
        return .{ .data = data };
    }

    pub fn remainingBits(self: *const BitReader) usize {
        return self.data.len * 8 - self.bit_pos;
    }

    /// 从 `bit_pos` 起重新装填缓存（最多 64 位）；数据已尽 → Corrupt。
    /// 位游标驱动 + 一次 64 位小端未对齐读，替代逐字节 OR 循环。
    inline fn refill(self: *BitReader) Error!void {
        const total_bits: usize = self.data.len * 8;
        const bp = self.bit_pos;
        if (bp >= total_bits) return error.Corrupt;
        const byte: usize = bp >> 3;
        const sh: u6 = @intCast(bp & 7);
        const word: u64 = if (byte + 8 <= self.data.len)
            std.mem.readInt(u64, self.data[byte..][0..8], .little)
        else
            self.tailWord(byte); // 流尾不足 8 字节
        self.cache = word >> sh;
        const full: u32 = 64 - @as(u32, sh);
        const remain = total_bits - bp;
        const cap: u32 = @intCast(@min(remain, 64));
        self.bits_avail = @min(full, cap);
    }

    /// 流尾不足 8 字节时逐字节拼装（冷路径）。
    inline fn tailWord(self: *const BitReader, byte: usize) u64 {
        var w: u64 = 0;
        var i: usize = byte;
        while (i < self.data.len) : (i += 1) {
            w |= @as(u64, self.data[i]) << @intCast((i - byte) * 8);
        }
        return w;
    }

    /// 读 1 位（LSB-first）。数据已尽 → Corrupt。
    pub inline fn readBit(self: *BitReader) Error!u1 {
        if (self.bits_avail == 0) try self.refill();
        const v: u1 = @intCast(self.cache & 1);
        self.cache >>= 1;
        self.bits_avail -= 1;
        self.bit_pos += 1;
        return v;
    }

    /// 读 k 位（0..=31）LSB-first。越界 → Corrupt。
    pub inline fn readBits(self: *BitReader, k: u32) Error!u32 {
        if (k > 31) return error.Corrupt;
        if (k == 0) return 0;
        return self.readBitsNz(k);
    }

    /// 读 k 位，**已知 1 ≤ k ≤ 31**（调用方已排除 0 与越界），省掉两处前置判断。
    inline fn readBitsNz(self: *BitReader, k: u32) Error!u32 {
        if (self.bits_avail < k) {
            try self.refill();
            if (self.bits_avail < k) return error.Corrupt;
        }
        const n: u6 = @intCast(k);
        const mask: u64 = (@as(u64, 1) << n) - 1;
        const out: u32 = @truncate(self.cache & mask);
        self.cache >>= n;
        self.bits_avail -= k;
        self.bit_pos += k;
        return out;
    }

    /// get_unary(gb, stop=0)：数连续 1 位直到首个 0（0 被消耗）；
    /// 上限 = 调用时刻剩余位数（全 1 时消耗完并返回上限，不报错）。
    pub inline fn readUnary(self: *BitReader) Error!u32 {
        var count: u32 = 0;
        while (true) {
            if (self.bits_avail == 0) {
                // 无缓存位：流已读完 → 按上限语义返回已计数的连续 1
                if (self.bit_pos >= self.data.len * 8) return count;
                try self.refill();
            }
            const avail: u32 = self.bits_avail;
            const ones: u32 = @ctz(~self.cache);
            if (ones < avail) {
                // 快路径：本缓存内即遇到 stop 0（常见情形，无需看剩余位数）
                const take: u32 = ones + 1;
                if (take >= 64) {
                    self.cache = 0;
                } else {
                    self.cache >>= @intCast(take);
                }
                self.bits_avail = avail - take;
                self.bit_pos += take;
                return count + ones;
            }
            // 有效位全为 1：整段消耗后继续（缓存高位为 0，直接清零即可）
            self.cache = 0;
            self.bits_avail = 0;
            self.bit_pos += avail;
            count += avail;
        }
    }
};

/// dx 尾抽头的符号重建：sgnPow2(d, K) = d<0 ? -K : K（K 为 2 的幂）。
/// 与 C 的 `((d >> 30) | K) & ~(K-1)` 逐位等价：d >> 30 在 |d| < 2^31 下
/// 只取 -2/-1/0/1，负象限都被 `|K` 抬到全 1 再被 `& ~(K-1)` 收成 -K，
/// 非负象限则原样得 K（K=1 时无掩码，两个负象限都得 -1）。
/// 这里用统一的 (d>>31) & ~(2K-1) | K 形状，让四个抽头能被一次性向量化
/// （只有常数不同），语义与上式逐位一致。
inline fn sgnPow2(d: i32, comptime K: i32) i32 {
    return ((d >> 31) & ~@as(i32, 2 * K - 1)) | K;
}

/// PRED(x,k) = (int32)((((uint64)x << k) - x) >> k)
/// 等价改写（位级一致）：64 位有符号算术右移与 C 的无符号右移只在 bit[64-k,63]
/// 置位方式上不同，而结果截断到 32 位，k ≤ 32 时这些位全被丢弃，因此可取 i64 中间值
/// 做算术右移后直接截断，省掉 u64/i64 之间的位型转换与多一次 32 位截断。
inline fn pred(x: i32, comptime k: u6) i32 {
    const xs: i64 = x;
    const big = xs *% (@as(i64, 1) << k) -% xs; // = x × (2^k - 1)，|x| < 2^31 时不溢出 i64
    return @truncate(big >> k);
}

/// 单声道解码状态：Rice(k0/k1/sum0/sum1) + 自适应滤波器 + 一阶预测器。
pub const Channel = struct {
    predictor: i32 = 0,
    shift: i32,
    err: i32 = 0,
    qm: [8]i32 = @splat(0),
    dx: [8]i32 = @splat(0),
    dl: [8]i32 = @splat(0),
    k0: u32 = 10,
    k1: u32 = 10,
    sum0: u32,
    sum1: u32,
    /// k 自适应阈值缓存：sh16(k0) / sh16(k1) / sh16(k0+1) / sh16(k1+1) / sh1(k0)；
    /// k 仅在 `sum` 越过阈值时 ±1，此时同步重建，热路径不再查表+钳位。
    /// k==0 时 th 缓存为 0，使 `sum < th`（无符号）恒不成立，等价于 `k > 0 and ...`。
    th0: u32,
    th1: u32,
    th0n: u32,
    th1n: u32,
    s0: u32,

    pub fn init(shift: i32) Channel {
        return .{
            .shift = shift,
            .sum0 = sh16(10),
            .sum1 = sh16(10),
            .th0 = sh16(10),
            .th1 = sh16(10),
            .th0n = sh16(11),
            .th1n = sh16(11),
            .s0 = sh1(10),
        };
    }

    /// k0 变化后重建其阈值缓存（冷路径）。
    inline fn refreshK0(self: *Channel) void {
        self.th0 = if (self.k0 == 0) 0 else sh16(self.k0);
        self.th0n = sh16(self.k0 + 1);
        self.s0 = sh1(self.k0);
    }

    /// k1 变化后重建其阈值缓存（冷路径）。
    inline fn refreshK1(self: *Channel) void {
        self.th1 = if (self.k1 == 0) 0 else sh16(self.k1);
        self.th1n = sh16(self.k1 + 1);
    }

    /// tta_filter_process_c：8 抽头符号 LMS；返回滤波后样本（int32 回绕域）。
    /// **noinline 是刻意的**：本函数独占 qm/dx/dl 共 24 个字的状态，内联进帧循环后
    /// 2 声道约 60 个活动字远超寄存器数，实测内层指令里近半数是寄存器互搬与溢出存取；
    /// 拆成独立函数后状态驻留结构体内存，x86 的「内存源操作数」直接吃 dx/dl/qm，
    /// 且循环回边不再需要轮转寄存器——实测内层指令数减半（端到端 −15%）。
    /// `shift` 为**编译期常数**：`round = sh1(shift-1)` 与末位移位都在编译期定死，
    /// 热路径上只剩一条 `sar $shift`，不再有阈值分支/`sar %cl` 的 cl 准备。
    ///
    /// 代码形态说明（都是为了喂给自动向量化器干净的整宽访存，而不是手工 SIMD）：
    /// 1. 旧状态整体快照进局部数组 `dlo`/`dxo`，后续步骤全部从这两次载入派生；
    ///    若逐元素直读 `self.dl[i]`，SLP 会把「已在别处出现过的标量」拼装成向量，
    ///    生成大量 `vpblendd`/`vpshufd`/`vpinsrd`（争用唯一 shuffle 口）。
    /// 2. 历史中「只依赖旧值」的那部分（整组 dx、dl 前 4 抽头）先写回，
    ///    使写回与后续对旧值的广播式使用互不干扰。
    /// 3. qm 的自适应去掉「按 e 正负二选一」的不可预测分支，改为符号掩码。
    noinline fn filterProcess(self: *Channel, inp: i32, comptime shift: i32) i32 {
        const round: u32 = comptime sh1(@intCast(shift - 1));
        // 旧状态快照：后续所有步骤（含历史重建）都从这两次数组载入派生，
        // 让编译器能用整宽的向量载入，而不是逐元素标量读后再拼装。
        const dlo = self.dl;
        const dxo = self.dx;

        // 历史中「只依赖旧值」的部分先落地：dx 整组重建、dl 前 4 抽头顺移。
        // dx[4..7] 复刻 C 的 ((dl >> 30) | K) & ~(K-1)：d >> 30 在 |d| < 2^31
        // 下只会取到 -2/-1/0/1，逐值代入可化简成「按符号取 ±K」，
        // 即 (d >> 31) & ~(2K-1) | K（d<0 时 (d>>31) 全 1 → 得 -K）。
        // 四抽头写成同一形状（仅 K 为编译期常数），便于编译器一次成向量。
        self.dx = .{
            dxo[1],
            dxo[2],
            dxo[3],
            dxo[4],
            sgnPow2(dlo[4], 1),
            sgnPow2(dlo[5], 2),
            sgnPow2(dlo[6], 2),
            sgnPow2(dlo[7], 4),
        };
        self.dl[0] = dlo[1];
        self.dl[1] = dlo[2];
        self.dl[2] = dlo[3];
        self.dl[3] = dlo[4];

        // 自适应：qm ±= dx。原 C 的三路分支里 e<0 / e>0 各占约一半，
        // 属于不可预测分支；这里把「正负」换成符号掩码的向量运算，
        // 只保留 e==0 这一条强偏向分支（该情形直接不动 qm）。
        // 取 `(dx +% neg) ^ neg`（neg = e>>31）：neg 为 0 时得 dx；
        // 为全 1 时 (dx-1)^-1 = ~(dx-1) = -dx，与 `(dx ^ neg) -% neg` 逐位等价，
        // 但只需广播一次 neg，省掉一条 vmovd + vpbroadcastd。
        const e = self.err;
        if (e != 0) {
            const neg = e >> 31; // e<0 → 全 1，否则 0
            var qm = self.qm;
            inline for (0..8) |i| qm[i] +%= (dxo[i] +% neg) ^ neg;
            self.qm = qm;
        }

        var acc: u32 = round;
        inline for (0..8) |i| acc +%= @as(u32, @bitCast(dlo[i])) *% @as(u32, @bitCast(self.qm[i]));
        const out = inp +% (@as(i32, @bitCast(acc)) >> shift);

        // dl 尾部后缀重构：dl[7]=out、dl[6]=out-dl7、dl[5]=前值-dl6、dl[4]=前值-dl5
        const na = out -% dlo[7];
        const nb = na -% dlo[6];
        const nc = nb -% dlo[5];
        self.dl[4] = nc;
        self.dl[5] = nb;
        self.dl[6] = na;
        self.dl[7] = out;
        self.err = inp;
        return out;
    }

    /// 解码一个残差样本，经滤波器 + 一阶预测后返回样本值。
    /// `shift` 与 `pshift` 都是编译期常数（由 bps 唯一确定），热路径不留任何
    /// 运行期移位量/阈值分支。bps 不在 1..3 时（`FrameDecoder.init` 已拒绝，仅为
    /// 兜底保留原 else 语义）按声道当前 shift 二选一，避免额外实例化。
    pub inline fn decodeSample(self: *Channel, br: *BitReader, bps: u8) Error!i32 {
        return switch (bps) {
            1 => self.decodeSampleAs(br, 4, 10),
            2 => self.decodeSampleAs(br, 5, 9),
            3 => self.decodeSampleAs(br, 5, 10),
            else => if (self.shift == 10)
                self.decodeSampleAs(br, 0, 10)
            else
                self.decodeSampleAs(br, 0, 9),
        };
    }

    /// `pshift`/`shift` 为编译期常数（1 字节 → 4/10，16bit → 5/9，24bit → 5/10；
    /// pshift=0 表示不做 PRED 移位）。
    inline fn decodeSampleAs(
        self: *Channel,
        br: *BitReader,
        comptime pshift: u6,
        comptime shift: i32,
    ) Error!i32 {
        return self.filterSample(try self.decodeResidual(br), pshift, shift);
    }

    /// 残差解码（Rice 码 + k 自适应 + 逆 zigzag）：不触碰滤波器/预测器状态。
    /// 与 `filterSample` 分开放，是为了让内联在帧循环里的残差路径不必同时持有
    /// 滤波器状态（后者已在 `filterProcess` 里独立成帧，见其注释）。
    inline fn decodeResidual(self: *Channel, br: *BitReader) Error!i32 {
        var unary = try br.readUnary();
        const depth1 = unary != 0;
        const k: u32 = if (depth1) self.k1 else self.k0;
        if (depth1) unary -= 1;
        var value: u32 = undefined;
        if (k != 0) {
            if (k > 31) return error.Corrupt;
            // 与 unary > (maxInt(i32) >> k) 等价：unary<<k ≤ 2^31-1
            const hi: u64 = @as(u64, unary) << @intCast(k);
            if (hi > std.math.maxInt(i32)) return error.Corrupt;
            value = @as(u32, @truncate(hi)) +% (try br.readBitsNz(k));
        } else {
            value = unary;
        }
        if (depth1) {
            const s1 = self.sum1 +% value -% (self.sum1 >> 4);
            self.sum1 = s1;
            if (s1 < self.th1) {
                @branchHint(.unlikely);
                self.k1 -= 1;
                self.refreshK1();
            } else if (s1 > self.th1n) {
                @branchHint(.unlikely);
                self.k1 += 1;
                self.refreshK1();
            }
            value = value +% self.s0; // sh1(k0)：取 k0 更新前的值
        }
        {
            const s0 = self.sum0 +% value -% (self.sum0 >> 4);
            self.sum0 = s0;
            if (s0 < self.th0) {
                @branchHint(.unlikely);
                self.k0 -= 1;
                self.refreshK0();
            } else if (s0 > self.th0n) {
                @branchHint(.unlikely);
                self.k0 += 1;
                self.refreshK0();
            }
        }

        // 逆 zigzag：*p = 1 + ((value>>1) ^ ((value&1)-1))（uint32 回绕域；
        // C 的 (value&1)-1 即 (value & 1) -% 1：偶 → 0xFFFFFFFF、奇 → 0）
        const t = (value >> 1) ^ ((value & 1) -% 1);
        return @bitCast(t +% 1);
    }

    /// 滤波 + 固定一阶预测（`pshift`/`shift` 为编译期常数）。
    inline fn filterSample(
        self: *Channel,
        s0: i32,
        comptime pshift: u6,
        comptime shift: i32,
    ) i32 {
        // 自适应滤波器
        var s = self.filterProcess(s0, shift);
        // 固定一阶预测
        s = s +% switch (pshift) {
            4 => pred(self.predictor, 4),
            5 => pred(self.predictor, 5),
            else => self.predictor,
        };
        self.predictor = s;
        return s;
    }
};

/// 多声道差分去相关（tta_decode_frame 逆变换，作用于一个时间步通道值）。
/// 复刻 C：*p += *r/2；随后自末通道向首链式 *r = *(r+1) - *r（无符号回绕）。
fn decorrelate(v: []i32) void {
    const ch = v.len;
    if (ch <= 1) return;
    const last: usize = ch - 1;
    v[last] = v[last] +% @divTrunc(v[last - 1], 2);
    var i: usize = last - 1;
    while (true) {
        v[i] = @bitCast(@as(u32, @bitCast(v[i + 1])) -% @as(u32, @bitCast(v[i])));
        if (i == 0) break;
        i -= 1;
    }
}

// ---------------------------------------------------------------------------
// 帧解码（供 lib.zig 逐帧调用）
// ---------------------------------------------------------------------------

/// 输出每样本字节宽（2 = s16 / 4 = s32/24bit<<8；8bit 宽度 1 也支持）
pub const FrameDecoder = struct {
    chans: []Channel,
    allocator: std.mem.Allocator,
    step: [MAX_CHANNELS]i32 = undefined,

    pub fn init(a: std.mem.Allocator, channels: usize, bps: u8) Error!FrameDecoder {
        if (channels == 0 or channels > MAX_CHANNELS) return error.UnsupportedFormat;
        const shift: i32 = switch (bps) {
            1 => 10,
            2 => 9,
            3 => 10,
            else => return error.UnsupportedFormat,
        };
        const list = a.alloc(Channel, channels) catch return error.OutOfMemory;
        for (list) |*c| c.* = Channel.init(shift);
        return .{ .chans = list, .allocator = a };
    }

    pub fn deinit(self: *FrameDecoder) void {
        self.allocator.free(self.chans);
    }

    /// 帧解码前重置声道状态（对齐 tta_decode_frame：predictor/filter 归零、
    /// rice k0=k1=10 —— 帧间无耦合，每帧独立解码）。
    pub fn reset(self: *FrameDecoder, bps: u8) void {
        const shift: i32 = switch (bps) {
            1 => 10,
            2 => 9,
            3 => 10,
            else => return,
        };
        for (self.chans) |*c| c.* = Channel.init(shift);
    }

    /// 解码一帧的 nb 个时间步，交错写入 out（bytes = nb×channels×width）。
    /// width 依 bps：1 → u8(+0x80)、2 → s16、3 → s32<<8（对齐 验收基准 内部）。
    pub fn decode(self: *FrameDecoder, br: *BitReader, bps: u8, nb: usize, out: []u8) Error!void {
        self.reset(bps);
        const ch = self.chans.len;
        const width: usize = if (bps == 1) 1 else if (bps == 2) 2 else 4;
        if (out.len < nb * ch * width) return error.Corrupt;
        // 常见形态（1/2 声道 × 16bit/24bit）：声道状态移到局部变量并编译期特化位宽，
        // 去相关与输出写出随之静态化。
        if (ch <= 2) {
            if (bps == 2) {
                return if (ch == 1)
                    self.decodeFixed(1, 2, br, nb, out)
                else
                    self.decodeFixed(2, 2, br, nb, out);
            } else if (bps == 3) {
                return if (ch == 1)
                    self.decodeFixed(1, 3, br, nb, out)
                else
                    self.decodeFixed(2, 3, br, nb, out);
            }
        }
        var t: usize = 0;
        while (t < nb) : (t += 1) {
            for (0..ch) |c| {
                self.step[c] = try self.chans[c].decodeSample(br, bps);
            }
            decorrelate(self.step[0..ch]);
            for (0..ch) |c| {
                const base = (t * ch + c) * width;
                switch (bps) {
                    1 => out[base] = @bitCast(@as(u8, @truncate(@as(u32, @bitCast(self.step[c])) +% 0x80))),
                    2 => std.mem.writeInt(i16, out[base..][0..2], @truncate(self.step[c]), .little),
                    else => std.mem.writeInt(i32, out[base..][0..4], self.step[c] *% 256, .little),
                }
            }
        }
    }

    /// 固定声道数（1/2）与位宽（2=s16、3=s24→s32<<8）的内层帧解码。
    /// 声道状态驻留局部变量（等价于 `Channel.init`，函数返回时回写 self.chans）。
    fn decodeFixed(
        self: *FrameDecoder,
        comptime N: usize,
        comptime bps: u8,
        br: *BitReader,
        nb: usize,
        out: []u8,
    ) Error!void {
        const shift: i32 = if (bps == 2) 9 else 10;
        var op: usize = 0;
        var t: usize = 0;
        if (N == 1) {
            var c0 = Channel.init(shift);
            defer self.chans[0] = c0;
            while (t < nb) : (t += 1) {
                const s0 = try c0.decodeSample(br, bps);
                if (bps == 2) {
                    std.mem.writeInt(i16, out[op..][0..2], @truncate(s0), .little);
                    op += 2;
                } else {
                    std.mem.writeInt(i32, out[op..][0..4], s0 *% 256, .little);
                    op += 4;
                }
            }
            return;
        }
        // 2 声道：单循环逐时间步（残差 → 滤波 → 去相关 → 写出）。
        var c0 = Channel.init(shift);
        var c1 = Channel.init(shift);
        defer {
            self.chans[0] = c0;
            self.chans[1] = c1;
        }
        while (t < nb) : (t += 1) {
            var s0 = try c0.decodeSample(br, bps);
            var s1 = try c1.decodeSample(br, bps);
            // 2 声道去相关（等价 decorrelate：末声道 += 首声道/2，随后首声道 = 末 - 首）
            s1 +%= @divTrunc(s0, 2);
            s0 = @bitCast(@as(u32, @bitCast(s1)) -% @as(u32, @bitCast(s0)));
            if (bps == 2) {
                // 两个 s16 合并为一次 32 位小端写（字节序与逐通道写一致）
                const w: u32 = (@as(u32, @bitCast(s0)) & 0xffff) |
                    ((@as(u32, @bitCast(s1)) & 0xffff) << 16);
                std.mem.writeInt(u32, out[op..][0..4], w, .little);
                op += 4;
            } else {
                std.mem.writeInt(i32, out[op..][0..4], s0 *% 256, .little);
                std.mem.writeInt(i32, out[op + 4 ..][0..4], s1 *% 256, .little);
                op += 8;
            }
        }
    }
};

// ---------------------------------------------------------------------------
// 回归测试：两处「符号判定」代数改写必须与 C 原文逐位一致
// （d >> 30 的象限覆盖 + i32 极值，重点防 minInt(i32) 回绕）
// ---------------------------------------------------------------------------

const testing = std.testing;

/// C 原文（tta_filter_process_c，逐 tap 转写）：
///   dx[4] = (dl4 >> 30) | 1
///   dx[5] = ((dl5 >> 30) | 2) & ~1
///   dx[6] = ((dl6 >> 30) | 2) & ~1
///   dx[7] = ((dl7 >> 30) | 4) & ~3
/// 统一写成 `((d >> 30) | K) & ~(K-1)`：K=1 时 `~0` 即无掩码，与原文一致。
fn dxTailC(d: i32, comptime K: i32) i32 {
    return ((d >> 30) | K) & ~@as(i32, K - 1);
}

/// C 原文（tta_filter_process_c）的 qm 自适应三分支
fn qmUpdateC(q: i32, x: i32, e: i32) i32 {
    if (e < 0) return q -% x;
    if (e > 0) return q +% x;
    return q;
}

test "tta pure fn: dx tail-tap sign rebuild == C ((d>>30)|K) & ~(K-1)" {
    // d >> 30 在 |d| < 2^31 下只取 -2/-1/0/1 四个象限；逐个象限取代表值 + 两端极值。
    const q30: i32 = 1 << 30;
    const v = [_]i32{
        std.math.minInt(i32), // -2^31        → q = -2
        -q30 - 1, //           → q = -2
        -q30, //               → q = -1
        -1, //                 → q = -1
        0, //                  → q = 0
        q30 - 1, //            → q = 0
        q30, //                → q = 1
        std.math.maxInt(i32), // → q = 1
        -1234567,
        7654321,
    };
    for (v) |d| {
        inline for (.{ 1, 2, 4 }) |K| {
            try testing.expectEqual(dxTailC(d, K), sgnPow2(d, K));
        }
    }
}

test "tta pure fn: qm sign mask update == the three C branches (including the minInt(i32) boundary)" {
    const es = [_]i32{
        std.math.minInt(i32), // 关键：不能靠 `0 -% e` 判号（会自我回绕成负数）
        -2, -1, 0, 1, 2, std.math.maxInt(i32),
    };
    const ds = [_]i32{
        std.math.minInt(i32), -1, 0, 1, std.math.maxInt(i32), 12345, -987654321,
    };
    for (es) |e| {
        for (ds) |d| {
            // 与 filterProcess 内一致：e==0 短路，否则 (dx +% neg) ^ neg
            var got: i32 = 7;
            if (e != 0) {
                const neg = e >> 31;
                for (0..3) |_| got +%= (d +% neg) ^ neg; // 连做 3 次，累积也被覆盖
            }
            var want: i32 = 7;
            for (0..3) |_| want = qmUpdateC(want, d, e);
            try testing.expectEqual(want, got);
        }
    }
}
