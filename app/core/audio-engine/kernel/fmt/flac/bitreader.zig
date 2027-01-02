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
const io = @import("../../io.zig");
const crc = @import("crc.zig");

/// 随机访问源（文件 / 内存）的 peek 窗口容量：按帧大小取整块读入，
/// 避免逐窗口 peek/read（每 16 字节一次）的分摊开销。
/// 回调流保持原有 16 字节小窗口（不放大流式预读）。
const win_rw_cap: usize = 16 * 1024;
const win_seq_cap: usize = 16;

/// CRC 切片表（slicing-by-8）：按 8 字节批量推进 CRC-8 / CRC-16。
/// 表项均由 crc.zig 的逐字节更新函数在 comptime 推出，结果与逐字节完全一致。
/// crc8_slice[k][x] = A^(8*(k+1))(x)，A 为一次字节更新（含零字节后续）；
/// crc16_slice[k][x] = L^k(table[x])，L 为零字节更新。
const crc8_slice: [8 * 256]u8 = blk: {
    @setEvalBranchQuota(100000);
    var t: [8 * 256]u8 = undefined;
    for (0..256) |i| t[i] = crc.crc8Update(0, @intCast(i));
    for (1..8) |k| {
        for (0..256) |i| t[k * 256 + i] = crc.crc8Update(t[(k - 1) * 256 + i], 0);
    }
    break :blk t;
};

const crc16_slice: [8 * 256]u16 = blk: {
    @setEvalBranchQuota(200000);
    var t: [8 * 256]u16 = undefined;
    for (0..256) |i| t[i] = crc.crc16Update(0, @intCast(i));
    for (1..8) |k| {
        for (0..256) |i| t[k * 256 + i] = crc.crc16Update(t[(k - 1) * 256 + i], 0);
    }
    break :blk t;
};

pub const BitReader = struct {
    /// 底层字节流（借用；生命周期由拥有者保证）
    reader: *io.Reader,
    /// 位缓存：低 `bits_avail` 位为未消费位，下一位在 bit `bits_avail-1`（MSB-first）
    cache: u64 = 0,
    /// 缓存中未消费位数（0..64）
    bits_avail: u7 = 0,
    /// 滚动 CRC-8（帧头校验：含 CRC-8 字节后应 == 0）
    crc8: u8 = 0,
    /// 是否继续维护 CRC-8（帧头校验通过后即可关闭，整帧只校 CRC-16）
    crc8_on: bool = true,
    /// 滚动 CRC-16（整帧校验：含 CRC-16 尾部后应 == 0）
    crc16: u16 = 0,
    /// 已计入 CRC 的字节数（懒 CRC：只对已消费的完整字节更新，预取字节不计）
    crc_done: usize = 0,

    /// 已 append 进 cache 的字节总数（其中仅前 `consumedBits()>>3` 字节计入 CRC）
    loaded: usize = 0,
    /// 已从底层 `read`（reader.pos 已前移）的字节数
    drained: usize = 0,

    /// peek 窗口：win[0] 为帧内第 `win_base` 字节（peek 不消费 pos，故需自持一块）。
    /// 尾部多留 8 字节余量，供 fillCache 做固定宽度 8 字节批量装入（多读字节被移位丢弃）。
    win: [win_rw_cap + 8]u8 = undefined,
    win_base: usize = 0,
    win_len: usize = 0,

    pub fn init(reader: *io.Reader) BitReader {
        return .{ .reader = reader };
    }

    /// 重置滚动 CRC（每帧开头调用）
    pub fn resetCrc(self: *BitReader) void {
        self.crc8 = 0;
        self.crc8_on = true;
        self.crc16 = 0;
        self.crc_done = 0;
    }

    /// 把已消费的完整字节（crc_done .. consumedBits>>3）补计入 CRC。
    /// 必须保证这些字节仍在当前 peek 窗口内（窗口在 refill 前会先 flush）。
    pub fn flushCrc(self: *BitReader) void {
        const passed: usize = @intCast(self.consumedBits() >> 3);
        if (passed <= self.crc_done) return;
        const start = self.crc_done - self.win_base;
        const end = passed - self.win_base;
        const bytes = self.win[start..end];
        var c8 = self.crc8;
        var c16 = self.crc16;
        var i: usize = 0;
        const n8 = bytes.len & ~@as(usize, 7);
        if (self.crc8_on) {
            // 8 字节批量：一次查表推进 8 字节（CRC-8 / CRC-16 共用同一批字节）
            while (i < n8) : (i += 8) {
                const b0 = bytes[i];
                const b1 = bytes[i + 1];
                const b2 = bytes[i + 2];
                const b3 = bytes[i + 3];
                const b4 = bytes[i + 4];
                const b5 = bytes[i + 5];
                const b6 = bytes[i + 6];
                const b7 = bytes[i + 7];
                const hi: u8 = @truncate(c16 >> 8);
                const lo: u8 = @truncate(c16);
                c8 = crc8_slice[7 * 256 + @as(usize, c8 ^ b0)] ^
                    crc8_slice[6 * 256 + @as(usize, b1)] ^
                    crc8_slice[5 * 256 + @as(usize, b2)] ^
                    crc8_slice[4 * 256 + @as(usize, b3)] ^
                    crc8_slice[3 * 256 + @as(usize, b4)] ^
                    crc8_slice[2 * 256 + @as(usize, b5)] ^
                    crc8_slice[1 * 256 + @as(usize, b6)] ^
                    crc8_slice[@as(usize, b7)];
                c16 = crc16_slice[7 * 256 + @as(usize, hi ^ b0)] ^
                    crc16_slice[6 * 256 + @as(usize, lo ^ b1)] ^
                    crc16_slice[5 * 256 + @as(usize, b2)] ^
                    crc16_slice[4 * 256 + @as(usize, b3)] ^
                    crc16_slice[3 * 256 + @as(usize, b4)] ^
                    crc16_slice[2 * 256 + @as(usize, b5)] ^
                    crc16_slice[1 * 256 + @as(usize, b6)] ^
                    crc16_slice[@as(usize, b7)];
            }
            while (i < bytes.len) : (i += 1) {
                c8 = crc.crc8Update(c8, bytes[i]);
                c16 = crc.crc16Update(c16, bytes[i]);
            }
        } else {
            // 帧头 CRC-8 已验完：之后只需 CRC-16（减少一半查表）
            while (i < n8) : (i += 8) {
                const b0 = bytes[i];
                const b1 = bytes[i + 1];
                const b2 = bytes[i + 2];
                const b3 = bytes[i + 3];
                const b4 = bytes[i + 4];
                const b5 = bytes[i + 5];
                const b6 = bytes[i + 6];
                const b7 = bytes[i + 7];
                const hi: u8 = @truncate(c16 >> 8);
                const lo: u8 = @truncate(c16);
                c16 = crc16_slice[7 * 256 + @as(usize, hi ^ b0)] ^
                    crc16_slice[6 * 256 + @as(usize, lo ^ b1)] ^
                    crc16_slice[5 * 256 + @as(usize, b2)] ^
                    crc16_slice[4 * 256 + @as(usize, b3)] ^
                    crc16_slice[3 * 256 + @as(usize, b4)] ^
                    crc16_slice[2 * 256 + @as(usize, b5)] ^
                    crc16_slice[1 * 256 + @as(usize, b6)] ^
                    crc16_slice[@as(usize, b7)];
            }
            while (i < bytes.len) : (i += 1) {
                c16 = crc.crc16Update(c16, bytes[i]);
            }
        }
        self.crc8 = c8;
        self.crc16 = c16;
        self.crc_done = passed;
    }

    /// (1<<n)-1 掩码表（comptime；n∈0..64，n=64 为全 1）
    pub const MASKS: [65]u64 = blk: {
        var m: [65]u64 = undefined;
        for (0..64) |i| m[i] = (@as(u64, 1) << @intCast(i)) - 1;
        m[64] = ~@as(u64, 0);
        break :blk m;
    };

    /// 已消费位数（loaded*8 − 缓存中未消费位）
    inline fn consumedBits(self: *const BitReader) u64 {
        return @as(u64, self.loaded) * 8 - self.bits_avail;
    }

    inline fn consumeBits(self: *BitReader, n: u7) void {
        self.bits_avail -= n;
    }

    /// 用 `read` 把底层 `pos` 推进到 target 字节（数据已在 peek 缓冲/前瞻缓存中，无新 I/O）。
    /// 随机访问源（文件 / 内存）：pos 是纯逻辑偏移，直接 seek 前进（零拷贝、零系统调用）；
    /// 回调流：保持 read 逐段消费，语义与旧实现完全一致。
    fn drainTo(self: *BitReader, target: usize) Error!void {
        if (self.reader.kind != .callback) {
            if (self.drained >= target) return;
            try self.reader.seek(@intCast(target - self.drained), .current);
            self.drained = target;
            return;
        }
        while (self.drained < target) {
            var scratch: [16]u8 = undefined;
            const want: usize = @min(target - self.drained, scratch.len);
            const n = try self.reader.read(scratch[0..want]);
            if (n == 0) return error.Corrupt;
            self.drained += n;
        }
    }

    /// 补齐 peek 窗口（窗口耗尽时先 flush 旧窗口 CRC，再取下一段数据）。
    fn refillWin(self: *BitReader) Error!void {
        self.flushCrc(); // 旧窗口即将失效，先把已消费字节计入 CRC
        const passed: usize = @intCast(self.consumedBits() >> 3);
        if (self.reader.kind == .callback) {
            // 流式源：保持 16 字节小窗口 + read 推进 pos（不放大预读幅度）
            try self.drainTo(passed);
            const n = try self.reader.peek(self.win[0..win_seq_cap]);
            self.win_base = passed; // 新窗口起点 = 已消费字节（已 drain 到此处）
            const len: usize = @min(n, win_seq_cap);
            self.win_len = len;
            @memset(self.win[len .. len + 8], 0);
        } else {
            // 随机访问源：按绝对偏移批量读入整块窗口，reader.pos 只在 drain 时推进。
            // 预读字节不消耗、不计入 CRC（懒 CRC 仅按已消费字节推进）。
            const base_abs: u64 = self.reader.pos - @as(u64, self.drained);
            const n = try self.reader.readAt(self.win[0..win_rw_cap], base_abs + @as(u64, passed));
            self.win_base = passed;
            const len: usize = @min(n, win_rw_cap);
            self.win_len = len;
            @memset(self.win[len .. len + 8], 0);
        }
    }

    /// 热路径内联快路径：窗口内尚有整 8 字节余量时直接装入缓存（无 refill/错误路径）；
    /// 否则退回完整 fillCacheSlow。返回本次加载字节数（0 = 截断/窗口无数据）。
    pub inline fn fillCacheFast(self: *BitReader) Error!usize {
        const idx: usize = self.loaded - self.win_base;
        if (self.win_len >= 8 and idx + 8 <= self.win_len) {
            const room_bits: usize = 64 - @as(usize, self.bits_avail);
            const room_bytes: usize = room_bits >> 3;
            const can: usize = @min(room_bytes, 8);
            if (can == 0) return 0;
            const p: *align(1) const u64 = @ptrCast(&self.win[idx]);
            const raw: u64 = @byteSwap(p.*) >> @intCast((8 - can) * 8);
            if (can == 8) {
                self.cache = raw;
            } else {
                self.cache = (self.cache << @intCast(can * 8)) | raw;
            }
            self.bits_avail += @intCast(can * 8);
            self.loaded += can;
            return can;
        }
        return self.fillCacheSlow();
    }

    /// 把当前缓存补到至少 `need` 位（不足且无更多字节 → error.Corrupt）。
    pub fn fillTo(self: *BitReader, need: u7) Error!void {
        while (self.bits_avail < need) {
            if (try self.fillCacheFast() == 0) return error.Corrupt;
        }
    }

    /// 把 `self.win` 中 [loaded-win_base, win_len) 的可用字节批量塞进 cache，
    /// 直至 cache 满 64 位 / 窗口用尽（预取；CRC 在消费时按字节补计入）。
    /// 返回本次加载的字节数（0 = 截断/窗口无数据）。
    fn fillCacheSlow(self: *BitReader) Error!usize {
        // 注意：`win_len == 0` 表示"尚未 refill 过"（或上次 peek 为 0）。
        if (self.win_len == 0 or self.loaded - self.win_base >= self.win_len) {
            try self.refillWin();
        }
        const idx: usize = self.loaded - self.win_base;
        const avail_total: usize = self.win_len;
        if (idx >= avail_total) return 0; // 截断（EOF 由调用方按 bits_avail 判断）
        const avail_bytes: usize = avail_total - idx;
        const room_bits: usize = (64 -| @as(usize, self.bits_avail));
        const room_bytes: usize = room_bits >> 3;
        const can: usize = @min(@min(avail_bytes, room_bytes), 8);
        if (can == 0) return 0;
        // 固定宽度读取 8 字节（大端），多读的尾部字节由右移丢弃；窗口尾部有 8 字节余量
        const p: *align(1) const u64 = @ptrCast(&self.win[idx]);
        const raw: u64 = @byteSwap(p.*) >> @intCast((8 - can) * 8);
        if (can == 8) {
            // 仅当 bits_avail == 0 时才会一次装 8 字节；移位 64 位非法，直接覆盖
            self.cache = raw;
        } else {
            self.cache = (self.cache << @intCast(can * 8)) | raw;
        }
        self.bits_avail += @intCast(can * 8);
        self.loaded += can;
        return can;
    }

    /// 把位游标已消费的字节推进底层 `reader.pos`（帧末/错误路径调用）。
    /// 预读但未消费的字节仍留在底层流中（peek 不消费），不预读下一帧。
    pub fn drain(self: *BitReader) Error!void {
        try self.drainTo(@intCast(self.consumedBits() >> 3));
    }

    /// 读取 n 位（0..=32），MSB-first 组装为无符号整数。
    /// 流截断（不足 n 位）→ error.Corrupt。
    pub inline fn readBits(self: *BitReader, n: u6) Error!u32 {
        if (n == 0) return 0;
        if (n > 32) return error.Corrupt;

        if (n > self.bits_avail) {
            // 首次 refill 后仍不足 → 重复补到够（最多一次 reload 就足够 n ≤ 32）
            while (self.bits_avail < n) {
                if (try self.fillCacheFast() == 0) return error.Corrupt;
                if (self.bits_avail >= n) break;
            }
        }
        self.bits_avail -= n;
        const sh: u6 = @intCast(self.bits_avail); // 消费后 ≤ 63
        return @intCast((self.cache >> sh) & MASKS[n]);
    }

    /// 读取 1 位（Huffman / unary 高频路径）
    pub inline fn readBit(self: *BitReader) Error!u1 {
        if (self.bits_avail == 0) {
            if (try self.fillCacheFast() == 0) return error.Corrupt;
        }
        self.bits_avail -= 1;
        const sh: u6 = @intCast(self.bits_avail); // 消费后 ≤ 63
        return @intCast((self.cache >> sh) & 1);
    }

    /// 读取 n 位（1..=32）并符号扩展为 i32（warm-up / LPC 系数用）
    pub fn readBitsSigned(self: *BitReader, n: u6) Error!i32 {
        if (n == 0) return 0;
        const v = try self.readBits(n);
        const shift: u5 = @intCast(32 - n); // 1..=32 → 0..=31
        return @as(i32, @bitCast(v << shift)) >> shift;
    }

    /// 读取 n 位（1..=64）并符号扩展为 i64（33 位子帧样本用）。
    /// n ≤ 32 复用 32 位路径，避免位组合冗余。
    pub fn readBitsSigned64(self: *BitReader, n: u8) Error!i64 {
        if (n == 0) return 0;
        if (n <= 32) return @as(i64, try self.readBitsSigned(@intCast(n)));
        // 高 n-32 位 + 低 32 位拼接后统一符号扩展
        const hi: u32 = try self.readBits(@intCast(n - 32));
        const lo: u32 = try self.readBits(32);
        const v: u64 = (@as(u64, hi) << 32) | lo;
        const shift: u6 = @intCast(@as(u8, 64) - n); // 33..=64 → 31..=0
        return @as(i64, @bitCast(v << shift)) >> shift;
    }

    /// unary 编码：逐位读取直到出现 stop 位，返回 stop 之前的位数。
    /// 与 验收基准 `get_unary` 语义一致：max 位内未遇 stop 时返回 max，
    /// 是否非法由调用方按上下文校验（wasted bits ≤ 30 等）。
    pub fn readUnary(self: *BitReader, stop: u1, max: u8) Error!u8 {
        var count: u8 = 0;
        while (count < max) : (count += 1) {
            if (try self.readBit() == stop) break;
        }
        return count;
    }

    /// 批量数一元前缀（stop=1）：在 **u64 位缓存**内一次数出前导零，缓存不足时补字节
    /// （懒 CRC：未消费字节不计）。返回首个 1 之前的 0 个数；超过 `max` 时返回 >max 的
    /// 计数（由调用方判 Corrupt）。Rice 残差热路径专用。
    pub inline fn readUnary1(self: *BitReader, max: u32) Error!u32 {
        var count: u32 = 0;
        while (true) {
            if (self.bits_avail == 0) {
                const can = try self.fillCacheFast();
                if (can == 0) return error.Corrupt;
            }
            const avail: u7 = self.bits_avail;
            const bits: u64 = self.cache & MASKS[avail];
            if (bits == 0) {
                count +%= @intCast(avail);
                self.bits_avail = 0;
                if (count > max) return count;
                continue;
            }
            const hb: u8 = @intCast(63 - @as(u32, @clz(bits))); // 首个被读到的 1（最高置位）
            count += @as(u32, @intCast(avail)) - 1 - hb;
            self.bits_avail = @intCast(hb); // 消费 0…0 + 停止位，余下 hb 位
            return count;
        }
    }

    /// FLAC 帧号 / 样本号 UTF-8 变长整数（RFC 3629）。
    /// 非法首字节（0xFE/0xFF 开头）或非法续字节 → error.Corrupt。
    pub fn readUtf8(self: *BitReader) Error!u64 {
        const first = try self.readBits(8);
        var value: u64 = undefined;
        var nbytes: u8 = undefined;
        if (first & 0x80 == 0) {
            value = first;
            nbytes = 1;
        } else if (first & 0xE0 == 0xC0) {
            value = first & 0x1F;
            nbytes = 2;
        } else if (first & 0xF0 == 0xE0) {
            value = first & 0x0F;
            nbytes = 3;
        } else if (first & 0xF8 == 0xF0) {
            value = first & 0x07;
            nbytes = 4;
        } else if (first & 0xFC == 0xF8) {
            value = first & 0x03;
            nbytes = 5;
        } else if (first & 0xFE == 0xFC) {
            value = first & 0x01;
            nbytes = 6;
        } else {
            return error.Corrupt;
        }
        for (0..nbytes - 1) |_| {
            const b = try self.readBits(8);
            if (b & 0xC0 != 0x80) return error.Corrupt;
            value = (value << 6) | (b & 0x3F);
        }
        return value;
    }

    /// 丢弃缓存中不足一个字节的位，对齐到下一字节边界。
    /// 这些位属于当前字节（该字节载入时已计入 CRC），只把游标补到字节边界。
    pub fn alignToByte(self: *BitReader) void {
        self.bits_avail -= self.bits_avail & 7;
    }

    /// 剩余可读位数估算（基于 reader.size 与已消费字节数，含缓存位）。
    /// 供帧循环开头的"是否还剩完整帧"检查。
    pub fn remainingBits(self: *BitReader) Error!u64 {
        const total = try self.reader.size();
        // reader.pos 在帧内只在 drain 时前移：还原帧起点 + 已消费字节 = 逻辑位游标位置
        const consumed_bytes: u64 = self.consumedBits() >> 3;
        const pos_effective = self.reader.pos - self.drained + consumed_bytes;
        return (total -| pos_effective) * 8 + (self.bits_avail & 7);
    }
};

// ---------------------------------------------------------------------------
// 测试
// ---------------------------------------------------------------------------

const testing = std.testing;

test "bitreader: MSB-first bit order + cross-byte reads" {
    // 0xB1 = 0b10110001, 0x6C = 0b01101100
    var r = io.Reader.openMem(&.{ 0xB1, 0x6C });
    var br = BitReader.init(&r);
    try testing.expectEqual(@as(u32, 0b101), try br.readBits(3));
    try testing.expectEqual(@as(u32, 0b10001), try br.readBits(5));
    try testing.expectEqual(@as(u32, 0b01101100), try br.readBits(8));
    try testing.expectError(error.Corrupt, br.readBit()); // 越界 → Corrupt
}

test "bitreader: readBitsSigned sign extension" {
    // 0x87 = 0b1000 0111
    var r = io.Reader.openMem(&.{0x87});
    var br = BitReader.init(&r);
    try testing.expectEqual(@as(i32, -8), try br.readBitsSigned(4)); // 0b1000
    try testing.expectEqual(@as(i32, 7), try br.readBitsSigned(4)); // 0b0111
    // 全 32 位：0xFFFFFFFF → -1
    var r32 = io.Reader.openMem(&.{ 0xFF, 0xFF, 0xFF, 0xFF });
    var br32 = BitReader.init(&r32);
    try testing.expectEqual(@as(i32, -1), try br32.readBitsSigned(32));
}

test "bitreader: readBitsSigned64 33/64-bit sign extension" {
    // 33 位：0x1_0000_0000 → 最高位为 1 → -4294967296
    var r1 = io.Reader.openMem(&.{ 0x80, 0x00, 0x00, 0x00, 0x00 });
    var br1 = BitReader.init(&r1);
    try testing.expectEqual(@as(i64, -4294967296), try br1.readBitsSigned64(33));
    // 33 位：0x0_FFFF_FFFF → 2147483647 上界内
    var r2 = io.Reader.openMem(&.{ 0x7F, 0xFF, 0xFF, 0xFF, 0xFF });
    var br2 = BitReader.init(&r2);
    try testing.expectEqual(@as(i64, 4294967295), try br2.readBitsSigned64(33));
    // 64 位：全 1 → -1
    var r3 = io.Reader.openMem(&.{ 0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF });
    var br3 = BitReader.init(&r3);
    try testing.expectEqual(@as(i64, -1), try br3.readBitsSigned64(64));
    // ≤32 位路径等价于 readBitsSigned
    var r4 = io.Reader.openMem(&.{0xA5});
    var br4 = BitReader.init(&r4);
    try testing.expectEqual(@as(i64, -91), try br4.readBitsSigned64(8)); // 0xA5
}

test "bitreader: readUnary semantics (bit count before stop)" {
    // 0x2C = 0b0010 1100
    var r = io.Reader.openMem(&.{0x2C});
    var br = BitReader.init(&r);
    try testing.expectEqual(@as(u8, 2), try br.readUnary(1, 8)); // 00 1 → 2
    try testing.expectEqual(@as(u8, 1), try br.readUnary(1, 8)); // 0 1 → 1
    try testing.expectEqual(@as(u8, 0), try br.readUnary(1, 8)); // 1 → 0
    // 全 0 流：max 内未遇 stop → 返回 max
    var r0 = io.Reader.openMem(&.{0x00});
    var br0 = BitReader.init(&r0);
    try testing.expectEqual(@as(u8, 5), try br0.readUnary(1, 5));
}

test "bitreader: readUnary1 long cross-byte prefix (u64 cache)" {
    // 0x00 0x00 0x00 0x01 = 23 个 0 后 1，再 8 个 0
    var r = io.Reader.openMem(&.{ 0x00, 0x00, 0x01, 0x00 });
    var br = BitReader.init(&r);
    try testing.expectEqual(@as(u32, 23), try br.readUnary1(63));
    // 停位后剩 8 位，读满后 EOF
    try testing.expectEqual(@as(u32, 0), try br.readBit());
    try testing.expectEqual(@as(u32, 0), try br.readBits(7));
    try testing.expectError(error.Corrupt, br.readBit());
}

test "bitreader: readUtf8 length boundaries" {
    // 1 字节：0x7F
    try expectUtf8(&.{0x7F}, 0x7F);
    // 2 字节：0x80 → C2 80；0x7FF → DF BF
    try expectUtf8(&.{ 0xC2, 0x80 }, 0x80);
    try expectUtf8(&.{ 0xDF, 0xBF }, 0x7FF);
    // 3 字节：0xFFFF → EF BF BF
    try expectUtf8(&.{ 0xEF, 0xBF, 0xBF }, 0xFFFF);
    // 4 字节：0x10000 → F0 90 80 80
    try expectUtf8(&.{ 0xF0, 0x90, 0x80, 0x80 }, 0x10000);
    // 5 字节：0x200000 → F8 88 80 80 80
    try expectUtf8(&.{ 0xF8, 0x88, 0x80, 0x80, 0x80 }, 0x200000);
    // 6 字节：0x4000000 → FC 84 80 80 80 80
    try expectUtf8(&.{ 0xFC, 0x84, 0x80, 0x80, 0x80, 0x80 }, 0x4000000);
}

test "bitreader: readUtf8 invalid input -> Corrupt" {
    // 0xFF 开头非法
    var r1 = io.Reader.openMem(&.{ 0xFF, 0x80 });
    var br1 = BitReader.init(&r1);
    try testing.expectError(error.Corrupt, br1.readUtf8());
    // 续字节非 10xxxxxx
    var r2 = io.Reader.openMem(&.{ 0xC2, 0x00 });
    var br2 = BitReader.init(&r2);
    try testing.expectError(error.Corrupt, br2.readUtf8());
    // 截断（声明 2 字节但只有 1 字节）
    var r3 = io.Reader.openMem(&.{0xC2});
    var br3 = BitReader.init(&r3);
    try testing.expectError(error.Corrupt, br3.readUtf8());
}

test "bitreader: alignToByte drops trailing residual bits" {
    // 0xF5 = 0b1111 0101
    var r = io.Reader.openMem(&.{ 0xF5, 0xA5 });
    var br = BitReader.init(&r);
    try testing.expectEqual(@as(u32, 0b111), try br.readBits(3));
    br.alignToByte();
    try testing.expectEqual(@as(u32, 0xA5), try br.readBits(8));
    try br.drain();
    try testing.expectEqual(@as(u64, 2), r.pos);
}

test "bitreader: frame header CRC-8 checks to 0" {
    const hdr = "hdr";
    var data: [hdr.len + 1]u8 = undefined;
    @memcpy(data[0..hdr.len], hdr);
    data[hdr.len] = crc.crc8(hdr);
    var r = io.Reader.openMem(&data);
    var br = BitReader.init(&r);
    // 不整齐的位宽读完全部 4 字节（7+9+11+5 = 32 位）
    _ = try br.readBits(7);
    _ = try br.readBits(9);
    _ = try br.readBits(11);
    _ = try br.readBits(5);
    br.flushCrc();
    try testing.expectEqual(@as(u8, 0), br.crc8);
}

test "bitreader: whole-frame CRC-16 is 0 and never reads into the next frame" {
    const body = "frame-body-with-subframes-and-padding";
    var tail: [3]u8 = .{ 0x11, 0x22, 0x33 }; // 下一帧开头（不应被读入）
    var data: [body.len + 2 + tail.len]u8 = undefined;
    @memcpy(data[0..body.len], body);
    std.mem.writeInt(u16, data[body.len..][0..2], crc.crc16(body), .big);
    @memcpy(data[body.len + 2 ..], &tail);

    var r = io.Reader.openMem(&data);
    var br = BitReader.init(&r);
    // 混合位宽读 body，尾部留 3 位模拟 subframe 尾的 padding
    var consumed: usize = 0;
    const total_bits: usize = body.len * 8;
    while (total_bits - consumed > 3) {
        const take: u6 = @intCast(@min(@as(usize, 7), total_bits - consumed - 3));
        _ = try br.readBits(take);
        consumed += take;
    }
    br.alignToByte(); // 丢弃 3 位 padding
    _ = try br.readBits(16); // CRC-16
    br.flushCrc();
    try testing.expectEqual(@as(u16, 0), br.crc16);
    try br.drain(); // 帧末把消费字节推进 pos
    // 关键：恰好读入帧内字节，未预读下一帧
    try testing.expectEqual(@as(usize, body.len + 2), r.pos);
}

test "bitreader: lazy CRC excludes prefetched next-frame bytes" {
    // 首帧：4 字节 body + CRC-16；随后是下一帧数据
    const body = [_]u8{ 0xDE, 0xAD, 0xBE, 0xEF };
    var data: [body.len + 2 + 8]u8 = undefined;
    @memcpy(data[0..body.len], &body);
    std.mem.writeInt(u16, data[body.len..][0..2], crc.crc16(&body), .big);
    @memset(data[body.len + 2 ..], 0xAA); // 下一帧（若被计入 CRC 将非 0）
    var r = io.Reader.openMem(&data);
    var br = BitReader.init(&r);
    _ = try br.readBits(32); // body
    br.alignToByte();
    _ = try br.readBits(16); // CRC-16
    br.flushCrc();
    try testing.expectEqual(@as(u16, 0), br.crc16);
    try br.drain();
    try testing.expectEqual(@as(usize, body.len + 2), r.pos);
}

/// 辅助：以整字节喂入并断言 readUtf8 结果
fn expectUtf8(bytes: []const u8, expected: u64) !void {
    var r = io.Reader.openMem(bytes);
    var br = BitReader.init(&r);
    try testing.expectEqual(expected, try br.readUtf8());
}
