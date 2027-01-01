# FFmpeg AAC SBR（频谱带复制）Zig 移植规格

> 研究对象：FFmpeg `libavcodec` 的 float 路径（`USE_FIXED=0`）——`aacsbr_template.c`（非 USAC 路径）、`aacsbr.c`（`make_bands` / `exp2fi`）、`sbrdsp_template.c` / `sbrdsp.c`、`aacsbrdata.h`、`sbr.h`、`aacsbr.h`、`aac/aacdec_tab.c`（SBR VLC 表）。
> 本文只做结构与语义描述，不抄录上游源码，也不含 Zig 实现。
> 许可与溯源：上游 FFmpeg 为 LGPL-2.1-or-later，本移植属衍生作品、仍按 LGPL 处理，可与项目 AGPL-3.0 聚合分发（结论见 `docs/license-audit-2026-11.md`）。
> 范围：非 USAC 的 AAC（含 HE-AAC 的 SBR）；PS（参数立体声）是独立子系统，见 `aac-ps-porting-spec*.md`。

---

## 0. 总览：流水线与跨帧状态

```
比特流（每帧一次）
  ff_aac_sbr_decode_extension()
    ├─ read_sbr_header()   —— 头解析；spectrum_params 变化 → sbr->reset
    ├─ sbr_reset()         —— 若 reset：sbr_make_f_master() + sbr_make_f_derived()
    └─ read_sbr_data()     —— SCE/CPE：grid / dtdf / invf / envelope / noise（CPE 含 coupling）

PCM 处理（ff_aac_sbr_apply）
  ① sbr_qmf_analysis()      时域 → 32 子带复数 W（2× 过采样）
  ② sbr_lf_gen()            W → X_low（40 时间样本）
  ③ sbr_hf_inverse_filter() X_low → alpha0/alpha1（仅 start 帧）
  ④ sbr_chirp()             bw_array 平滑（仅 start 帧）
  ⑤ sbr_hf_gen()            X_low + alpha + bw → X_high
  ⑥ sbr_mapping()           env/noise/harmonic → e_origmapped / q_mapped / s_mapped
  ⑦ sbr_env_estimate()      从 X_high 估 e_curr
  ⑧ sbr_gain_calc()         gain / q_m / s_m 与限幅
  ⑨ sbr_hf_assemble()       X_high + gain/noise → Y（含正弦与噪声注入）
  ⑩ sbr_x_gen()             X_low / Y0 / Y1 → X（38 时间样本）
  ⑪ sbr_qmf_synthesis()     X → 时域（可 2× 下采样）
```

必须原样跨帧保留的状态：`kx[0]←kx[1]`、`m[0]←m[1]`（`kx_and_m_pushed` 控制）、`bs_freq_res[0]`、`t_env_num_env_old`、`e_a[0]`、`env_facs_q[0]` / `noise_facs_q[0]`、`bs_invf_mode[1]`、`s_indexmapped[0]`、分析缓冲 `analysis_filterbank_samples[1312]`、合成缓冲 `synthesis_filterbank_samples[2304]` + offset、`W` / `Y` 双缓冲与 `Ypos`、`g_temp` / `q_temp`（增益/噪声平滑历史）、`f_indexnoise`（`&0x1ff`）/ `f_indexsine`（`&3`）游标。

---

## 1. 类型与结构

float 路径：`INTFLOAT` / `AAC_FLOAT` = `float`，`AAC_SIGNE` = `unsigned`，`Q31/Q23` 恒等。

- **`SpectrumParameters`**：`bs_start_freq`(4) / `bs_stop_freq`(4) / `bs_xover_band`(3) / `bs_freq_scale`(2) / `bs_alter_scale`(1) / `bs_noise_bands`(2)，整个结构 `memcmp` 判定是否需要 reset。
- **`SBRData`**（每通道）：位流字段 `bs_frame_class` / `bs_num_env` / `bs_freq_res[9]`（`[0]` 存上帧末）/ `bs_num_noise` / `bs_df_env[9]` / `bs_df_noise[2]` / `bs_invf_mode[2][5]`（`[0]` 本帧、`[1]` 上帧）/ `bs_add_harmonic[48]` / `bs_amp_res`；状态 `analysis/synthesis_filterbank_samples`、`e_a[2]`、`bw_array[5]`、`W[2][32][32][2]`、`Ypos`、`Y[2][38][64][2]`、`g_temp[42][48]`、`q_temp[42][48]`、`s_indexmapped[9][48]`、`env_facs_q[9][48]`、`env_facs[9][48]`、`noise_facs_q[3][5]`、`noise_facs[3][5]`、`t_env[9]`、`t_env_num_env_old`、`t_q[3]`、`f_indexnoise`、`f_indexsine`。
- **`SpectralBandReplication`**：采样率、`start` / `ready_for_dequant` / `reset` / `id_aac`、`spectrum_params`、限幅与插值/平滑开关、`k[5]`（k0/k1/k2）、`kx[2]` / `m[2]`（当前 + 上帧）、`n_master`、`data[2]`、`n[2]`（low/high 频带数）、`n_q`、`n_lim`、频带表 `f_master[49]` / `f_tablelow[25]` / `f_tablehigh[49]` / `f_tablenoise[6]` / `f_tablelim[30]`、patch 表 `patch_num_subbands[6]` / `patch_start_subband[6]`、`X_low[32][40][2]`、`X_high[64][40][2]`、`X[2][2][38][64]`、`alpha0/alpha1[64][2]`、`e_origmapped` / `q_mapped` / `s_mapped` / `e_curr` / `q_m` / `s_m` / `gain`（均 `[8][48]`，`s_*` 为 uint8）、`qmf_filter_scratch[5][64]`。
- **替代项**：`mdct_ana` / `mdct`（`AVTXContext`）与 `SBRDSPContext` / `AACSBRContext` 函数指针表在 Zig 侧直接用自实现函数取代，无需保留上下文结构。

---

## 2. 常量与表

- `ENVELOPE_ADJUSTMENT_OFFSET = 2`（帧时间轴 0 对应 X 数组索引 2，HF 生成滤波有 2 抽头延迟）；`NOISE_FLOOR_OFFSET = 6`（`noise_facs = 2^(6−q)`）；`SBR_SYNTHESIS_BUF_SIZE = (1280−128)×2 = 2304`。
- 枚举：`bs_frame_class` = FIXFIX / FIXVAR / VARFIX / VARVAR；`EXTENSION_ID_PS = 2`；10 张 VLC 表序为 t/f × {env_1_5dB, env_bal_1_5dB, env_3_0dB, env_bal_3_0dB, noise_3_0dB, noise_bal_3_0dB}。`TYPE_SCE=0 / TYPE_CPE=1 / TYPE_CCE=2`。
- **`sbr_offset[6][16]`**（`aacsbrdata.h`，int8）：按 SBR 采样率选行（16k / 22.05k / 24k / 32k / 44.1k·48k·64k / 88.2k 以上共 6 行），列索引 = `bs_start_freq`；数值为 QMF 子带偏移量。
- **QMF 窗口**：`sbr_qmf_window_ds[320]`（分析 + 下采样合成，5×64 系数）、`sbr_qmf_window_us[640]`（全速率合成，10×64，关于 #320 对称，个别位置符号取反）。数值须原样浮点移植。
- **噪声表 `ff_sbr_noise_table[520][2]`**：前 512 项为 {实,虚} 伪随机序列，末尾重复前 8 项（仅供 SIMD 过读）；索引 `& 0x1ff`。
- **无 `vtab` 表**：本版去量化完全由 `exp2fi()` 完成，老实现/ISO 参考里的 vtab 无需移植。
- **SBR VLC**：`sbr_huffman_tab[][2]` 10 张，尺寸 `{121,121,49,49,63,63,25,25,63,25}`，偏移 `{−60,−60,−24,−24,−31,−31,−12,−12,−31,−12}`，9 位主表；解码值 = symbol + 偏移（env_1_5dB 可达 ±60、env_3_0dB ±31、bal ±12）。
- 其他小表（只列名与用途）：`exp2_tab[2]`（0.5 dB 步进）、`bw_tab[4]`（chirp 的 invf→bw 映射：0 / 0.75 / 0.9 / 0.98）、`limgain[4]`（−3/0/+3 dB 与 off）、`h_smooth[5]`（正弦平滑窗）、`bands_warped[3]`（限幅频带每倍频程系数）、`ceil_log2[6]`（`bs_pointer` 位宽）。

---

## 3. 辅助数学与去量化

- `make_bands(bands, start, stop, num_bands)`：把 `[start,stop]` 按几何级数分带，存**增量**（子带宽度）而非边界；`lrintf` 即四舍五入（Zig `@round`）。
- `exp2fi(x)`：用 IEEE 位操作精确构造 `2^x`（常规范围 `(x+127)<<23`，超界给 INFINITY / 次正规 / 0）。SBR 全部去量化都走它，是移植关键函数之一。
- `sbr_dequant`：非耦合时包络 `2^(q+6)`（`bs_amp_res=1`，3 dB 步进）或 `2^(q/2+6)`（1.5 dB 步进，用 `exp2_tab` 补半档）；噪声 `2^(6−q)`。耦合（CPE + `bs_coupling`）按 pan 公式在两通道间分解。因指数范围跨 2^6..2^133，用查表代替 `exp2fi` 不划算。

---

## 4. 比特流读取

位读取为 MSB-first（`get_bits(n)` / `get_bits1` / `skip_bits`）。

- **`read_sbr_header`**：置 `start=1`、`ready_for_dequant=0`；读 `bs_amp_res_header`、六项 spectrum 参数、2 位保留；`bs_header_extra_1/2` 控制 freq_scale / alter_scale / noise_bands 与 limiter/interpol/smoothing 是显式读取还是取默认（2/1/2 与 2/2/1/1）。spectrum 参数变化 → `reset=1`；仅 limiter_bands 变化且未 reset 时只重算限幅表。
- **`read_sbr_grid`**：先用上帧状态做预置（`bs_freq_res[0]`、`bs_amp_res`、`t_env_num_env_old`），再按 2 位 `bs_frame_class` 分支：
  - **FIXFIX**：`bs_num_env = 1<<2bit`（{1,2,4,8}，非 USAC 且 >5 报错）；单包络强制 1.5 dB；均匀网格 `(16+n/2)/n`；只读一个 freq_res 并复制到全部包络。
  - **FIXVAR**：尾部追加 0..3，读 `num_rel_trail` 后从尾向前按步长 2/4/6/8 生成边界；按 1 位一包络**逆序**读 freq_res。
  - **VARFIX**：`t_env[0]` 取 2 位，从头向后按步长生成，尾部固定为 `numTimeSlots`；freq_res 正序读。
  - **VARVAR**：同时读头/尾相对量与两组步长，包络数 ≤5。
  - 公共后处理：校验 `t_env` 严格单调、`bs_pointer` 合法；`bs_num_noise = (num_env>1)+1`；中间噪声边界 `t_q[1]` 由 `bs_pointer` 与 frame_class 共同决定；`e_a[0] = −(e_a[1] != 上帧 num_env)`、`e_a[1]` 由 `bs_pointer` 推出的 l_A（−1 表示无相邻包络、不参与平滑/允许 boost）。
- **`copy_sbr_grid`**（CPE 耦合）：只复制位流字段，状态字段（`bs_freq_res[0]`、`t_env_num_env_old`、`e_a[0]`）按本通道重新推导。
- **`read_sbr_dtdf`**：每包络 1 位 `bs_df_env`、每噪声层 1 位 `bs_df_noise`（1 = 时间差分，0 = 频率差分）。
- **`read_sbr_invf`**：先把本帧 invf 模式移入 `[1]` 槽，再读 `n_q` 个 2 位值（0 none / 1 low / 2 medium / 3 high）。
- **`read_sbr_envelope`**：`delta = (ch==1 && coupling) + 1`（耦合次通道量化步进翻倍）；`odd = n[1]&1`；码表与起始值位宽随耦合/`bs_amp_res` 选 4 种组合。时间差分时按频带对应关系（分辨率不变 / 低→高上采样 / 高→低下采样，索引由 `odd` 对齐）累加 t_huff 差值；频率差分时起点读 `bits` 位再沿频率累加 f_huff；每步校验 0..127；末尾把末行拷到 `[0]` 供下帧差分。noise 结构相同但用 5 位起始值、校验 0..30、层数用 `bs_num_noise`。
- **`read_sbr_extension`**：`EXTENSION_ID_PS` 调 PS 解析（`ff_ps_read_data` 返回消费位数并从 `num_bits_left` 扣除），其余 id 直接跳过剩余位。
- **SCE / CPE**：SCE 先读 1 位并跳过 4 位保留，然后 grid/dtdf/invf/envelope/noise + `bs_add_harmonic`（`n[1]` 位）；CPE 反之，耦合时 ch1 完全复制 ch0 的 grid 与 invf，包络/噪声仍各自解码（`ch=1` → bal 表 + `delta=2`）。
- **`read_sbr_data`**：按 `id_aac` 分派（SCE/CCE 单通道、CPE 双通道），失败即 `sbr_turnoff`；随后 `bs_extended_data`：4 位长度（=15 再读 8 位续）转位数，循环 `num_bits_left -= 2 + read_sbr_extension(...)` 直到 ≤7 位，负值报错、余位跳过。

---

## 5. 频带表生成

- **`sbr_reset`**：`sbr_make_f_master` → 成功后 `sbr_make_f_derived`；任一失败即 `sbr_turnoff`（纯上采样兜底）。
- **`sbr_make_f_master`**：按采样率选 `sbr_offset` 行；以 3000/4000/5000 Hz 基准换算出 `start_min` / `stop_min` → `k[0]`；`k[2]` 由 `bs_stop_freq` 分三种情形（累加 `make_bands` 结果 / `2·k[0]` / `3·k[0]`）并裁到 64；校验 `k[2]−k[0]` 不超过该采样率的上限（fs≤32k:48、44.1k:35、≥48k:32）。随后按 `bs_freq_scale` 分两条路径生成 `f_master`：`freq_scale==0` 时等宽分带（步长 = `alter_scale+1`）；否则两段式（`two_regions` 由 `49·k2 > 110·k0` 判定）用 `make_bands` + 排序 + 累加成边界，`bs_alter_scale` 通过 `invwarp` 影响第二段，重叠时收缩两端子带。最后校验 `n_master>0` 且 `bs_xover_band < n_master`。
- **`sbr_make_f_derived`**：`n[1] = n_master − bs_xover_band`、`n[0] = (n[1]+1)>>1`；`f_tablehigh` 由 `f_master` 截取，`kx[1]` / `m[1]` 由其首末值给出（校验 `kx+m ≤ 64`、`kx ≤ 32`）；`f_tablelow` 取 `f_tablehigh` 隔点采样（按 `n[1]` 奇偶对齐）；`n_q = max(1, round(bs_noise_bands·log2(k2/kx)))`（>5 报错），`f_tablenoise` 用增量式均分取子集；然后 `sbr_hf_calc_npatches` + `sbr_make_f_tablelim`，并清零噪声游标。
- **`sbr_hf_calc_npatches`**：以 `k[0]`（master start band）与 ≈1 kHz 对应的 `goal_sb` 为参照，在 `f_master` 上向低扫描切 patch，用 `odd = (sb + k[0]) & 1` 保证源/目标子带奇偶一致（QMF 混叠对齐）；规范限 5 个（实际容 6），末 patch 宽度 <3 时丢弃；输出每 patch 的源起始子带与宽度。
- **`sbr_make_f_tablelim`**：`bs_limiter_bands > 0` 时把 `f_tablelow` 与 patch 边界合并排序，按"每倍频程至少 `bands_warped[limiter_bands−1]` 带"聚合去冗余，patch 边界优先保留，得到 `n_lim`；否则只留首末两个边界（`n_lim=1`）。
- **`sbr_turnoff`**：`start=0`、`kx[1]=32`（规范笔误）、`m[1]=0`、`e_a[1]=−1`、spectrum 参数置 −1。

---

## 6. QMF 分析 / 合成

- **MDCT 约定**（`ff_aac_sbr_ctx_alloc_init`）：分析 `AV_TX_FLOAT_MDCT`、inv=1、len=64、scale `−2·32768`；合成同参数但 scale `1/(64·32768)`。逆向半长：输入 64 系数 → 输出 64 样本（配重叠相加）。
- **`sbr_qmf_analysis`**：先把分析缓冲左移 288 样本历史，再拷入本帧 `numTimeSlots×64` 时域样本；每步（共 `2·numTimeSlots` 次）：
  `vector_fmul_reverse`（320 抽头窗口倒序加窗）→ `sum64x5`（5 段折叠成 64 点）→ `qmf_pre_shuffle`（64 实值 → 解析信号）→ 逆向 MDCT → `qmf_post_shuffle`（64 系数 → 32 复数子带），每次前进 32 样本。
- **`sbr_qmf_synthesis`**：`div=1` 用 ds 窗口、`div=0` 用 us 窗口；环形缓冲 `v[2304]` 在 `v_off < step` 时回绕（搬 1152/576 样本）。下采样路径：实部取反 + 虚部逆序拼到高半 → 1 次 MDCT → `qmf_deint_neg`（64 输出）；全速率路径：`neg_odd_64`（虚部奇序取负）→ 2 次 MDCT → `qmf_deint_bfly`（128 输出）。最后用 10 段多相窗口做 `vector_fmul` + 9 次 `vector_fmul_add`（段偏移 0/192/256/448/512/704/768/960/1024/1216），每步输出 64（或 32）样本。
- 数学本质：2× 过采样 32 带复分析/合成滤波器组；`sum64x5` 是 320 抽头原型滤波器按 64 周期折叠，pre/post shuffle 完成实→解析变换。

---

## 7. sbrdsp 函数（11 个）

| 函数 | 语义 |
|---|---|
| `sbr_sum64x5` | 5 段（64 间隔）折叠相加 |
| `sbr_qmf_deint_bfly` | 合成全速率：实/虚两路 MDCT 输出蝴蝶组合成 128 样本 |
| `sbr_neg_odd_64` | 奇下标取负（C 用异或符号位，含 ±0 语义） |
| `sbr_qmf_pre_shuffle` | 分析：64 → 128，把 `sum64x5` 结果重排为 MDCT 输入（含符号翻转） |
| `sbr_qmf_post_shuffle` | 分析：64 实值 → 32 个 {虚,实} 对，索引映射必须精确 |
| `sbr_qmf_deint_neg` | 合成下采样：偶序直取、奇序取反，拼 64 输出 |
| `sbr_sum_square` | 复数模方求和（实部平方 + 虚部平方），`n` 必为偶数 |
| `sbr_autocorrelate` | 由 40 点复数序列算 lag0/1/2 自相关，输出 `phi[3][2][2]`（含 x[0] 与含 x[38]/x[39] 两个版本） |
| `sbr_hf_gen` | 复 2 阶 FIR：`X_high[i] = X_low[i] + (alpha0·bw)·X_low[i−1] + (alpha1·bw²)·X_low[i−2]` |
| `sbr_hf_g_filt` | 时间切片 `ixh = i + ENVELOPE_ADJUSTMENT_OFFSET` 上乘增益 |
| `sbr_hf_apply_noise` | 有正弦则注入正弦分量、否则注入噪声表值；4 个变体按 `indexsine` 选相位（(±1,0) 或 (0,±s)，`s` 由 `kx` 奇偶定） |

---

## 8. 信号处理函数

- **`sbr_lf_gen`**：`t_HFGen = 8`；本帧 `W[buf][i−8][k]` 写 `X_low[k][8..i_f+8)`，切缓冲后上帧 `W[prev][i+i_f−8][k]` 写 `X_low[k][0..8)`；`X_low[k][t]` 的时间轴 = 上帧后 8 slot + 本帧 32 slot（k 上限分别为 `kx[1]` / `kx[0]`）。
- **`sbr_hf_gen`**：按 patch 逐子带调用 `dsp.hf_gen`，源 = `X_low[patch_start+x]`、目标 = `X_high[k]`（均偏移 `+2`），bw 取该子带所属噪声带（`g` 由 `f_tablenoise` 推进）；未覆盖的高带清零。
- **`sbr_x_gen`**：`i_Temp = max(2·t_env_num_env_old − i_f, 0)`；低带用 `X_low[k][i+2]`（前段配 `kx[0]`、后段配 `kx[1]`），高频前段用上帧 `Y0[i+i_f]`、后段用本帧 `Y1[i]`（只到 `i_f`）。
- **`sbr_mapping`**：包络因子按 `f_tablehigh`/`f_tablelow` 摊到 QMF 子带（`e_origmapped[e][m−kx[1]]`）；噪声因子按 `f_tablenoise` 摊（`k = (num_noise>1) && (t_env[e] ≥ t_q[1])` 选噪声层）；正弦标记把 `bs_add_harmonic` 摊到带中点，条件为"本包络不是 l_A 或上帧该子带已有正弦"；随后带内任一子带有正弦则整带置 `s_mapped`；末尾把末行拷到 `s_indexmapped[0]`。`kx[1]` 与表首不一致时报错并 `sbr_turnoff`。
- **`sbr_env_estimate`**：`bs_interpol_freq` 时逐子带独立估计（`0.5/(时长)` 加权）；否则按频带分组，先求带内子带能量平均值再铺回。`ilb = 2·t_env[e] + 2`，`ilb ≥ 40` 直接返回。
- **`ff_aac_sbr_apply`**：处理 `downsampled` / `nch` / `numTimeSlots`（960 帧为 15）；`kx`/`m` 的 push-pop；`start` 时先 `sbr_dequant`；每通道 QMF 分析 → `lf_gen` → `Ypos ^= 1`，`start` 时依次做逆滤波、chirp、HF 生成、mapping/env_estimate/gain_calc/hf_assemble（mapping 失败则跳过后续三块），最后 `x_gen`；PS 若启用则在 `X` 上做 `ff_ps_apply`；末尾逐通道 `qmf_synthesis`。

---

## 9. 移植注意点与结论性经验

1. **位级操作**：`exp2fi` 用 `@bitCast` 构造 `f32`；`neg_odd_64` 与 shuffle 的取反 FFmpeg 用异或符号位（对 ±0 也翻转），要 bit-exact 就跟位操作，不要直接 `*=-1`。
2. **Huffman**：直接搬 10 张 `{symbol,length}`，构建 9 位查表；解码值 = symbol + 偏移。
3. **MDCT 是最大风险点**：必须自实现 64 点"逆向 MDCT"，并与 av_tx 的半长、窗口、中心对齐定义及两处缩放完全一致，否则增益会系统性偏差。
4. **跨帧状态**：`Ypos`、`kx[0]/m[0]`、`env_facs_q[0]`、`noise_facs_q[0]`、`s_indexmapped[0]`、`bs_invf_mode[1]`、`e_a[0]`、两个游标、分析 `x[1312]` 与合成 `v[2304]+offset` 都要精确保持。
5. **时间轴单位是半个 slot**（2× 过采样），`t_env ∈ [0,16]`（960 帧为 15）；X/Y 时间维 38/40 与 `ENVELOPE_ADJUSTMENT_OFFSET=2` 必须一致。
6. **降级路径**：各 `return -1` / `AVERROR_INVALIDDATA` 都触发 `sbr_turnoff`（退化为纯上采样），下一帧重新 reset —— 这条容错链必须保留。
7. **范围限制**：本文只覆盖非 USAC 路径（FIXFIX 上限 5、无 `inter_tes`、dtdf 非独立模式）；USAC 需额外分支。PS 是独立子系统，`EXTENSION_ID_PS` 不移植时可整段跳过，不影响单声道/纯 SBR。
