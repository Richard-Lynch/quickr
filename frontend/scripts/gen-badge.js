// Monochrome notification badge (Android shows it as a white silhouette in the
// status bar): the default icon's glyph (shared/icons.json, shared/icons/<id>.svg), white, no
// background, scaled up a little as the old badge was. Run via `pnpm gen:icons`.
import { readFileSync } from 'node:fs';

import sharp from 'sharp';

const shared = new URL('../../shared/', import.meta.url);
const { default: id } = JSON.parse(readFileSync(new URL('icons.json', shared), 'utf8'));
const template = readFileSync(new URL(`icons/${id}.svg`, shared), 'utf8');
const glyph = template
  .replace(/<!--[\s\S]*?-->/g, '')
  .replace(/<rect id="bg"[^>]*\/>/, '')
  .replaceAll('{{fg}}', '#fff')
  .replace(/<svg[^>]*>/, '')
  .replace('</svg>', '');

const svg = `<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 512 512">
  <g transform="translate(256 256) scale(1.2) translate(-256 -256)">${glyph}</g>
</svg>`;

await sharp(Buffer.from(svg)).resize(96, 96).png().toFile('public/badge-96x96.png');
console.log('✔ public/badge-96x96.png');
