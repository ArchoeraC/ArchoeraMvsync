# AAC 参数立体声（PS）FFmpeg 参考实现移植规格

> 研究对象：FFmpeg `libavcodec` 的 float 路径（`USE_FIXED=0`）——`aacps.c`（= `aacps_float.c` 展开）、`aacps_common.c`、`aacpsdata.c`、`aacpsdsp_template.c` / `aacpsdsp.h`、`aacps_tablegen.h` / `aacps_tablegen.c` / `aacps_tablegen_template.c`；依赖 `aac_defines.h`（浮点宏）、`get_bits.h`、`vlc.h` / `vlc.c`。
> 本文用途：为 Zig 移植提供函数级语义依据，只做结构/语义描述，不抄录上游源码，也不含 Zig 实现。
> 许可与溯源：上游 FFmpeg 为 LGPL-2.1-or-later；本移植属其衍生作品，仍按 LGPL 处理（可按更高版本行使权利），可与项目 AGPL-3.0 聚合分发——结论见 `docs/license-audit-2026-11.md`，逐文件 SPDX 标注落在 `kernel/`。

---

## 0. 命名对应关系

| 其他实现中的名字 | FFmpeg 中的对应 | 说明 |
|---|---|---|
| `f_20_11_8` | `f20_0_8`（由 `g0_Q8` 生成） | 20 带宽模式第 0 子带的 8 抽头复数原型滤波器 |
| `f_34_0_12` / `f_34_1_8` / `f_34_2_4` | 同名 | 34 带宽模式的 12/8/4 抽头原型滤波器 |
| `hann_128_96` / `hann_64_96` | **不存在** | 本版本混合分析不用 Hann 窗，滤波器由原型滤波器解析生成 |
| `ha_*` / `hb_*` | `HA[46][8][4]` / `HB[46][8][4]` | 混合方式 A（baseline）/ B 查表 |
| `q_*` | `Q_fract_allpass[2][50][3][2]` | 全通分数延迟（每带宽 × 每子带 × 每链路） |
| `phi_fract` | `phi_fract[2][50][2]` | 全通整体分数延迟旋转 |
| `ipdopd_par_dequant` | 无独立表 | ipd/opd 是 0..7 相位索引，直查 `ipdopd_cos[]` / `ipdopd_sin[]` |
| `bs_enable_ha` | 无显式位 | HA/HB 由 `PS_BASELINE \|\| icc_mode < 3` 推导 |
| `bs_hybrid_mode` | 无显式位 | 混合方式由 `is34bands`（20 带 / 34 带）决定 |

`PS_BASELINE` 在本版本恒为 `0`（`aacps.h`），所有 `!PS_BASELINE` 条件恒真；移植可保留该宏对齐，也可直接剥离。

---

## 1. 常量与量级

- 上下文上限：包络槽 5（位流最多 4 个 + 1 个伪造）、IID/ICC 参数带 34、IPD/OPD 参数带 17、子子带 91、全通带 50、QMF 时隙 32、去相关延迟线 14、全通链路 3、全通内部延迟 5。
- 按 20/34 带索引的六个数组：`NR_PAR_BANDS={20,34}`、`NR_IPDOPD_BANDS={11,17}`、`NR_BANDS={71,91}`、`DECAY_CUTOFF={10,32}`、`NR_ALLPASS_BANDS={30,50}`、`SHORT_DELAY_BAND={42,62}`。
- `DECAY_SLOPE = 0.05`（全通衰减斜率）；`Q30/Q31` 在 float 路径是恒等函数。

---

## 2. 结构体

- **`PSCommonContext`**（`aacps.h`）：本帧解析结果——`start`（解析成功且 header=1 才置 1）、`enable_iid/iid_quant/nr_iid_par`、`enable_icc/icc_mode/nr_icc_par`、`enable_ext/enable_ipdopd`、`frame_class`、`num_env_old/num_env`、`border_position[6]`（`[0]` 恒 -1）、`iid_par/icc_par/ipd_par/opd_par[5][34]`（去量化前的量化索引）、`is34bands/is34bands_old`。ipd/opd 复用 iid/icc 的数组宽度，便于共用 remap。
- **`PSContext`**：`common` + 跨帧状态——`in_buf[5][44][2]`（混合分析环形缓冲：6 历史 + 32 当前 + 6 未来）、`delay[91][46][2]`（去相关延迟线，每帧移 32）、`ap_delay[50][3][37][2]`（全通链路延迟）、`peak_decay_nrg/power_smooth/peak_decay_diff_smooth[34]`、`H11..H22[2][6][34]`（`[0]`=实部层、`[1]`=虚部层；第二维 0 槽存上一帧末状态）、`Lbuf/Rbuf[91][32][2]`、`opd_hist/ipd_hist[34]`（相位平滑历史，base-8 存最近两个相位）、`dsp`。
- **`PSDSPContext`**：8 个函数指针（`add_squares`、`mul_pair_single`、`hybrid_analysis`、`hybrid_analysis_ileave`、`hybrid_synthesis_deint`、`decorrelate`、`stereo_interpolate[2]`（无/有 ipd-opd 两版）），初始化 `ff_psdsp_init`，float 版全部指向 `_c` 实现，SIMD 覆盖可忽略。`INTFLOAT` = `float`。

---

## 3. 位流解析：`ff_ps_read_data`

调用点：`aacsbr_template.c` 的 SBR 扩展解析处（`*num_bits_left -= ff_ps_read_data(...)`）。函数在**位流副本**上解析：成功则把消费位数推进宿主 gb 并返回；失败（消费超过 `bits_left`）则跳过 `bits_left` 位、清零全部参数、`start=0`，本帧不做 PS 合成。

流程（按位流顺序）：

1. `header` 位（`enable_ps_header`）。
2. `header` 时读：`enable_iid` + 3 位 `iid_mode`（>5 报错）→ `nr_iid_par`（10/20/34）、`iid_quant = mode>2`、`nr_ipdopd_par`（5/11/17）；`enable_icc` + 3 位 `icc_mode`（>5 报错）→ `nr_icc_par`；`enable_ext`。
3. `frame_class` 位 + 2 位索引查 `num_env_tab[2][4]`（固定边界 {0,1,2,4}、可变边界 {1,2,3,4}）；`num_env_old` 先存旧值。
4. 包络边界：可变边界逐包络读 5 位并校验单调不减；固定边界按 `(e*32 >> log2(num_env)) - 1` 均匀划分。
5. 每包络读 1 位 `dt`，按 `huff_iid[2*dt + iid_quant]` 选表解码 iid；`enable_iid=0` 则整体置 0。
6. 同理 icc（`dt ? huff_icc_dt : huff_icc_df`）。
7. `enable_ext` 时：4 位长度（=15 再读 8 位续长）→ 转位数，循环读 2 位 `ps_extension_id` 进扩展解析，直到剩余 ≤7 位，溢出报错，剩余位数跳过。
8. `enable_ipdopd &= !PS_BASELINE`（此处恒等）。
9. **伪造包络**：若 `num_env==0` 或末边界 <31，则从前一包络（或上一帧末包络）复制 iid/icc/ipd/opd，校验值域后 `num_env++` 并把末边界补到 31。
10. `is34bands_old = is34bands`；`is34bands = (iid 带数==34) || (icc 带数==34)`。
11. 未启用 ipd/opd 则清零对应数组；`header` 为真才 `start=1`。

关键实现点：

- **三种参数共用一个 `READ_PAR_DATA` 宏**（`aacps_common.c`）：`dt=1` 为时间差分（本包络 = 前一包络/上一帧末包络 + VLC 差值），`dt=0` 为频率差分（沿参数带累加，起点 0）。三个实例分别是 iid（无 mask，错误条件 `|val| > 7+8*iid_quant`，`get_vlc2(9 位表, depth 3)`）、icc（无 mask，错误条件 `val > 7U` 的无符号比较从而排除负值，`depth 2`）、ipdopd（`val &= 7`，无错误条件，`get_vlc2(5 位表, depth 1)`）。
- 扩展解析 `ps_read_extension_data` 只接受 `ps_extension_id==0`；其余 id 直接返回 0 且不消费位。其内部每个包络各自读 `dt`，分别解码 ipd、opd，最后跳过 1 位 `reserved_ps`。
- VLC 表在 `ff_ps_init_common` 中按 10 张表的元数据统一初始化（表序：iid_df1/iid_dt1/iid_df0/iid_dt0/icc_df/icc_dt/ipd_df/ipd_dt/opd_df/opd_dt；条目数 61/61/29/29/15/15/8/8/8/8；符号偏移 -30/-30/-14/-14/-7/-7/0/0/0/0；iid·icc 用 9 位主表、ipd·opd 用 5 位）。构建算法即 FFmpeg 的规范哈夫曼流程：按表内顺序累加分配 MSB 对齐码值 → 填充二级/三级查找表（`len<0` 表示子表，未填充项 `{-1,0}`）。
- 解码 `get_vlc2`：主表命中即返回；`len<0` 时按子表基址 + 剩余位下钻（iid 最长 20 位 → 9+9+2 三级，icc 最长 14 → 二级，ipd/opd 单级）。
- 符号加偏移后的取值范围：iid 粗 [-14,14]（校验限 [-7,7]）、细 [-30,30]（校验限 [-15,15]）、icc [-7,7]（校验 [0,7]）、ipd/opd [0,7]。

---

## 4. 参数去量化与带重映射

- **IID**：`iid_par_dequant[46]` 直接给出线性强度比（粗 15 项 + 细 31 项，均按 1 dB 步进，即 `c = 10^(dB/20)`），索引 = 编码值 + 7（粗）或 +30（细），与 HA/HB 行号一致，无独立查表步骤。
- **ICC**：`icc_invq[8]` 给相关系数，`acos_icc_invq[8]` 给对应角度（0..π），直接进入 HA/HB 生成。
- **IPD/OPD**：索引 0..7 对应 π/4 步进相位，`ipdopd_sin[8]` / `ipdopd_cos[8]` 提供复数；用于 `pd_re_smooth` / `pd_im_smooth`。**没有** `ipdopd_par_dequant` 幅度表。
- **带重映射**：位流参数带数（10/20/34，ipd/opd 只有 5/11/17）可能与混合带数（20/34）不同。入口为 `remap34` / `remap20`：目标带数已一致时指针直接引用原数组，否则逐包络调 `map_idx_10_to_20` / `map_idx_34_to_20` / `map_idx_10_to_34` / `map_idx_20_to_34`（整数索引的复制与加权合并，34→20 侧遵循 ISO 表 8.46 的合并权重）。带宽切换时对历史 H 系数另有值映射 `map_val_20_to_34` / `map_val_34_to_20`（float 原地重排，`AAC_HALF_SUM(x,y)=(x+y)*0.5`）。

---

## 5. `ff_ps_apply` 整体流程

`ff_ps_apply(ps, L[2][38][64], R[2][38][64], top)`：`top`（SBR 最高子带 +1）先换算成子子带坐标 `top += NR_BANDS[is34] - 64`，把 `delay`/`ap_delay` 中高于 SBR 顶带的部分清零（这些子子带无能量），然后五段流水线：

```
hybrid_analysis   → L → Lbuf[91][32][2]（混合分析）
decorrelation     → Lbuf → Rbuf（去相关，湿信号）
stereo_processing → 原地混合 Lbuf/Rbuf（H 矩阵插值）
hybrid_synthesis  → Lbuf → L，Rbuf → R（综合回 QMF 域）
```

`L/R[2][38][64]`：38 = 6 重叠 + 32 当前，64 = QMF 子带。SBR 把 mono 谱放进 `L`，PS 输出左右到 `L`/`R`；仅 `ps->start` 为真时调用，否则 `R` 直接拷贝 `L`。

- **混合分析**：前 5 个 QMF 子带进 `in_buf` 的时隙 6..43。34 带模式把子带 0..4 拆成 32 个子子带（12+8+4+4+4，用 `f34_0_12` / `f34_1_8` / `f34_2_4`），其余 QMF 带 5..63 透传为子子带 32..90；20 带模式把子带 0..2 拆成 10 个（6+2+2，`f20_0_8` 与实滤波器 `g1_Q2`），带 3..63 透传为 10..70。收尾把时隙 32..37 前移到 0..5 供下帧窗口。辅助函数：`hybrid6_cx`（8 个原型带合并成 6 子子带）、`hybrid4_8_12_cx`（按 stride 写平面索引）、`hybrid2_re`（实滤波器，同相/反相拆分）。
- **去相关**：每参数带累加子带能量（`add_squares`）→ 瞬态检测（峰值衰减 0.76592833836465 + 0.25 的双平滑，得到 `transient_gain`）→ 分三区产生湿信号：全通区（`NR_ALLPASS_BANDS` 带，3 级全通 + 分数延迟 + `g_decay_slope` 衰减）、短延迟区（净延迟 14 时隙，只乘增益）、最高频带（净延迟 1 时隙）。延迟线每帧移位：`delay[0..13]` 保留上帧尾、`[14..45]` 为本帧；`ap_delay[m][0..4]` 来自上帧。带宽模式切换时复位全部瞬态/延迟状态。
- **立体声处理**：先把上一帧末包络的 H 系数拷到 `[0]` 槽作为插值起点 → 参数带重映射并按需做 `map_val_*` 与相位历史复位 → 每包络每参数带查 `H_LUT`（行 = `iid + 7 + 23*iid_quant`，列 = icc，元素 = {h11,h12,h21,h22}），有 ipd/opd 时用平滑表做相位旋转并写虚部层 → 每子子带按包络边界做逐时隙线性插值（`h_step`）并调用 `stereo_interpolate[0/1]`。插值区段为 `[border[e]+1, border[e+1]]`。
- **综合**：分析的逆——同 QMF 带的子子带求和，未拆分的带透传（`hybrid_synthesis_deint`）。34 带：0..31 → QMF 0..4，32..90 → 5..63；20 带：0..9 → QMF 0..2，10..70 → 3..63。

---

## 6. 8 个 PSDSP 函数（`aacpsdsp_template.c`）

1. `ps_add_squares_c`：`dst[i] += re²+im²`，按参数带累加子带能量。
2. `ps_mul_pair_single_c`：复数 × 实标量增益（延迟区输出）。
3. `ps_hybrid_analysis_c`：13 抽头对称复滤波器；用 `in[j]±in[12-j]` 的对称组合把 13 次复数乘降为 6 次 + 中心抽头，`stride` 决定输出布局（1 = 连续，32 = 平面别名）。
4. `ps_hybrid_analysis_ileave_c`：未拆分 QMF 带透传，`L[实/虚][时隙][带]` 转置成 `out[带][时隙]`。
5. `ps_hybrid_synthesis_deint_c`：第 4 条的逆。
6. `ps_decorrelate_c`：3 级直接 I 型全通链；先乘 `phi_fract` 做整体分数延迟，每级读 `ap_delay[m][n+2-m]`、乘 `Q_fract` 做分数延迟旋转、减去 `ag·x` 反馈，再写回 `ap_delay[m][n+5]`，末端乘 `transient_gain`。链路系数为 3 个固定常数乘 `g_decay_slope`。
7. `ps_stereo_interpolate_c`：无 ipd/opd，只用实部层 4 个系数逐时隙线性插值，`[l;r] = [h11 h21; h12 h22]·[s;d]`。
8. `ps_stereo_interpolate_ipdopd_c`：同上但用实部 + 虚部两层共 8 个系数，做复数混合（实部 = 实×实 − 虚×虚）。

---

## 7. 表清单与生成

- `aacpsdata.c`（静态）：`huff_sizes[10]`、`aacps_huff_tabs[242][2]`（10 张表的 {symbol, code_length}）、`huff_offset[10]`、`ff_k_to_i_20[71]` / `ff_k_to_i_34[91]`（子子带 → 参数带，ISO 表 8.48 / 8.49）。
- `aacps_common.c`（静态）：`num_env_tab`、`nr_iidicc_par_tab`、`nr_iidopd_par_tab`、`huff_iid` 选表。
- `ps_tableinit()` 运行时生成的四块（`aacps_tablegen.h`；`CONFIG_HARDCODED_TABLES=0`，由 `ff_ps_init()` 调一次）：
  - A. `pd_re_smooth` / `pd_im_smooth[512]`：三个量化相位的加权（0.25/0.5/1.0）合成后归一化到单位圆。
  - B. `HA` / `HB[46][8][4]`：由 `iid_par_dequant`、`icc_invq`、`acos_icc_invq` 用 `c1/c2` 与 α/β（A）或 ρ/μ/γ 的 atan2 形式（B）生成四个复系数。
  - C. 混合分析滤波器 `f20_0_8[8][8][2]`、`f34_0_12[12][8][2]`、`f34_1_8[8][8][2]`、`f34_2_4[4][8][2]`：由 7 抽头原型滤波器 `g0_Q8` / `g0_Q12` / `g1_Q8` / `g2_Q4` 按 `θ=2π(q+0.5)(n-6)/bands` 解析生成（实部 `cosθ`、虚部 `−sinθ`，第 7 列不用）。另有 `g1_Q2[7]`（实滤波器，偶抽头为 0）供 `hybrid2_re`。
  - D. 去相关表 `Q_fract_allpass[2][50][3][2]`、`phi_fract[2][50][2]`：由 `f_center_20[10]` / `f_center_34[32]`（子带中心频率）与链路分数延迟 0.43/0.75/0.347、整体 0.39 生成 `e^{-jπ·frac·f_center}`；k 超出表长后按 `k-6.5` 线性外推。`f_center` 用 double 计算、结果存 float。
- **本版本不用 Hann 窗**：若目标实现源自 VLC/faad 等并依赖 `hann_*` 表，须按第 C 条公式重新生成或以其实现为准。

---

## 8. 混合方式（20 带 / 34 带）

| 模式 | 触发 | 子带拆分 | 子子带数 | QMF 透传 |
|---|---|---|---|---|
| 20 带 | iid、icc 带数均 ≠34 | 带0→6、带1→2、带2→2 | 10 | 带 3..63 → 子子带 10..70（共 71） |
| 34 带 | iid 或 icc 带数 ==34 | 带0→12、带1→8、带2/3/4→4 | 32 | 带 5..63 → 子子带 32..90（共 91） |

混合矩阵 A/B 的选择为 `(PS_BASELINE || icc_mode < 3) ? HA : HB`。

---

## 9. 浮点宏等价

float 路径下 `INTFLOAT`/`UINTFLOAT`/`INT64FLOAT` 均为 `float`，`Q30/Q31` 恒等，`AAC_MUL*`/`AAC_MADD*`/`AAC_MSUB*` 退化为普通 IEEE 乘加，`AAC_HALF_SUM(x,y)=(x+y)*0.5`，`AAC_RENAME` 不加后缀。`DECLARE_ALIGNED(16,…)` 只要求 16 字节对齐（Zig 用 `align(16)`）。

---

## 10. 调用上下文与生命周期

```c
ff_ps_init_common();   // 10 张 VLC 表（全局一次）
ff_ps_init();          // ps_tableinit()：全部浮点表（全局一次）
ff_psdsp_init(&ps->dsp);
// 每帧：SBR 解析时 ff_ps_read_data(...)；QMF 域合成时（start==1）ff_ps_apply(...)
```

---

## 11. 移植注意点

1. **表构建**：本仓库未生成 `aacps_tables.h`，Zig 端须在初始化期复刻 `ps_tableinit()` 的四块生成，表全部只读。
2. **VLC**：最省事是照搬规范哈夫曼构建 + 二级查表（约 60 行），把 10 张 `{symbol, len}` 表原样搬为常量；数据为 u8 交错、stride 2。
3. **位读取**：MSB-first；`ff_ps_read_data` 在副本上解析、成功后推进宿主，可用一个封装 BitReader 实现。
4. **平面别名**：`hybrid4_8_12_cx` 依赖 `out[0][i+32*j]` 的别名技巧写 `out[j][i]`；Zig 直接写 `out[j][i]` 即可。
5. **跨帧状态**：`delay` / `ap_delay` / `peak_decay_*` / `H*[0]` 槽 / `opd_hist` / `ipd_hist` / `in_buf` 必须跨帧保留；`is34bands` 变化时按 §5 的规则复位。
6. **边界条件**：`bits_left` 约束（超限即整帧失败）、扩展长度循环（`cnt -= 2 + ext_bits`，`cnt<0` 报错）、伪造包络逻辑都要照搬。
7. **浮点精度**：float 路径无移位/舍入，`1/(stop-start)`、`1/hypot`、`sqrtf/atan2f` 按 C 语义即可，默认不要求与参考解码器位级一致。
8. **H_LUT 行索引**恒落在 [0,46)，icc 列 0..7；`start` 为 0 时应用端必须退化为 `R = L`。
