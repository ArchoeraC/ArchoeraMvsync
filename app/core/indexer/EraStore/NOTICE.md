# EraStore 文件格式与标识方案（NOTICE）

EraStore 的物理索引格式、文件头的格式/来源标识、Manifest 版本锚与文档标识规则，
均由 **Archoera && BetaStudio2** 原创实现，随本仓库以 **AGPL-3.0-or-later** 授权
（完整正文见仓库根 `LICENSE`，第三方依赖登记见
`app/core/indexer/THIRD-PARTY-LICENSES.md`）。

## 1. 格式标识

索引文件头与 Manifest 携带来源/许可标识，用于展示与显式检查（`era-index header --check-license`，
仅警告）。默认静默跳过，**不参与打开判定**；这些标识属于物理格式的一部分，
**不是许可条款**，对 AGPL 授予的权利范围没有增减。

## 2. 再分发与移植义务

1. 再分发或衍生作品须整体遵守 AGPL-3.0：保留版权与许可声明、标明修改日期与内容、
   向接收者提供对应源码（含通过网络提供服务的情形）。
2. 将本方案并入其他项目时，该项目须能同时满足 AGPL-3.0。GPL-2.0-only、闭源许可、
   SSPL / BSL 等与 AGPL-3.0 不兼容，无法据此组合分发；把本仓库代码复制进其他仓库
   也不会改变其许可。
3. 使用自动化工具或 AI Agent 修改、移植、再分发时，不改变许可归属，相关成果同样受
   AGPL-3.0 约束。
4. 本 NOTICE 是 AGPL 义务（保留声明 / 标明修改 / 提供源码）的索引，**不构成额外限制**；
   与 `LICENSE` 冲突时以 `LICENSE` 为准。

## 3. 相关文档

- 物理布局与格式演进规则：`docs/archive/local-search-indexer-rewrite-plan.md` §3.3.0.1
- 版本锚与门禁：`docs/search-spec-v1.md` §0
- 项目授权总述：`docs/licensing.md`