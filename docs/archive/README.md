# 归档文档（docs/archive）

**已完结、已废弃或被取代**的设计稿与历史快照，仅作溯源，**不是现行规范**。现行文档在 `docs/` 根目录，冲突以现行文档为准。归档文件多已压缩为「结论 + 关键数字」摘要，完整原文见 git 历史；文件内相互引用可能指向旧路径，不再维护。

| 归档文件 | 原状态 → 归档理由（现行替代） |
|---|---|
| `audio-kernel-no-ffmpeg.md` | C11 内核设计稿，语言改用 Zig 后废弃 → `../audio-kernel-zig.md` |
| `engine-builder-plan.md` | 运行时 tcc 自编译规划，与 build.zig 冲突，冻结 → `../audio-kernel-zig.md` |
| `engine-master-worker-scheduling.md` | 线程模型设计稿，已被常驻池取代 → `../eraaudio-runtime-v2.md` |
| `engine-master-pool-design.md` | 常驻池设计稿，实现已偏离设计 → `../audio-kernel-zig.md` |
| `engine-event-push-plan.md` | 事件推送规划，已落地 → `../platform-native-bridge.md` |
| `engine-integration-bench.md` | 引擎集成与基准速记（2026-09）→ `../eraaudio-startup-and-scheduling.md` |
| `archoera-robustness-score.md` | 健壮性评分（2026-08 过期基线） |
| `robustness-improvement-plan.md` | 同上配套计划，过期 |
| `format-gap-analysis.md` | 格式缺口分析，与三维矩阵重叠 → `../format-support-matrix.md` |
| `aac-ps-porting-spec.md`、`aac-ps-porting-spec-2.md`、`sbr-porting-spec.md` | AAC-PS / SBR 移植规格，已完成 → `../audio-kernel-zig.md` §9.5 |
| `audio-decoder-audit-2026-12-14.md` | 解码性能审计，首轮已实施 |
| `decode-optimization.md` | 解码提速工作稿，已落地 → `../audio-kernel-zig.md` §8 |
| `flac-optimization.md` | FLAC 专项优化，已执行 |
| `benchmark-2026-09-10.md`、`benchmark-industry-2026-09-05.md`、`benchmark-2026-09-21.md`、`test-suite-2026-09-10.md`、`test-suite-2027-01-01.md` | 基准 / 测试快照，已被后续轮次取代 → `../audio-kernel-zig.md` §8 |
| `CROSS_PLATFORM_CAPABILITY_IMPROVEMENT.md` | 平台能力建议稿，被 bridge 设计取代 → `../platform-native-bridge.md` |
| `platform-capability-facade.md` | 平台能力外观设计稿，已并入 bridge → `../platform-native-bridge.md` |
| `ffi-libs-layout-plan.md` | FFI 库布局规划，已实施 → `../architecture.md` |
| `device-bound-vault-plan.md` | 设备绑定方案，已废弃 → `../vault-security-notes.md` |
| `credential-vault-plan.md` | 凭据保险库规划，已实施 → `../vault-enhanced-scheme.md` |
| `security-review-2026-10-11.md` | 安全评审台账，各批已完成 → `../supply-chain.md`、`../vault-security-notes.md` |
| `third-party-source-migration-report.md` | 第三方音源迁移调研，结论已采纳 |
| `agpl-v4-upgrade-policy.md` | 许可策略，已取消 → `../licensing.md` §2 |
| `bilibili-source-port-plan.md` | Bilibili 音源对齐计划，P0/P1 已落地 → `../kuwo-source.md` 同构说明 |
| `cover-storage-plan.md` | 封面存储方案，已落地 → `../runtime-resource-optimization.md` §4.6 |
| `cross-lingual-search-upgrade-plan.md` | 跨语言搜索灰度计划，T1 已落地 → `../search-spec-v1.md` |
| `local-search-index-plan.md` | v7 / FTS5 时代设计稿 → `../search-spec-v1.md` |
| `local-search-indexer-rewrite-plan.md` | 索引器重写方案，S0–S4 已落地 → `../search-spec-v1.md` |
| `local-search-indexer-t314-gate.md` | T3.10–T3.15 门禁实测记录 → `../search-spec-v1.md` |
| `local-search-indexer-references.md` | 外部实现参照调研 → `../search-spec-v1.md` |
| `local-search-recall-precision-audit.md` | 召回精度审计 → `../search-spec-v1.md` |
| `local-search-indexer-rounds.md` | 索引器逐轮实施记录 → `../search-spec-v1.md` |
| `rendering-reference-research.md` | 外部合成器渲染调研，未实施 → `../player-render-optimization.md` |
| `MEMORY_AND_TRIMMING_DEEP_DIVE.md` | 内存治理规划稿，被取代 → `../runtime-resource-optimization.md` |
| `platform-native-bridge-history.md` | 桥接 Zig 后端迁移史 → `../platform-native-bridge.md` |
