import { readFileSync } from 'node:fs';

import { defineConfig, type Preset } from '@vite-pwa/assets-generator/config';

/**
 * App icons, generated from `public/favicon.svg` by `pnpm gen:icons` and committed.
 * `make icons` first writes favicon.svg from the default icon in shared/icons.json
 * (scripts/gen-icons.py, docs/specs/themes.md §5.3).
 *
 * The source is a rounded square whose glyph sits inside the maskable safe zone,
 * so maskable / Apple icons are produced at padding 0 with the corners filled in
 * with the default icon's background (iOS and Android apply their own mask).
 */
const icons = JSON.parse(
  readFileSync(new URL('../shared/icons.json', import.meta.url), 'utf8'),
) as {
  default: string;
  icons: { id: string; light: { bg: string } }[];
};
const defaultIcon = icons.icons.find((i) => i.id === icons.default);
if (!defaultIcon) throw new Error(`shared/icons.json: no default icon ${icons.default}`);
const BACKGROUND = defaultIcon.light.bg;

const preset: Preset = {
  transparent: {
    sizes: [64, 192, 512],
    favicons: [[48, 'favicon.ico']],
    padding: 0,
  },
  maskable: {
    sizes: [512],
    padding: 0,
    resizeOptions: { background: BACKGROUND },
  },
  apple: {
    sizes: [180],
    padding: 0,
    resizeOptions: { background: BACKGROUND },
  },
};

export default defineConfig({
  headLinkOptions: { preset: '2023' },
  preset,
  images: ['public/favicon.svg'],
});
