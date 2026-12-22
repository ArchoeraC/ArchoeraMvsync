# EtaMark — 品牌标识独立字体族

> **食用说明（开发向）见 [`app/lib/eta/README.md`](../../lib/eta/README.md)**：
> 品牌标识的引用写法与新增字形约定都收敛在该文档。

`EtaMark.brand`（U+E101）与彩色图标共用仓库根目录的 `logo.svg`。
Solo 使用 128 × 128 画布和一条闭合路径；字形已包含留白，
由 `AppLogo` 按当前主题主色（`colorScheme.primary`）绘制，背景透明。
`EtaMark.erasync`（U+E102）的 `source/erasync.svg` 从原 EtaMark 字体恢复。

## 落点

| 产物 | 路径 |
| --- | --- |
| 字体 | `app/assets/fonts/EtaMark.ttf`（family=EtaMark） |
| Dart 常量 | `app/lib/eta/mark/eta_mark.dart` → `EtaMark.brand` |
| 源图 | `logo.svg`、`app/eta-tools/eta_mark/source/erasync.svg` |
| 中间/产物 | `svg/` `dist/`（gitignore，可再生） |

## 重新生成

```bash
cd app/eta-tools/eta_mark
npm ci
npm run build
cp dist/EtaMark.ttf ../../assets/fonts/
cp dist/EtaMark.ttf ../../../site/assets/fonts/
```

> 字体生成参数与 EtaIcons 保持一致：`fontHeight:1000 / ascent:1000 / descent:0`，
> 否则 svgtofont 默认 unitsPerEm=24 会产出畸形字体。
