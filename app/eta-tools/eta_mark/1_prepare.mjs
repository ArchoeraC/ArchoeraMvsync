// Solo 与桌面图标共用闭合轮廓，保留原有留白。
import fs from 'node:fs';
import path from 'node:path';
import svgpath from 'svgpath';

const out = path.join(import.meta.dirname, 'svg');
const logo = fs.readFileSync(path.join(import.meta.dirname, '../../../logo.svg'), 'utf8');
const d = logo.match(/<path\b[^>]*\sd="([^"]+)"/)?.[1].trim();
if (!d || !/z$/i.test(d)) throw new Error('logo.svg: missing closed path');
const contour = svgpath(d).scale(1000 / 128).round(4).toString();

fs.mkdirSync(out, { recursive: true });
fs.writeFileSync(path.join(out, 'brand.svg'),
  `<svg xmlns="http://www.w3.org/2000/svg" width="1000" height="1000" viewBox="0 0 1000 1000"><path d="${contour}"/></svg>`);
fs.copyFileSync(path.join(import.meta.dirname, 'source/erasync.svg'), path.join(out, 'erasync.svg'));
