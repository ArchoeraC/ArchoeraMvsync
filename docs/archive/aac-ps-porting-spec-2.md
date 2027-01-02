# AAC 参数立体声（PS）移植规格（续）——去相关、立体声处理、综合、DSP、表与 VLC

> 本文是 `aac-ps-porting-spec.md` 的续篇，覆盖去相关、立体声处理、综合、8 个 PSDSP 函数、表生成与 VLC 构建。
> 研究对象同为 FFmpeg `libavcodec` 的 float 路径（`USE_FIXED=0`）：`aacps.c`、`aacps_common.c`、`aacpsdata.c`、`aacps.h`、`aacpsdsp_template.c` / `aacpsdsp.h`、`aacps_tablegen.h` / `aacps_tablegen.c` / `aacps_tablegen_template.c`、`vlc.c`（`ff_vlc_init_from_lengths` / `build_table`）、`get_bits.h`（`get_vlc2`）。
> 许可与溯源：上游 FFmpeg 为 LGPL-2.1-or-later，本移植属衍生作品、仍按 LGPL 处理，可与项目 AGPL-3.0 聚合分发（结论见 `docs/license-audit-2026-11.md`）。

前置事实（已核实）：

- `CONFIG_HARDCODED_TABLES = 0`，`ps_tableinit()` 在运行时由 `ff_ps_init()` 调用一次，浮点表全部运行时生成；`aacps_tables.h` 只是独立工具 `aacps_tablegen.c` 的输出，仅供硬编码构建使用。
- `PS_BASELINE = 0`，所有 `!PS_BASELINE` 条件恒真。
- float 路径：`INTFLOAT = UINTFLOAT = INT64FLOAT = float`，`Q30/Q31` 恒等，`AAC_MUL/MADD/MSUB` 即普通 IEEE 乘加。
- `VLCElem = {int16 sym; int16 len;}`，4 字节。

---

## 1. `ff_ps_apply` 流水线要点

`top`（SBR 最高子带 +1）先变子子带坐标：`top += NR_BANDS[is34] - 64`（20 带 +7 / 34 带 +27）。随后把 `delay[top..]` 与（当 `top < NR_ALLPASS_BANDS`）`ap_delay[top..]` 清零——SBR 顶带以上无能量。

五段：`hybrid_analysis → decorrelation → stereo_processing → hybrid_synthesis ×2`。**注意原地复用**：`L[2][38][64]` 既是分析输入又是综合输出；`Lbuf` 先作分析输出、再作混合的干信号 `s`，`Rbuf` 是湿信号 `d`，混合结果分别综合到 `L` / `R`。

---

## 2. 混合分析辅助函数

- `hybrid6_cx`（20 带，QMF 带 0 拆 6）：`hybrid_analysis` 以 `stride=1` 产出 8 个原型带，按 `6,7,0,1,(2+5),(3+4)` 合并成 6 个子子带。
- `hybrid4_8_12_cx`（34 带）：`stride=32`、基址 `out[0]+i`，靠平面别名写 `out[j][i]`；N=12/8/4 分别对应子带 0/1/2..4，写入 `out+0/12/20/24/28`。滤波器列 `[8][2]` 只用 0..6（中心抽头 6 + 对称对 0..5），第 7 列是存储余量。
- `hybrid2_re`（20 带，QMF 带 1、2 各拆 2）：实滤波器 `g1_Q2`，只读奇抽头 1/3/5 的对称对；`reverse` 决定哪个输出取同相、哪个取反相（带 1 呼 `reverse=1`、带 2 呼 `reverse=0`）。

---

## 3. 去相关（`decorrelation`）

延迟线维护（每带每帧）：`delay[k][0..13] ← 旧 [32..45]`、`delay[k][14..45] ← 本帧 s[k][0..31]`；`ap_delay[k][m][0..4] ← 旧 [32..36]`，其余在 `decorrelate` 内逐时隙写入（`ap_delay[k][m][5..36]`）。

k 连续递增分三区：

| 区 | 范围 | 处理 |
|---|---|---|
| A 全通区 | `[0, NR_ALLPASS_BANDS)` | 3 级全通链；`g_decay_slope = clip(1 − 0.05·(k − DECAY_CUTOFF), 0, 1)`；`decorrelate(out[k], delay[k]+12, ap_delay[k], phi_fract, Q_fract_allpass, transient_gain[b], …)` |
| B 短延迟区 | `[NR_ALLPASS_BANDS, SHORT_DELAY_BAND)` | 读 `delay[k]+0`，净延迟 14 时隙，只乘瞬态增益 |
| C 最高频带 | `[SHORT_DELAY_BAND, NR_BANDS)` | 读 `delay[k]+13`，净延迟 1 时隙，只乘瞬态增益 |

delay 的绝对时间 = 索引 − 14，因此 A 区读 `[12..43]` 等价于公式里的 `z^-2`。

瞬态检测：`peak_decay_factor = 0.76592833836465`、平滑系数 0.25、冲击系数 1.5；`transient_gain = (denom > power_smooth) ? power_smooth/denom : 1`。三个平滑状态跨帧持久。换带宽（`is34 != is34bands_old`）时清 `peak_decay_nrg` / `power_smooth` / `peak_decay_diff_smooth` / `delay` / `ap_delay`。

参考传递函数（注释形式）：`H[k][z] = z^-2 · phi_fract[k] · Π_m (Q_fract[m]·z^-link_delay − a[m]·g) / (1 − a[m]·g·Q_fract[m]·z^-link_delay)`，`d = transient_gain · H · s`。逐位行为以 `ps_decorrelate_c` 的实现（error 型直接 I 型全通）为准，公式分子只是理论写法。

---

## 4. 立体声处理（`stereo_processing`）

1. **H_LUT 选择**：`icc_mode < 3` 用 `HA`，否则用 `HB`；索引 `H_LUT[iid 行][icc 列][0..3]` = {h11,h12,h21,h22}。
2. **插值起点**：把上一帧末包络（槽 `num_env_old`）的 H11..H22 实/虚两层各拷到 `[0]` 槽，保证本帧首包络从上一帧末连续。
3. **带重映射**：`remap34` / `remap20`（带数已相同则直接引用原数组）；带宽切换（20↔34）时对 `[0]` 槽 H 系数做 `map_val_20_to_34` / `map_val_34_to_20` 值映射并 `ipdopd_reset` 清相位历史。
4. **H 系数生成**：每包络每参数带查表，行 = `iid + 7 + 23*iid_quant`（粗 0..14 / 细 15..45），列 = icc(0..7)。启用 ipd/opd 且 `b < NR_IPDOPD_BANDS` 时：
   - `opd_idx = opd_hist[b]*8 + opd_mapped[e][b]`（0..511），`ipd_idx` 同理；查 `pd_re_smooth` / `pd_im_smooth` 得复数。
   - `*_hist[b] = idx & 0x3F`（6 位保留最近两个相位）；首帧复位为 0。
   - h11/h21 乘 opd、h12/h22 乘 `opd·ipd` 的复积，实部写 `[0]` 层、虚部写 `[1]` 层；无 ipd/opd 时只写实部层。
   - 平滑表索引 = `pd_old*64 + pd_prev*8 + pd_new`，与该 `hist*8 + new` 编码恰好一致。
5. **包络间插值**：每子子带 `k` 取 `b = k_to_i[k]`，起点 = `H*[e][b]`、步长 = `(H*[e+1][b] − 起点)/width`（`width = 1/(stop-start)`，为 0 时取 1），区间 `[border[e]+1, border[e+1]]`。启用 ipd/opd 时特定子子带虚部取负：34 带 `k∈[9,13]`、20 带 `k∈[0,1]`（解码器既定怪癖）。

**必须复刻的怪癖**：`b >= NR_IPDOPD_BANDS` 时不写 `H*[1][e+1][b]`，但插值读所有 b 的虚部层，跨帧残留值因此会被使用——H 数组须作为持久状态、初始化为 0 且**永不显式清零**。

---

## 5. 综合（`hybrid_synthesis`）

分析的逆：同 QMF 带的多个子子带求和，未拆分的带由 `hybrid_synthesis_deint` 透传。

- 34 带：子带 0 = 子子带 0..11 之和、子带 1 = 12..19、子带 2/3/4 = 20..23 / 24..27 / 28..31；子子带 32..90 → QMF 5..63。
- 20 带：子带 0 = 子子带 0..5、子带 1 = 6..7、子带 2 = 8..9；子子带 10..70 → QMF 3..63。
- 只写时隙 `n∈[0,32)`，QMF 重叠区不动。

---

## 6. 8 个 PSDSP 函数

| 函数 | 语义要点 |
|---|---|
| `ps_add_squares_c` | `dst[i] += re²+im²`，不重叠，按参数带累加能量 |
| `ps_mul_pair_single_c` | 复数 × 实标量（延迟区 B/C 的输出） |
| `ps_hybrid_analysis_c` | 13 抽头对称复滤波：`in[j]±in[12−j]` 组合把 13 次复乘降为 6 次 + 中心抽头（中心只用实部系数）；`stride` 决定输出布局 |
| `ps_hybrid_analysis_ileave_c` | 未拆分带透传：（时隙×带）→（带×时隙）转置；调用时基址已偏移（`out+7` / `out+27`），`i` 是起始带 3 / 5 |
| `ps_hybrid_synthesis_deint_c` | 上条的逆，读 `in[i..63]`、写 `out[band i..63]` |
| `ps_decorrelate_c` | 3 级直接 I 型全通：`ag[m]=a[m]·g_decay_slope`；每级读 `ap_delay[m][n+2−m]`（链间错位 m=0→+2、1→+1、2→+0），`error = Q·y_delayed − ag·x`，写回 `ap_delay[m][n+5] = x + ag·error`；末端乘瞬态增益。单级传递函数 `(1 − ag²)/(1 − ag·Q·z^-d)` |
| `ps_stereo_interpolate_c` | 实数混合 `[l;r] = [h11 h21; h12 h22]·[s;d]`，只读实部层，逐时隙累加 `h_step` |
| `ps_stereo_interpolate_ipdopd_c` | 复数混合，实部层 + 虚部层共 8 个系数；实部 = 实×实 − 虚×虚，虚部 = 实×虚 + 虚×实 |

`ap_delay` 读写索引合法性：读 `[n+2−m]` ∈ [0,33]、写 `[n+5]` ∈ [5,36]（数组宽 37）；帧内链路内回读滞后 3/4/5 时隙，跨帧由 5 元素移位衔接。

---

## 7. 表清单

- 静态表（`aacpsdata.c` / `aacps_common.c`）：`huff_sizes`、`huff_offset`、`aacps_huff_tabs`（10 张 {symbol, code_length}，共 242 条）、`ff_k_to_i_20/34`、`huff_iid` 选表、`num_env_tab`、`nr_iidicc_par_tab`、`nr_iidopd_par_tab`。
- 运行时表（`ps_tableinit` 四块）：`pd_re_smooth`/`pd_im_smooth`（相位平滑）、`HA`/`HB`（混合矩阵）、四个混合分析滤波器（由原型滤波器解析生成）、`Q_fract_allpass`/`phi_fract`（去相关）。
- 源码常量（`static` 于 `ps_tableinit` / `aacps.c`）：`iid_par_dequant`、`icc_invq`、`acos_icc_invq`、`ipdopd_sin/cos`、`g0_Q8`/`g0_Q12`/`g1_Q8`/`g2_Q4`、`g1_Q2`、`f_center_20/34`、链路分数延迟 0.43/0.75/0.347、整体 0.39。
- 10 张 VLC 查找表：`ff_ps_init_common` 运行时构建（见 §8）。
- `aacps_tablegen.c` 是独立工具（`main()` 打表），只在 `CONFIG_HARDCODED_TABLES=1` 时用；本仓库为 0，Zig 移植在初始化期直接执行四个生成块即可。

---

## 8. VLC 表与解码

表元数据（`ff_ps_init_common` 按枚举顺序建表）：iid 两张 df/dt 各 61 条（偏移 −30、主表 9 位）、粗量化两张各 29 条（偏移 −14）、icc df/dt 各 15 条（偏移 −7、9 位）、ipd/opd 四张各 8 条（偏移 0、5 位）。符号字段与码长字段都是 u8、stride 2。

- **规范哈夫曼分配**：按表内顺序累加码值，`code += 1 << (32−len)`，码值 MSB 对齐；每次分配须与 `(32−len)` 位对齐，`len ≤ 3·nb_bits`。
- **二级/三级查表**：`len ≤ nb_bits` 时把 `2^(nb_bits−len)` 个表项填同一 `{symbol,len}`（同前缀填充必须一致）；`len > nb_bits` 时主表该前缀填 `{子表基址, −子表位宽}` 并递归建子表（子表位宽 = 剩余位、上限 `nb_bits`）；未填充项 `{-1,0}`。
- **解码**：主表命中即 `skip len` 返回；`len<0`（`max_depth>1`）时按 `sym + 新读的 |len| 位` 下钻，iid 最多两级（最长 20 位 = 9+9+2）、icc 一级、ipd/opd 不换级。
- 符号加偏移后取值：iid 粗 [−14,14]（校验限 [−7,7]）、细 [−30,30]（限 [−15,15]）、icc [−7,7]（校验 [0,7]）、ipd/opd [0,7]。

---

## 9. 参数带重映射函数

- `map_idx_10_to_20`：一对二复制（`[2b] = [2b+1] = par[b]`），非 full 时另置 `[10]=0`。
- `map_idx_34_to_20`：按 ISO 表 8.46 加权合并（相邻带取平均或 1:2 加权，末段 4 合 1），`full=0` 只算前 11 带。
- `map_idx_10_to_34` / `map_idx_20_to_34`：一对多展开（低带复制到多个高位带），`full` 决定是否铺到 33。
- `map_val_20_to_34` / `map_val_34_to_20`：H 系数（float）的**原地**值映射，公式与 `map_idx_*` 同构但用 `×0.5` / `×1/3` / `×0.25` 的 `AAC_HALF_SUM` 类推。
- **顺序敏感**：`map_val_20_to_34` 必须从索引 33 递减写（高位先写，避免覆盖尚未读取的低位），`map_val_34_to_20` 从低向高写（先用旧值）。int8 索引映射与 float 值映射不可混用。

---

## 10. 跨帧状态与初始化

必须跨帧保留的 `PSContext` 字段：

| 字段 | 何时修改 |
|---|---|
| `common`（解析结果） | 每帧 `ff_ps_read_data` 覆盖 |
| `in_buf[5][44][2]` | 混合分析（移位 6 槽） |
| `delay[91][46][2]` | 去相关（每带移位 14+32）/ `ff_ps_apply` 顶部清零 |
| `ap_delay[50][3][37][2]` | 去相关（5 元素移位 + 逐时隙写） |
| `peak_decay_nrg` / `power_smooth` / `peak_decay_diff_smooth[34]` | 瞬态检测 |
| `H11..H22[2][6][34]` | 立体声处理（`[0]` 槽 + 每包络一槽） |
| `Lbuf` / `Rbuf[91][32][2]` | `ff_ps_apply` 内部工作缓冲 |
| `opd_hist` / `ipd_hist[34]` | 相位平滑历史 |

带宽切换复位：去相关侧清五个状态数组；立体声侧对 `[0]` 槽做值映射 + 清相位历史。初始化顺序：`ff_ps_init_common()` → `ff_ps_init()` → `ff_psdsp_init()`（各一次）。

---

## 11. 移植注意点补充

1. **表生成**：四块全部在 Zig 初始化期执行（`std.math` 的 cos/sin/atan2/hypot/sqrt）；`f_center` 用 f64 中间量再转 f32，D 块的 `theta` 为负。
2. **`map_val_*` 顺序**：保持与 C 相同的求值顺序，别让重排优化读到被覆盖的旧值。
3. **平面别名**：`hybrid4_8_12_cx` 的 `out[0][i+32*j]` 在 Zig 里直接写 `out[j][i]`。
4. **`H*[1][e+1][b]` 残留**：不写虚部层的带要保持旧值（见 §4），H 数组不得清零。
5. **`ap_delay` 回读错位**：读 `[n+2−m]`、写 `[n+5]`，且同 n 内 m 递增串行级联，移植须保持内层顺序。
6. **VLC 构建**：`build_table` 递归会就地改写 `codes[i].bits/.code`（Zig 需传可变切片）；子表 `sym` = 基址、`len` = 负位宽。
7. **位读取**：MSB-first，`ff_ps_read_data` 在副本上解析、成功后 `skip_bits_long` 推进宿主。
8. **浮点**：默认不要求与参考解码器逐位一致；`UINTFLOAT` 强制转换在 float 下无操作。
