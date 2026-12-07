// eta_icons 字体打包：把 app/eta-tools/eta_icons/svg 下已归一化 glyph 打成单一字体族 EtaIcons
// （regular/描边 与 filled/实心 同文件双 codepoint 区段），产物：
//   app/eta-tools/eta_icons/dist/EtaIcons.ttf / .woff2（再拷贝到 app/assets/fonts/）
// 用法：node app/eta-tools/eta_icons/2_build_font.mjs
import fs from 'node:fs';
import path from 'node:path';
import svgtofont from 'svgtofont';

const HERE = import.meta.dirname;
const SRC = path.join(HERE, 'svg');
const DIST = path.join(HERE, 'dist');
const registry = JSON.parse(fs.readFileSync(path.join(HERE, 'src', 'registry.json'), 'utf8'));

fs.rmSync(DIST, { recursive: true, force: true });
fs.mkdirSync(DIST, { recursive: true });

await svgtofont({
  src: SRC,
  dist: DIST,
  fontName: 'EtaIcons',
  css: false,
  outSVG: false,
  outSVGPath: false,
  svgicons2svgfont: { fontHeight: 1000, ascent: 1000, descent: 0 },
  getIconUnicode: (name) => {
    const cp = registry.glyphs[name]?.codepoint;
    if (cp == null) {
      throw new Error(
        `eta_icons: svg/${name}.svg 不在 src/registry.json 中；` +
          '请先补注册表/源 SVG，避免自动分配未知码位',
      );
    }
    return [String.fromCodePoint(cp), cp + 1];
  },
});

// 校验产物：每个 registry 码位都必须出现在 SVG 字体里且有非空轮廓。
// （svgtofont / paperjs 的失败往往只表现为“少一个 glyph”，不校验就会静默缺图标。）
const ttf = path.join(DIST, 'EtaIcons.ttf');
const svgFont = path.join(DIST, 'EtaIcons.svg');
if (!fs.existsSync(ttf) || !fs.existsSync(svgFont)) {
  throw new Error('ttf/svg 未生成');
}

const present = new Set();
for (const match of fs.readFileSync(svgFont, 'utf8').matchAll(/<glyph\b([^>]*)>/g)) {
  const attrs = match[1];
  const unicode = /\bunicode="([^"]*)"/.exec(attrs)?.[1] ?? '';
  const d = /\bd="([^"]*)"/.exec(attrs)?.[1] ?? '';
  if (!d) continue;
  for (const cp of unicode.matchAll(/&#x([0-9a-fA-F]+);/g)) {
    present.add(Number.parseInt(cp[1], 16));
  }
}

const missing = Object.entries(registry.glyphs)
  .filter(([, glyph]) => !present.has(glyph.codepoint))
  .map(([name, glyph]) => `${name} (U+${glyph.codepoint.toString(16).toUpperCase()})`);
if (missing.length) {
  throw new Error(
    `eta_icons: ${missing.length} 个字形未进入字体：${missing.join(', ')}`,
  );
}

console.log(
  `EtaIcons.ttf 已生成 -> app/eta-tools/eta_icons/dist/EtaIcons.ttf` +
    `（${present.size}/${Object.keys(registry.glyphs).length} 个码位校验通过）`,
);
