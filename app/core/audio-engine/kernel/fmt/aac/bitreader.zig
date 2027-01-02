// ArchoeraMvsync Audio Framework
// Copyright (C) 2026 Archoera && BetaStudio2
// SPDX-License-Identifier: AGPL-3.0-or-later
// EraSync — ArchoeraMvsync 自研音频内核

const std = @import("std");
const Error = @import("../../error.zig").Error;

pub const BitReader = struct {
    data: []const u8,
    /// 已消费位数（字节内偏移 = bit_pos & 7）
    bit_pos: usize = 0,

    pub fn init(data: []const u8) BitReader {
        return .{ .data = data };
    }

    pub fn remainingBits(self: *const BitReader) usize {
        if (self.bit_pos >= self.data.len * 8) return 0;
        return self.data.len * 8 - self.bit_pos;
    }

    /// 从 byte_pos 起大端加载 8 字节（尾部不足则右补 0 对齐最高位）。
    inline fn loadWord(data: []const u8, byte_pos: usize) u64 {
        if (byte_pos + 8 <= data.len) {
            return std.mem.readInt(u64, data[byte_pos..][0..8], .big);
        }
        var v: u64 = 0;
        var i: usize = 0;
        while (i < 8 and byte_pos + i < data.len) : (i += 1) {
            v = (v << 8) | data[byte_pos + i];
        }
        const sh: u6 = @intCast((8 - i) * 8);
        return v << sh;
    }

    /// 读取 n 位（0..=32），MSB-first 组装为无符号整数。剩余不足 → error.Corrupt。
    /// 一次 8 字节窗口加载 + 移位取位（替代逐字节循环）。
    pub inline fn readBits(self: *BitReader, n: u6) Error!u32 {
        if (n == 0) return 0;
        if (self.bit_pos + n > self.data.len * 8) return error.Corrupt;
        const byte_pos = self.bit_pos >> 3;
        const bit_off: u6 = @intCast(self.bit_pos & 7);
        const word = loadWord(self.data, byte_pos);
        const aligned: u64 = word << bit_off;
        const rsh: u6 = @intCast(@as(u7, 64) - n);
        const out: u32 = @truncate(aligned >> rsh);
        self.bit_pos += n;
        return out;
    }

    /// 查看 n 位（1..=32）但不消耗。
    pub inline fn showBits(self: *BitReader, n: u6) Error!u32 {
        const saved = self.bit_pos;
        const v = try self.readBits(n);
        self.bit_pos = saved;
        return v;
    }

    /// 跳过 n 位（越界 → error.Corrupt）。
    pub inline fn skipBits(self: *BitReader, n: u32) Error!void {
        if (self.bit_pos + n > self.data.len * 8) return error.Corrupt;
        self.bit_pos += n;
    }

    pub inline fn alignToByte(self: *BitReader) void {
        self.bit_pos = (self.bit_pos + 7) & ~@as(usize, 7);
    }

    pub fn byteAligned(self: *const BitReader) bool {
        return self.bit_pos % 8 == 0;
    }
};

/// 非规范序 Huffman 码表的精确匹配解码器。
/// 条目按 (bits, code) 升序整理；规范表走前缀查表（未命中再逐长度判定），
/// 非规范表逐位累积并按当前长度二分查找。
pub const Vlc = struct {
    pub const Entry = packed struct { code: u32, bits: u8, sym: u16 };

    /// 容量上限：scalefactor 121 / 最大频谱码本 289
    pub const max_entries = 289;

    /// 前缀查表位宽：取码流最高 fast_bits 位直接索引，命中即 O(1) 出符号。
    /// 权衡：10 位 → 单表 2^10×4 = 4KB（Aac 内 12 张表共约 48KB，配合 SBR 输出缓冲
    /// 移入 Sbr 堆对象后仍低于结构上限），按 Kraft 权重覆盖 scalefactor 99.4%、
    /// 频谱码本 97.1%~100%（8 位时为 77.7%~98%，尤其 ESC 码本与 10/11 码本长码
    /// 回退占比高）；更长码字回退逐长度判定（从 fast_bits+1 起，次数已大幅缩短）。
    pub const fast_bits = 10;
    /// 表项数
    pub const fast_size = 1 << fast_bits;
    /// 表项打包：低 16 位 = 符号值，高 16 位 = 码长（1..fast_bits；0 表示未命中）。
    /// 直接存符号值，命中路径无需再经 entries 二次载入（去掉一级串行依赖）；
    /// 长度置于高位使「右移判零并取长度」与「低 16 位取符号」各一条指令完成。
    pub const fast_len_shift: u5 = 16;

    entries: [max_entries]Entry = undefined,
    /// 前缀查表：按码字最高 fast_bits 位索引（build 填充；仅 fast_ok 时读取）
    fast: [fast_size]u32 = undefined,
    /// start[len]/count[len]：长度为 len 的码在 entries 中的区间（len 0 未用）
    start: [20]u16 = @splat(0),
    count: [20]u16 = @splat(0),
    /// 规范 Huffman 每长度首码（canonical first code）；canonical=true 时用于 O(1)/长度解码
    first_code: [20]u32 = @splat(0),
    canonical: bool = false,
    /// 前缀查表可用（canonical 且全部短码的码值与下标都能装入表项时置 true）
    fast_ok: bool = false,
    max_len: u8 = 0,
    size: u16 = 0,

    /// 由平行数组构建（codes[k]/bits[k] → symbols[k]，symbols 为 null 时取索引 k）。
    /// codes 元素 u16/u32 均可；bits[k]==0 的占位项跳过。构建后须保证前缀无歧义（测试覆盖）。
    pub fn build(
        self: *Vlc,
        codes: anytype,
        bits: []const u8,
        symbols: ?[]const u16,
    ) void {
        std.debug.assert(codes.len == bits.len and codes.len <= max_entries);
        std.debug.assert(symbols == null or symbols.?.len == codes.len);
        self.size = 0;
        self.max_len = 0;
        for (codes, bits, 0..) |c_in, b, k| {
            if (b == 0) continue; // FFmpeg 表允许 0 位占位项（未使用符号）
            const c: u32 = c_in;
            std.debug.assert(b <= 19);
            self.entries[self.size] = .{
                .code = c,
                .bits = b,
                .sym = if (symbols) |s| s[k] else @intCast(k),
            };
            self.size += 1;
            if (b > self.max_len) self.max_len = b;
        }
        // 插入排序：(bits, code) 升序
        var i: u16 = 1;
        while (i < self.size) : (i += 1) {
            const e = self.entries[i];
            var j: u16 = i;
            while (j > 0) {
                const p = self.entries[j - 1];
                const less = p.bits < e.bits or (p.bits == e.bits and p.code < e.code);
                if (less) break;
                self.entries[j] = p;
                j -= 1;
            }
            self.entries[j] = e;
        }
        // 按长度分组：先计数，再前缀和
        @memset(&self.start, 0);
        @memset(&self.count, 0);
        for (self.entries[0..self.size]) |e| self.count[e.bits] += 1;
        var acc: u16 = 0;
        var len: usize = 0;
        while (len <= 19) : (len += 1) {
            self.start[len] = acc;
            acc += self.count[len];
        }

        // 规范首码 + 判定：若每长度码值连续且满足 canonical 递推，则可用 O(1)/长度解码
        @memset(&self.first_code, 0);
        var expected: u32 = 0;
        var is_canon = true;
        len = 1;
        while (len <= 19) : (len += 1) {
            self.first_code[len] = expected;
            const cnt = self.count[len];
            if (cnt != 0) {
                const s = self.start[len];
                if (self.entries[s].code != expected or
                    self.entries[s + cnt - 1].code != expected + cnt - 1)
                {
                    is_canon = false;
                }
            }
            expected = (expected + cnt) << 1;
        }
        self.canonical = is_canon;

        // 前缀查表：把长度 ≤ fast_bits 的码字展开到 2^fast_bits 个槽位（槽位 = 码字高位前缀，
        // 长度 L 的码占 2^(fast_bits-L) 个连续槽位）。按长度从短到长填充、已占用槽位保留，
        // 与 decode 逐长度从短到长的命中顺序一致（前缀无歧义的正常表不会冲突）。
        // 非规范表、或码值越界时停用表（decode 回退逐长度循环，语义不变）。
        @memset(&self.fast, 0);
        self.fast_ok = false;
        if (!is_canon or self.max_len == 0) return;
        var ok = true;
        var flen: usize = 1;
        while (flen <= fast_bits) : (flen += 1) {
            const cnt = self.count[flen];
            if (cnt == 0) continue;
            const sh: u6 = @intCast(fast_bits - flen);
            const span: usize = @as(usize, 1) << sh;
            const code_limit: u32 = @as(u32, 1) << @intCast(flen);
            const s = self.start[flen];
            var k: usize = 0;
            while (k < cnt) : (k += 1) {
                const e = self.entries[s + k];
                if (e.code >= code_limit) {
                    ok = false;
                    break;
                }
                const packed_e: u32 = (@as(u32, @intCast(flen)) << fast_len_shift) | @as(u32, e.sym);
                const base: usize = @as(usize, e.code) << sh;
                var j: usize = 0;
                while (j < span) : (j += 1) {
                    if (self.fast[base + j] == 0) self.fast[base + j] = packed_e;
                }
            }
            if (!ok) break;
        }
        if (!ok) {
            @memset(&self.fast, 0);
            return;
        }
        self.fast_ok = true;
    }

    /// 解码一个符号。无匹配/越界 → error.Corrupt。
    /// 规范表走 O(1) 前缀查表（一次 8 字节窗口加载取最高 fast_bits 位索引），
    /// 未命中（长码）或尾部不足时从 fast_bits+1 起逐长度判定；非规范表退回二分（语义一致）。
    pub fn decode(self: *const Vlc, br: *BitReader) Error!u16 {
        if (self.canonical) {
            const max_len = self.max_len;
            if (max_len == 0) return error.Corrupt;
            const bp = br.bit_pos;
            const total = br.data.len * 8;
            // 剩余 0 位：与逐位读入一致（不消耗、直接 Corrupt）
            if (bp >= total) return error.Corrupt;
            const byte_pos = bp >> 3;
            const off: u6 = @intCast(bp & 7);
            // 一次大端 8 字节窗口加载（尾部不足按 0 补齐），最高位对齐到 bp；
            // 距末尾 ≥8 字节时等价于 readInt(u64)，与逐位累积完全一致。
            const window: u64 = BitReader.loadWord(br.data, byte_pos) << off;
            const rem = total - bp;
            const tail = byte_pos + 8 > br.data.len;
            const has_table = self.fast_ok;

            if (has_table) {
                const idx: usize = @intCast(window >> (64 - fast_bits));
                const e = self.fast[idx];
                const flen: u32 = e >> fast_len_shift;
                // flen==0 = 未命中（长码）；尾部不足时仅接受能完整落在剩余位内的命中
                if (flen != 0 and @as(usize, flen) <= rem) {
                    br.bit_pos = bp + @as(usize, flen);
                    return @truncate(e);
                }
            }
            // 逐长度 canonical 判定：表命中失败说明长度 ≤ fast_bits 的码均不匹配，
            // 启用表时从 fast_bits+1 起即可；limit 截断到剩余位数，保证尾部
            // 读尽的失败点与逐位读入一致。
            const bits: u32 = @truncate(window >> @intCast(@as(u8, 64) - max_len));
            const limit: usize = @min(@as(usize, max_len), rem);
            var len: usize = if (has_table) fast_bits + 1 else 1;
            while (len <= limit) : (len += 1) {
                const cnt = self.count[len];
                if (cnt != 0) {
                    const acc: u32 = bits >> @intCast(@as(usize, max_len) - len);
                    const fc = self.first_code[len];
                    if (acc >= fc and acc < fc + cnt) {
                        br.bit_pos = bp + len;
                        return self.entries[self.start[len] + @as(u16, @intCast(acc - fc))].sym;
                    }
                }
            }
            // 尾部（不足 8 字节窗口）失败时按原逐位路径的消耗口径推进到读尽处；
            // 窗口充足时的失败不消耗（与原快路径一致）。
            if (tail) br.bit_pos = bp + limit;
            return error.Corrupt;
        }
        // 非规范表兜底（保留原二分实现）
        var acc: u32 = 0;
        var len: usize = 1;
        while (len <= self.max_len) : (len += 1) {
            const bit = try br.readBits(1);
            acc = (acc << 1) | bit;
            const s = self.start[len];
            const e = s + self.count[len];
            var lo = s;
            var hi = e;
            while (lo < hi) {
                const mid = (lo + hi) / 2;
                if (self.entries[mid].code < acc) lo = mid + 1 else hi = mid;
            }
            if (lo < e and self.entries[lo].code == acc) return self.entries[lo].sym;
        }
        return error.Corrupt;
    }
};

// ---------------- 测试 ----------------

const h = @import("huffman_tables.zig");
const t = @import("tables.zig");

fn bitPattern(comptime code: u32, comptime len: u6) []const u1 {
    comptime var out: [len]u1 = undefined;
    comptime var k = 0;
    comptime while (k < len) : (k += 1) {
        out[len - 1 - k] = @intCast((code >> k) & 1);
    };
    return &out;
}

test "bitReader basics" {
    var br = BitReader.init(&.{ 0b1011_0010, 0b0100_0000 });
    try std.testing.expectEqual(@as(u32, 0b101), try br.readBits(3));
    try std.testing.expectEqual(@as(u32, 0b100100), try br.showBits(6)); // 剩余 6 位
    try std.testing.expectEqual(@as(u32, 0b100100), try br.showBits(6)); // 不消耗
    try std.testing.expectEqual(@as(u32, 0), try br.readBits(0));
    br.alignToByte();
    try std.testing.expectEqual(@as(usize, 8), br.bit_pos);
    try std.testing.expectEqual(@as(u32, 0b01), try br.readBits(2));
}

test "vlc build and decode (scalefactor table)" {
    var vlc: Vlc = .{};
    vlc.build(&h.scalefactor_code, &h.scalefactor_bits, null);
    // 已知锚点：code=0x00000 len=1 是符号 60（SCALE_DIFF_ZERO，最常见）
    var buf: [4]u8 = .{ 0, 0, 0, 0 };
    var br = BitReader.init(&buf); // 全 0 → 首 1 位 0 → 符号 60
    try std.testing.expectEqual(@as(u16, 60), try vlc.decode(&br));
}

test "vlc decode round trip: encode every symbol of the table and read back" {
    var vlc: Vlc = .{};
    vlc.build(&h.scalefactor_code, &h.scalefactor_bits, null);

    for (h.scalefactor_code, h.scalefactor_bits, 0..) |c, b, sym| {
        if (b == 0) continue;
        var bytes: [4]u8 = .{ 0, 0, 0, 0 };
        // 写入 MSB-first 位模式
        var pos: usize = 0;
        var k: u5 = @intCast(b);
        while (k > 0) {
            k -= 1;
            const bit: u1 = @intCast((c >> k) & 1);
            if (bit == 1) bytes[pos >> 3] |= @as(u8, 1) << @intCast(7 - (pos & 7));
            pos += 1;
        }
        var br = BitReader.init(&bytes);
        try std.testing.expectEqual(@as(u16, @intCast(sym)), try vlc.decode(&br));
        try std.testing.expectEqual(@as(usize, b), br.bit_pos);
    }
}

test "spectral codebook round trip (book 11 sample)" {
    var vlc: Vlc = .{};
    vlc.build(h.spectral_codes[10], h.spectral_bits[10], h.spectral_idx[10]);
    var checked: usize = 0;
    for (h.spectral_codes[10], h.spectral_bits[10], h.spectral_idx[10], 0..) |c, b, s, k| {
        if (b == 0 or (k % 17 != 0)) continue; // 抽样
        var bytes: [4]u8 = .{ 0, 0, 0, 0 };
        var pos: usize = 0;
        var kk: u5 = @intCast(b);
        while (kk > 0) {
            kk -= 1;
            const cw: u32 = c;
            const bit: u1 = @intCast((cw >> kk) & 1);
            if (bit == 1) bytes[pos >> 3] |= @as(u8, 1) << @intCast(7 - (pos & 7));
            pos += 1;
        }
        var br = BitReader.init(&bytes);
        try std.testing.expectEqual(s, try vlc.decode(&br));
        checked += 1;
    }
    try std.testing.expect(checked >= 15);
}

/// 对拍参照：逐位读入 + 逐长度判定（等价优化前的 canonical 慢路径）
fn refDecodeCanonical(vlc: *const Vlc, data: []const u8, start: usize) Error!struct { sym: u16, pos: usize } {
    const total = data.len * 8;
    var pos = start;
    var acc: u32 = 0;
    var len: usize = 1;
    while (len <= vlc.max_len) : (len += 1) {
        if (pos >= total) return error.Corrupt;
        const bit: u32 = (data[pos >> 3] >> @intCast(7 - (pos & 7))) & 1;
        pos += 1;
        acc = (acc << 1) | bit;
        const cnt = vlc.count[len];
        if (cnt != 0) {
            const fc = vlc.first_code[len];
            if (acc >= fc and acc < fc + cnt) {
                return .{
                    .sym = vlc.entries[vlc.start[len] + @as(u16, @intCast(acc - fc))].sym,
                    .pos = pos,
                };
            }
        }
    }
    return error.Corrupt;
}

/// 全码字 × 多起始位偏移 × 逐字节截断，与参照实现逐项对拍（符号 / 消耗位数 / Corrupt）
fn crossCheckVlc(vlc: *const Vlc, codes: anytype, bits: []const u8, syms: ?[]const u16, buf: []u8) !void {
    var prng = std.Random.DefaultPrng.init(0x5eed_1234);
    const rnd = prng.random();
    const starts = [_]usize{ 0, 3, 7, 11, 19, 37 };
    var checked: usize = 0;
    for (codes, bits, 0..) |c_in, b, k| {
        if (b == 0) continue;
        const c: u32 = c_in;
        const expected: u16 = if (syms) |s| s[k] else @intCast(k);
        for (starts) |sp| {
            rnd.bytes(buf);
            var pos = sp;
            var kk: u5 = @intCast(b);
            while (kk > 0) {
                kk -= 1;
                const bit: u1 = @intCast((c >> kk) & 1);
                const mask: u8 = @as(u8, 1) << @intCast(7 - (pos & 7));
                if (bit == 1) buf[pos >> 3] |= mask else buf[pos >> 3] &= ~mask;
                pos += 1;
            }
            // 完整缓冲：8 字节窗口 + 前缀查表路径
            {
                var br = BitReader.init(buf);
                br.bit_pos = sp;
                const sym = vlc.decode(&br) catch return error.TestUnexpectedResult;
                try std.testing.expectEqual(expected, sym);
                try std.testing.expectEqual(pos, br.bit_pos);
            }
            // 逐字节截断：覆盖尾部不足 8 字节、恰好耗尽与中途截断
            var cut: usize = sp >> 3;
            while (cut <= (pos >> 3) + 1 and cut <= buf.len) : (cut += 1) {
                var br = BitReader.init(buf[0..cut]);
                br.bit_pos = sp;
                const got = vlc.decode(&br);
                if (refDecodeCanonical(vlc, buf[0..cut], sp)) |ref| {
                    const sym = got catch return error.TestUnexpectedResult;
                    try std.testing.expectEqual(ref.sym, sym);
                    try std.testing.expectEqual(ref.pos, br.bit_pos);
                } else |_| {
                    try std.testing.expectError(error.Corrupt, got);
                }
            }
            checked += 1;
        }
    }
    try std.testing.expect(checked > 0);
}

test "vlc prefix table lookup matches bit-by-bit decode (full table x offset x tail truncation)" {
    var buf: [24]u8 = undefined;
    {
        var vlc: Vlc = .{};
        vlc.build(&h.scalefactor_code, &h.scalefactor_bits, null);
        try std.testing.expect(vlc.canonical and vlc.fast_ok);
        try crossCheckVlc(&vlc, &h.scalefactor_code, &h.scalefactor_bits, null, &buf);
    }
    for (0..11) |i| {
        var vlc: Vlc = .{};
        vlc.build(h.spectral_codes[i], h.spectral_bits[i], h.spectral_idx[i]);
        try std.testing.expect(vlc.canonical and vlc.fast_ok);
        try crossCheckVlc(&vlc, h.spectral_codes[i], h.spectral_bits[i], h.spectral_idx[i], &buf);
    }
}
