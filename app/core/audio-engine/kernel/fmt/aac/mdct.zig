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
const vec = @import("../../simd/vec.zig");

/// 泛型 MDCT（T = f32 / f64）。f32 用 f32 表（验收基准向量位模式），
/// f64 用提升表；蝶形/FFT 全程 T 精度。
pub fn Mdct(comptime T: type) type {
    const mt = if (T == f32) @import("mdct_tables.zig") else @import("mdct_tables_f64.zig");
    return struct {
        const Self = @This();
        pub const Cplx = struct { re: T, im: T };

        /// 帧长 N（1024/256/128/64）；窗口长为 2N
        len: u16,
        n2: u16,
        exp: []const Cplx, // mdct_exp_N：[permuted(N/2) | raw(N/2)]
        map: []const u16, // mdct_map_N（gather，未翻倍）

        fn tabSlice(comptime m: usize) []const T {
            return switch (m) {
                512 => &mt.fft_tab_512,
                256 => &mt.fft_tab_256,
                128 => &mt.fft_tab_128,
                64 => &mt.fft_tab_64,
                32 => &mt.fft_tab_32,
                16 => &mt.fft_tab_16,
                8 => &mt.fft_tab_8,
                else => @compileError("unsupported fft size"),
            };
        }

        /// 折叠 gather 用的 map 表（与 len 一一对应，init/initSbr 均按 len 选表）
        fn foldSrcMap(comptime n: usize) []const u16 {
            return switch (n) {
                1024 => &mt.mdct_map_1024,
                256 => &mt.mdct_map_256,
                128 => &mt.mdct_map_128,
                64 => &mt.mdct_map_64,
                else => @compileError("unsupported mdct length"),
            };
        }

        fn FoldOffsets(comptime n2: usize) type {
            return struct { tim: [n2]u16, tre: [n2]u16 };
        }

        /// 把 map 预先展开成两路 gather 的元素下标（tim = 2*map[i]，tre = n-1-2*map[i]），
        /// 循环里每 lane 省掉「左移 1 位 + 物化基址差」两条标量指令。
        fn buildFoldOffsets(comptime n: usize) FoldOffsets(n / 2) {
            const n2 = n / 2;
            const src = foldSrcMap(n);
            var out: FoldOffsets(n2) = undefined;
            for (0..n2) |i| {
                const k: usize = @as(usize, src[i]) * 2;
                out.tim[i] = @intCast(k);
                out.tre[i] = @intCast(n - 1 - k);
            }
            return out;
        }

        /// 折叠/后旋转的 twiddle 表在 comptime 拆成 SoA（re/im 分离，raw 段另做反序表），
        /// 热循环直接用整宽装载取 twiddle，省掉每轮「装载交错 AoS + unpck/shufps/
        /// insertps 拆解」近二十条搬运指令。取值与运算顺序完全不变。
        fn soaExpSrc(comptime n: usize) []const T {
            return switch (n) {
                1024 => &mt.mdct_exp_1024,
                256 => &mt.mdct_exp_256,
                128 => &mt.mdct_exp_128,
                else => @compileError("no fixed twiddle table for this length"),
            };
        }

        fn SoaTwiddle(comptime n: usize) type {
            const n2 = n / 2;
            const n4 = n2 / 2;
            return struct {
                fold_re: [n2]f32,
                fold_im: [n2]f32,
                /// post 段 raw（exp[n2..]）的 SoA，下标 = p0（升序窗口从 n4 起）
                post_re: [n2]f32,
                post_im: [n2]f32,
                /// rev[m] = post[n4-1-m]，供 p1 降序窗口按升序装载
                rev_re: [n4]f32,
                rev_im: [n4]f32,
            };
        }

        fn buildSoaTwiddle(comptime n: usize) SoaTwiddle(n) {
            @setEvalBranchQuota(200_000);
            const n2 = n / 2;
            const n4 = n2 / 2;
            const src = soaExpSrc(n);
            var out: SoaTwiddle(n) = undefined;
            for (0..n2) |i| {
                out.fold_re[i] = src[2 * i];
                out.fold_im[i] = src[2 * i + 1];
                out.post_re[i] = src[2 * (n2 + i)];
                out.post_im[i] = src[2 * (n2 + i) + 1];
            }
            for (0..n4) |m| {
                out.rev_re[m] = out.post_re[n4 - 1 - m];
                out.rev_im[m] = out.post_im[n4 - 1 - m];
            }
            return out;
        }

        inline fn bf(x: *T, y: *T, a: T, b: T) void {
            // BF(x, y, a, b): x = a - b; y = a + b
            x.* = a - b;
            y.* = a + b;
        }

        /// TRANSFORM + BUTTERFLIES（tx_template.c 宏展开）
        inline fn transformW(
            a0: *Cplx,
            a1: *Cplx,
            a2: *Cplx,
            a3: *Cplx,
            wre: T,
            wim: T,
        ) void {
            var t1: T = undefined;
            var t2: T = undefined;
            var t5: T = undefined;
            var t6: T = undefined;
            // CMUL(t1,t2, a2.re,a2.im, wre,-wim)
            t1 = a2.re * wre + a2.im * wim;
            t2 = a2.im * wre - a2.re * wim;
            // CMUL(t5,t6, a3.re,a3.im, wre,wim)
            t5 = a3.re * wre - a3.im * wim;
            t6 = a3.re * wim + a3.im * wre;

            const r0 = a0.re;
            const ai0 = a0.im;
            const r1 = a1.re;
            const ai1 = a1.im;

            var t3: T = undefined;
            var t4: T = undefined;
            // BF(t3, t5, t5, t1)
            t3 = t5 - t1;
            t5 = t5 + t1;
            // BF(a2.re, a0.re, r0, t5)
            a2.re = r0 - t5;
            a0.re = r0 + t5;
            // BF(a3.im, a1.im, i1, t3)
            a3.im = ai1 - t3;
            a1.im = ai1 + t3;
            // BF(t4, t6, t2, t6)
            t4 = t2 - t6;
            t6 = t2 + t6;
            // BF(a3.re, a1.re, r1, t4)
            a3.re = r1 - t4;
            a1.re = r1 + t4;
            // BF(a2.im, a0.im, i0, t6)
            a2.im = ai0 - t6;
            a0.im = ai0 + t6;
        }

        fn fft2(z: []Cplx) void {
            var tmp: Cplx = undefined;
            bf(&tmp.re, &z[0].re, z[0].re, z[1].re);
            bf(&tmp.im, &z[0].im, z[0].im, z[1].im);
            z[1] = tmp;
        }

        fn fft4(z: []Cplx) void {
            // 与 tx_template.c ff_tx_fft4_ns 逐行对齐（dst == src，原地）
            var t1: T = undefined;
            var t2: T = undefined;
            var t3: T = undefined;
            var t4: T = undefined;
            var t5: T = undefined;
            var t6: T = undefined;
            var t7: T = undefined;
            var t8: T = undefined;

            bf(&t3, &t1, z[0].re, z[1].re);
            bf(&t8, &t6, z[3].re, z[2].re);
            bf(&z[2].re, &z[0].re, t1, t6);
            bf(&t4, &t2, z[0].im, z[1].im);
            bf(&t7, &t5, z[2].im, z[3].im);
            bf(&z[3].im, &z[1].im, t4, t8);
            bf(&z[3].re, &z[1].re, t3, t7);
            bf(&z[2].im, &z[0].im, t2, t5);
        }

        /// 8 点基例：每个 n2 点 split-radix FFT 会调用十余次，函数体很小（约 70 条指令），
        /// inline 后省掉每次的调用/返回开销，且 z 的全部访问都可折成基址 + 常量偏移。
        inline fn fft8(z: []Cplx) void {
            const cos8 = mt.fft_tab_8[1];
            fft4(z);

            var t1: T = undefined;
            var t2: T = undefined;
            var t5: T = undefined;
            var t6: T = undefined;
            // BF(t1, dst[5].re, src[4].re, -src[5].re) 等（原地 src==dst）
            bf(&t1, &z[5].re, z[4].re, -z[5].re);
            bf(&t2, &z[5].im, z[4].im, -z[5].im);
            bf(&t5, &z[7].re, z[6].re, -z[7].re);
            bf(&t6, &z[7].im, z[6].im, -z[7].im);

            transformButterfliesOnly(&z[0], &z[2], &z[4], &z[6], t1, t2, t5, t6);
            transformW(&z[1], &z[3], &z[5], &z[7], cos8, cos8);
        }

        /// 仅 BUTTERFLIES 部分（t1/t2/t5/t6 由调用方按 fft8/fft16 特殊路径给出）
        inline fn transformButterfliesOnly(
            a0: *Cplx,
            a1: *Cplx,
            a2: *Cplx,
            a3: *Cplx,
            t1_in: T,
            t2_in: T,
            t5_in: T,
            t6_in: T,
        ) void {
            const t1 = t1_in;
            const t2 = t2_in;
            var t5 = t5_in;
            var t6 = t6_in;
            const r0 = a0.re;
            const ai0 = a0.im;
            const r1 = a1.re;
            const ai1 = a1.im;

            var t3: T = undefined;
            var t4: T = undefined;
            t3 = t5 - t1;
            t5 = t5 + t1;
            a2.re = r0 - t5;
            a0.re = r0 + t5;
            a3.im = ai1 - t3;
            a1.im = ai1 + t3;
            t4 = t2 - t6;
            t6 = t2 + t6;
            a3.re = r1 - t4;
            a1.re = r1 + t4;
            a2.im = ai0 - t6;
            a0.im = ai0 + t6;
        }

        fn fft16(z: []Cplx) void {
            const cos = &mt.fft_tab_16;
            const cos_16_1 = cos[1];
            const cos_16_2 = cos[2];
            const cos_16_3 = cos[3];

            fft8(z[0..]);
            fft4(z[8..]);
            fft4(z[12..]);

            const bt1 = z[8].re;
            const bt2 = z[8].im;
            const bt5 = z[12].re;
            const bt6 = z[12].im;
            transformButterfliesOnly(&z[0], &z[4], &z[8], &z[12], bt1, bt2, bt5, bt6);

            transformW(&z[2], &z[6], &z[10], &z[14], cos_16_2, cos_16_2);
            transformW(&z[1], &z[5], &z[9], &z[13], cos_16_1, cos_16_3);
            transformW(&z[3], &z[7], &z[11], &z[15], cos_16_3, cos_16_1);
        }

        /// sr_combine（tx_template.c ff_tx_fft_sr_combine），len = n/8
        fn srCombine(comptime len: usize, z: []Cplx, cos: []const T) void {
            const o1 = 2 * len;
            const o2 = 4 * len;
            const o3 = 6 * len;

            // f32 向量路径：每轮 j 的 8 个 k 相互独立，打包成 V8 lane（逐 lane 运算顺序
            // 与标量 transformW 完全一致 → 逐样本一致）。f64 仍走标量（无 f64 实例化）。
            if (T == f32) {
                // 指针递增等价变换：jv 每 +1，4 组 z 指针各前进 8 个复数（16 个 f32），
                // wre 指针前进 8，wim 指针后退 8（对应 cos[o1-8jv-7]）。地址计算逐轮等价，
                // 运算与运算顺序不变。
                const zf: [*]f32 = @ptrCast(z.ptr);
                const cf: [*]const f32 = @ptrCast(cos.ptr);
                var p0: [*]f32 = zf;
                var p1: [*]f32 = zf + 2 * o1;
                var p2: [*]f32 = zf + 2 * o2;
                var p3: [*]f32 = zf + 2 * o3;
                var pw: [*]const f32 = cf;
                var pr: [*]const f32 = cf + (o1 - 7);
                var jv: usize = 0;
                while (jv < len / 4) : (jv += 1) {
                    const a0 = vec.loadDeinterleave8(p0);
                    const a1 = vec.loadDeinterleave8(p1);
                    const a2 = vec.loadDeinterleave8(p2);
                    const a3 = vec.loadDeinterleave8(p3);
                    const wre = vec.load8(pw);
                    // lane k = cos[o1 - 8j - k]：取 cos[o1-8j-7 .. o1-8j] 后反序
                    const wim = vec.rev8(vec.load8(pr));
                    const r = transformW8(
                        a0.re, a0.im, a1.re, a1.im,
                        a2.re, a2.im, a3.re, a3.im,
                        wre, wim,
                    );
                    vec.storeInterleave8(p0, r.a0re, r.a0im);
                    vec.storeInterleave8(p1, r.a1re, r.a1im);
                    vec.storeInterleave8(p2, r.a2re, r.a2im);
                    vec.storeInterleave8(p3, r.a3re, r.a3im);
                    p0 += 16;
                    p1 += 16;
                    p2 += 16;
                    p3 += 16;
                    pw += 8;
                    pr -= 8;
                }
                return;
            }

            // C 版用递减指针 wim（可越过表基址，仅相对读取）；此处换算为绝对索引
            // 第 j 轮：cos 正向 ci=8j；wim 绝对索引 = o1 - 8j - k
            var j: usize = 0;
            while (j < len / 4) : (j += 1) {
                const zi = j * 8;
                const ci = j * 8;
                inline for ([_]usize{ 0, 2, 4, 6 }) |k| {
                    transformW(&z[zi + k], &z[zi + o1 + k], &z[zi + o2 + k], &z[zi + o3 + k], cos[ci + k], cos[o1 - 8 * j - k]);
                }
                inline for ([_]usize{ 1, 3, 5, 7 }) |k| {
                    transformW(&z[zi + k], &z[zi + o1 + k], &z[zi + o2 + k], &z[zi + o3 + k], cos[ci + k], cos[o1 - 8 * j - k]);
                }
            }
        }

        const W8 = struct {
            a0re: vec.V8, a0im: vec.V8,
            a1re: vec.V8, a1im: vec.V8,
            a2re: vec.V8, a2im: vec.V8,
            a3re: vec.V8, a3im: vec.V8,
        };

        /// transformW 的 8 lane 版本：逐 lane 与标量 transformW 的运算顺序逐条一致
        /// （不重结合、不引 FMA）。
        inline fn transformW8(
            a0re_in: vec.V8,
            a0im_in: vec.V8,
            a1re_in: vec.V8,
            a1im_in: vec.V8,
            a2re_in: vec.V8,
            a2im_in: vec.V8,
            a3re_in: vec.V8,
            a3im_in: vec.V8,
            wre: vec.V8,
            wim: vec.V8,
        ) W8 {
            var a0re = a0re_in;
            var a0im = a0im_in;
            var a1re = a1re_in;
            var a1im = a1im_in;
            var a2re = a2re_in;
            var a2im = a2im_in;
            var a3re = a3re_in;
            var a3im = a3im_in;
            // CMUL(t1,t2, a2.re,a2.im, wre,-wim); CMUL(t5,t6, a3.re,a3.im, wre,wim)
            const t1 = a2re * wre + a2im * wim;
            const t2 = a2im * wre - a2re * wim;
            var t5 = a3re * wre - a3im * wim;
            const t6 = a3re * wim + a3im * wre;

            const r0 = a0re;
            const ai0 = a0im;
            const r1 = a1re;
            const ai1 = a1im;

            const t3 = t5 - t1;
            t5 = t5 + t1;
            a2re = r0 - t5;
            a0re = r0 + t5;
            a3im = ai1 - t3;
            a1im = ai1 + t3;
            const t4 = t2 - t6;
            const t6b = t2 + t6;
            a3re = r1 - t4;
            a1re = r1 + t4;
            a2im = ai0 - t6b;
            a0im = ai0 + t6b;
            return .{
                .a0re = a0re, .a0im = a0im,
                .a1re = a1re, .a1im = a1im,
                .a2re = a2re, .a2im = a2im,
                .a3re = a3re, .a3im = a3im,
            };
        }

        pub fn fftSr(comptime n: usize, z: []Cplx) void {
            switch (n) {
                2 => fft2(z),
                4 => fft4(z),
                8 => fft8(z),
                16 => fft16(z),
                else => {
                    const n4 = n / 4;
                    fftSr(n / 2, z);
                    fftSr(n / 4, z[n4 * 2 ..]);
                    fftSr(n / 4, z[n4 * 3 ..]);
                    srCombine(n / 8, z, comptime tabSlice(n));
                },
            }
        }

        fn castExp(tab: []const T) []const Cplx {
            return @as([*]const Cplx, @ptrCast(tab.ptr))[0 .. tab.len / 2];
        }

        pub fn init(comptime len: u16) Self {
            return switch (len) {
                1024 => .{
                    .len = 1024,
                    .n2 = 512,
                    .exp = castExp(&mt.mdct_exp_1024),
                    .map = &mt.mdct_map_1024,
                },
                128 => .{
                    .len = 128,
                    .n2 = 64,
                    .exp = castExp(&mt.mdct_exp_128),
                    .map = &mt.mdct_map_128,
                },
                256 => .{
                    .len = 256,
                    .n2 = 128,
                    .exp = castExp(&mt.mdct_exp_256),
                    .map = &mt.mdct_map_256,
                },
                else => @compileError("unsupported mdct length"),
            };
        }

        /// LTP 专用：1024 点前向 MDCT（av_tx inv=0，ff_tx_mdct_fwd）。
        /// 缩放 -65536 已折入表内（mdct_exp_ltp_fwd：×2·32768）；
        /// 折叠经 scatter map（mdct_map_ltp_fwd）写回 z[map[i]]。
        pub fn initLtp() Self {
            return .{
                .len = 1024,
                .n2 = 512,
                .exp = castExp(&mt.mdct_exp_ltp_fwd),
                .map = &mt.mdct_map_ltp_fwd,
            };
        }

        /// 前向 MDCT：in = 2N（2048）个时域样本，out = N（1024）个频谱系数（交错）。
        /// 复刻 ff_tx_mdct_fwd：scatter 折叠 + split-radix FFT + post-twiddle（逐样本一致）。
        pub fn transformFwd(
            self: *const Self,
            out: []T,
            in: []const T,
            scratch: []Cplx,
        ) void {
            // 前向 MDCT 目前只有 len = 1024（LTP）一个实例（initLtp）。同样按 len 分派，
            // 让 n/n2/n3/n5/n4 成为编译期常量；浮点表达式与顺序逐条不变。
            switch (self.len) {
                1024 => self.transformFwdN(1024, out, in, scratch),
                else => unreachable,
            }
        }

        fn transformFwdN(
            self: *const Self,
            comptime n: usize,
            out: []T,
            in: []const T,
            scratch: []Cplx,
        ) void {
            std.debug.assert(in.len >= 2 * n and out.len >= n and scratch.len >= n / 2);
            const n2: usize = n / 2; // 512
            const n3: usize = 3 * n2; // 1536
            const n5: usize = 5 * n2; // 2560
            const n4: usize = n2 >> 1; // 256
            const z = scratch[0..n2];

            // ---- fold（FOLD = 加；写回 z[map[i]]，scatter）----
            // 原循环内 `k < n2` 只取决于 i（k = 2i）⟺ `i < n4`；拆成两段消除每轮分支，
            // 运算与写回顺序逐条不变。map/exp 提到局部切片避免重复取 self 字段。
            const map = self.map;
            const exp = self.exp;
            for (0..n4) |i| {
                const j: usize = map[i];
                const k = 2 * i;
                const e = exp[i];
                const tre = -in[n2 + k] + in[n2 - 1 - k];
                const tim = -in[n3 + k] - in[n3 - 1 - k];
                // CMUL(z[idx].im, z[idx].re, tmp.re, tmp.im, exp[i].re, exp[i].im)
                z[j].im = tre * e.re - tim * e.im;
                z[j].re = tre * e.im + tim * e.re;
            }
            for (n4..n2) |i| {
                const j: usize = map[i];
                const k = 2 * i;
                const e = exp[i];
                const tre = -in[n2 + k] - in[n5 - 1 - k];
                const tim = in[k - n2] - in[n3 - 1 - k];
                z[j].im = tre * e.re - tim * e.im;
                z[j].re = tre * e.im + tim * e.re;
            }

            // ---- n2 点 split-radix FFT（原地）----
            fftSr(n2, z);

            // ---- post-twiddle（输出交错，CMUL dst 为 (re,im) 对）----
            for (0..n4) |i| {
                const p0 = n4 + i;
                const p1 = n4 - i - 1;
                const s1re = z[p1].re;
                const s1im = z[p1].im;
                const s0re = z[p0].re;
                const s0im = z[p0].im;
                const e1 = exp[p1];
                const e0 = exp[p0];
                out[2 * p1 + 1] = s0re * e0.im - s0im * e0.re;
                out[2 * p0] = s0re * e0.re + s0im * e0.im;
                out[2 * p0 + 1] = s1re * e1.im - s1im * e1.re;
                out[2 * p1] = s1re * e1.re + s1im * e1.im;
            }
        }

        /// SBR 专用：64 点逆向 MDCT（av_tx inv=1 半长，64 入 → 64 出）。
        /// 缩放已折入表内（mdct_exp_sbr_ana：×(-2·32768)；mdct_exp_sbr_syn：×1/(64·32768)）。
        pub fn initSbr(comptime scale: enum { analysis, synthesis }) Self {
            return switch (scale) {
                .analysis => .{
                    .len = 64,
                    .n2 = 32,
                    .exp = castExp(&mt.mdct_exp_sbr_ana),
                    .map = &mt.mdct_map_64,
                },
                .synthesis => .{
                    .len = 64,
                    .n2 = 32,
                    .exp = castExp(&mt.mdct_exp_sbr_syn),
                    .map = &mt.mdct_map_64,
                },
            };
        }

        /// 逆 MDCT：in = N 个频谱系数（T），out = N 个时域样本（交错写入）。
        /// scratch 为调用方提供的 N/2 复数工作区（跨声道可复用，无状态依赖）。
        pub fn transform(
            self: *const Self,
            out: []T,
            in: []const T,
            scratch: []Cplx,
        ) void {
            // 帧长在 init() 时由 comptime 实参唯一确定，运行期只会是这四个值。
            // 按 len 分派到特化实例后 n/n2/n4 成为编译期常量：循环上界、scale 偏移、
            // FFT 递归深度全部静态化，省掉每轮的 n2 比较与下标重算。
            // 特化只改地址/循环形状，浮点表达式与求值顺序逐条不变。
            switch (self.len) {
                1024 => self.transformN(1024, out, in, scratch),
                256 => self.transformN(256, out, in, scratch),
                128 => self.transformN(128, out, in, scratch),
                64 => self.transformN(64, out, in, scratch),
                else => unreachable,
            }
        }

        fn transformN(
            self: *const Self,
            comptime n: usize,
            out: []T,
            in: []const T,
            scratch: []Cplx,
        ) void {
            std.debug.assert(out.len >= n and in.len >= n and scratch.len >= n / 2);
            const n2: usize = n / 2;
            const n4: usize = n2 >> 1;
            const z = scratch[0..n2];

            // ---- fold（ff_tx_mdct_inv 折叠循环，map 翻倍）----
            // map/exp 提到局部切片（不变量），避免循环内重复取 self 字段。
            const map = self.map;
            const exp = self.exp;
            // 折叠 gather 的下标表在 comptime 展开成「元素下标」两张表：
            // 原先每 lane 要现场算 k=map[i]<<1、n-1-k 再物化成指针
            //（x86 无「基址 - 索引」寻址，只能 mov+sub 两条），
            // 展开后每 lane 只剩一次 movzwl + 一次 scaled-index 装载。
            // map 与 len 一一对应（init/initSbr 均按 len 选表），Debug 档断言防漂移。
            const fold_off = comptime buildFoldOffsets(n);
            std.debug.assert(map.ptr == foldSrcMap(n).ptr);
            if (comptime (T == f32 and n != 64)) {
                // 每个 i 独立；输出 z[i] 连续、输入按 map 聚集。8 lane 打包，
                // lane 内运算顺序与标量一致（逐样本一致）。
                const zf: [*]f32 = @ptrCast(z.ptr);
                const soa = comptime buildSoaTwiddle(n);
                const ot: [*]const u16 = &fold_off.tim;
                const or_: [*]const u16 = &fold_off.tre;
                const fre: [*]const f32 = &soa.fold_re;
                const fim: [*]const f32 = &soa.fold_im;
                var i: usize = 0;
                while (i + 8 <= n2) : (i += 8) {
                    var tre: vec.V8 = undefined;
                    var tim: vec.V8 = undefined;
                    inline for (0..8) |t| {
                        tre[t] = in[or_[i + t]];
                        tim[t] = in[ot[i + t]];
                    }
                    const ere = vec.load8(fre + i);
                    const eim = vec.load8(fim + i);
                    vec.storeInterleave8(zf + 2 * i, tre * ere - tim * eim, tre * eim + tim * ere);
                }
                while (i < n2) : (i += 1) {
                    const tre = in[or_[i]];
                    const tim = in[ot[i]];
                    const ere = soa.fold_re[i];
                    const eim = soa.fold_im[i];
                    z[i].re = tre * ere - tim * eim;
                    z[i].im = tre * eim + tim * ere;
                }
            } else if (T == f32) {
                // 每个 i 独立；输出 z[i] 连续、输入按 map 聚集。8 lane 打包，
                // lane 内运算顺序与标量一致（逐样本一致）。
                const zf: [*]f32 = @ptrCast(z.ptr);
                const ef: [*]const f32 = @ptrCast(exp.ptr);
                const ot: [*]const u16 = &fold_off.tim;
                const or_: [*]const u16 = &fold_off.tre;
                var i: usize = 0;
                while (i + 8 <= n2) : (i += 8) {
                    var tre: vec.V8 = undefined;
                    var tim: vec.V8 = undefined;
                    inline for (0..8) |t| {
                        tre[t] = in[or_[i + t]];
                        tim[t] = in[ot[i + t]];
                    }
                    const e = vec.loadDeinterleave8(ef + 2 * i);
                    vec.storeInterleave8(zf + 2 * i, tre * e.re - tim * e.im, tre * e.im + tim * e.re);
                }
                while (i < n2) : (i += 1) {
                    const tre = in[or_[i]];
                    const tim = in[ot[i]];
                    const e = exp[i];
                    z[i].re = tre * e.re - tim * e.im;
                    z[i].im = tre * e.im + tim * e.re;
                }
            } else {
                for (0..n2) |i| {
                    const k: usize = @as(usize, map[i]) << 1;
                    const tre = in[n - 1 - k];
                    const tim = in[k];
                    const e = exp[i]; // permuted 段
                    z[i].re = tre * e.re - tim * e.im;
                    z[i].im = tre * e.im + tim * e.re;
                }
            }

            // ---- n2 点 split-radix FFT（原地）----
            fftSr(n2, z);

            // ---- post-twiddle（exp += n2 后的 raw 段）----
            // 结果直接写入 out：out 的浮点布局与 z 的复数交错布局一致
            // （z[p].re → out[2p]、z[p].im → out[2p+1]），省去末尾整段 @memcpy。
            // z 只读，且每轮读写的 p0/p1 与写回位置一一对应、互不重叠，
            // 与“先原地写回 z 再整体拷贝”逐位相同。
            const raw = exp[n2..];
            if (comptime (T == f32 and n != 64)) {
                // 每 lane 独立；p0 升序、p1 降序（rev8 折算）；lane 内运算顺序与标量一致。
                const zf: [*]f32 = @ptrCast(z.ptr);
                const of: [*]f32 = @ptrCast(out.ptr);
                const soa = comptime buildSoaTwiddle(n);
                const pre: [*]const f32 = &soa.post_re;
                const pim: [*]const f32 = &soa.post_im;
                const rre: [*]const f32 = &soa.rev_re;
                const rim: [*]const f32 = &soa.rev_im;
                var i: usize = 0;
                while (i + 8 <= n4) : (i += 8) {
                    const p0 = n4 + i;
                    const b1 = n4 - 8 - i; // p1 降序块基址：p1(t) = n4-1-i-t = b1 + (7-t)
                    const l0 = vec.loadDeinterleave8(zf + 2 * p0);
                    const l1 = vec.loadDeinterleave8(zf + 2 * b1);
                    // p0 段：s0re = z[p0].im，s0im = z[p0].re（升序，直接对应）
                    const s0re = l0.im;
                    const s0im = l0.re;
                    // p1 段：lane t 对应 z[b1+(7-t)] → 反序
                    const s1re = vec.rev8(l1.im);
                    const s1im = vec.rev8(l1.re);
                    // twiddle 已是 SoA（p0 升序 / p1 反序）→ 只需整宽装载
                    const e0re = vec.load8(pre + p0);
                    const e0im = vec.load8(pim + p0);
                    const e1re = vec.load8(rre + i);
                    const e1im = vec.load8(rim + i);
                    const p0re = s0re * e0im - s0im * e0re;
                    const p0im = s1re * e1re + s1im * e1im;
                    const p1re = s1re * e1im - s1im * e1re;
                    const p1im = s0re * e0re + s0im * e0im;
                    vec.storeInterleave8(of + 2 * p0, p0re, p0im);
                    vec.storeInterleave8(of + 2 * b1, vec.rev8(p1re), vec.rev8(p1im));
                }
                while (i < n4) : (i += 1) {
                    const p0 = n4 + i;
                    const p1 = n4 - i - 1;
                    const s1re = z[p1].im;
                    const s1im = z[p1].re;
                    const s0re = z[p0].im;
                    const s0im = z[p0].re;
                    const e1re = soa.rev_re[i];
                    const e1im = soa.rev_im[i];
                    const e0re = soa.post_re[p0];
                    const e0im = soa.post_im[p0];
                    out[2 * p1] = s1re * e1im - s1im * e1re;
                    out[2 * p0 + 1] = s1re * e1re + s1im * e1im;
                    out[2 * p0] = s0re * e0im - s0im * e0re;
                    out[2 * p1 + 1] = s0re * e0re + s0im * e0im;
                }
            } else if (T == f32) {
                // 每 lane 独立；p0 升序、p1 降序（rev8 折算）；lane 内运算顺序与标量一致。
                const zf: [*]f32 = @ptrCast(z.ptr);
                const of: [*]f32 = @ptrCast(out.ptr);
                const rf: [*]const f32 = @ptrCast(raw.ptr);
                var i: usize = 0;
                while (i + 8 <= n4) : (i += 8) {
                    const p0 = n4 + i;
                    const b1 = n4 - 8 - i; // p1 降序块基址：p1(t) = n4-1-i-t = b1 + (7-t)
                    const l0 = vec.loadDeinterleave8(zf + 2 * p0);
                    const l1 = vec.loadDeinterleave8(zf + 2 * b1);
                    // p0 段：s0re = z[p0].im，s0im = z[p0].re（升序，直接对应）
                    const s0re = l0.im;
                    const s0im = l0.re;
                    // p1 段：lane t 对应 z[b1+(7-t)] → 反序
                    const s1re = vec.rev8(l1.im);
                    const s1im = vec.rev8(l1.re);
                    const e0 = vec.loadDeinterleave8(rf + 2 * p0);
                    const e1l = vec.loadDeinterleave8(rf + 2 * b1);
                    const e1re = vec.rev8(e1l.re);
                    const e1im = vec.rev8(e1l.im);
                    const p0re = s0re * e0.im - s0im * e0.re;
                    const p0im = s1re * e1re + s1im * e1im;
                    const p1re = s1re * e1im - s1im * e1re;
                    const p1im = s0re * e0.re + s0im * e0.im;
                    vec.storeInterleave8(of + 2 * p0, p0re, p0im);
                    vec.storeInterleave8(of + 2 * b1, vec.rev8(p1re), vec.rev8(p1im));
                }
                while (i < n4) : (i += 1) {
                    const p0 = n4 + i;
                    const p1 = n4 - i - 1;
                    const s1re = z[p1].im;
                    const s1im = z[p1].re;
                    const s0re = z[p0].im;
                    const s0im = z[p0].re;
                    const e1 = raw[p1];
                    const e0 = raw[p0];
                    out[2 * p1] = s1re * e1.im - s1im * e1.re;
                    out[2 * p0 + 1] = s1re * e1.re + s1im * e1.im;
                    out[2 * p0] = s0re * e0.im - s0im * e0.re;
                    out[2 * p1 + 1] = s0re * e0.re + s0im * e0.im;
                }
            } else {
                for (0..n4) |i| {
                    const p0 = n4 + i;
                    const p1 = n4 - i - 1;
                    // C 版先快照 src1/src0 再写回（存在别名，顺序敏感）
                    const s1re = z[p1].im;
                    const s1im = z[p1].re;
                    const s0re = z[p0].im;
                    const s0im = z[p0].re;
                    const e1 = raw[p1];
                    const e0 = raw[p0];
                    // CMUL(z[i1].re, z[i0].im, src1.re, src1.im, E.im, E.re)
                    out[2 * p1] = s1re * e1.im - s1im * e1.re;
                    out[2 * p0 + 1] = s1re * e1.re + s1im * e1.im;
                    // CMUL(z[i0].re, z[i1].im, src0.re, src0.im, F.im, F.re)
                    out[2 * p0] = s0re * e0.im - s0im * e0.re;
                    out[2 * p1 + 1] = s0re * e0.re + s0im * e0.im;
                }
            }
        }
    };
}

// ---------------- 测试 ----------------

const testing = std.testing;

fn lcgInput(comptime T: type, len: usize, out: []T) void {
    var seed: u32 = 0x1f2e3d4c;
    for (0..len) |i| {
        seed = seed *% 1664525 +% 1013904223;
        out[i] = @as(T, @floatFromInt(@as(i32, @bitCast(seed)) >> 8));
        out[i] /= @as(T, @floatFromInt(1 << 22));
    }
}

test "MDCT 1024 forward (LTP) matches the acceptance vector sample by sample" {
    const M = Mdct(f32);
    const m = M.initLtp();
    var in: [2048]f32 = undefined;
    var out: [1024]f32 = undefined;
    var scratch: [512]M.Cplx = undefined;
    lcgInput(f32, in.len, &in);
    m.transformFwd(&out, &in, &scratch);
    var mismatches: usize = 0;
    for (out, mt_golden.mdct_golden_fwd_1024) |got, want| {
        if (@as(u32, @bitCast(got)) != want) mismatches += 1;
    }
    if (mismatches != 0) {
        std.debug.print("\nMDCT1024FWD mismatch: {}/1024\n", .{mismatches});
        return error.TestExpectedEqual;
    }
}

test "MDCT 1024 matches the acceptance vector sample by sample" {
    const M = Mdct(f32);
    const m = M.init(1024);
    var in: [1024]f32 = undefined;
    var out: [1024]f32 = undefined;
    var scratch: [512]M.Cplx = undefined;
    lcgInput(f32, in.len, &in);
    m.transform(&out, &in, &scratch);
    var mismatches: usize = 0;
    for (out, mt_golden.mdct_golden_1024) |got, want| {
        if (@as(u32, @bitCast(got)) != want) mismatches += 1;
    }
    if (mismatches != 0) {
        std.debug.print("\nMDCT1024 mismatch: {}/1024\n", .{mismatches});
        return error.TestExpectedEqual;
    }
}

test "MDCT 128 matches the acceptance vector sample by sample" {
    const M = Mdct(f32);
    const m = M.init(128);
    var in: [128]f32 = undefined;
    var out: [128]f32 = undefined;
    var scratch: [64]M.Cplx = undefined;
    lcgInput(f32, in.len, &in);
    m.transform(&out, &in, &scratch);
    var mismatches: usize = 0;
    for (out, mt_golden.mdct_golden_128) |got, want| {
        if (@as(u32, @bitCast(got)) != want) mismatches += 1;
    }
    if (mismatches != 0) {
        std.debug.print("\nMDCT128 mismatch: {}/128\n", .{mismatches});
        return error.TestExpectedEqual;
    }
}

const mt_golden = @import("mdct_tables.zig");
