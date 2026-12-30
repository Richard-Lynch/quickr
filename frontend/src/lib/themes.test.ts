import { beforeAll, describe, expect, it } from 'vitest';

import { DEFAULT_THEME, RETIRED_THEMES, THEME_TOKENS, THEMES, type ThemeToken } from './themes.gen';
// The resolved themes (docs/specs/themes.md §2.3), generated with themes.gen.ts and themes.css.
import vectorsRaw from '../../../shared/fixtures/theme-vectors.json?raw';

type Tokens = Record<ThemeToken, string>;
interface VectorTheme {
  id: string;
  name: string;
  blurb: string;
  light: Tokens;
  dark: Tokens;
}
const vectors = JSON.parse(vectorsRaw) as {
  meta: { default: string; retired: Record<string, string>; tokens: string[] };
  themes: VectorTheme[];
};

// No @types/node in the app's tsconfig: reach Node through narrow local types (as appearance.test.ts).
interface NodeFs {
  readFileSync(p: string, enc: 'utf8'): string;
}
const SRC = `${decodeURIComponent(new URL(import.meta.url).pathname).replace(/\/[^/]*$/, '')}/..`;

async function readSource(name: string): Promise<string> {
  const fsName = 'node:fs';
  const fs = (await import(/* @vite-ignore */ fsName)) as NodeFs;
  return fs.readFileSync(`${SRC}/${name}`, 'utf8');
}

/** `--color-name: #hex;` pairs in a CSS fragment. */
function colorVars(css: string): Record<string, string> {
  const out: Record<string, string> = {};
  for (const m of css.matchAll(/--color-([a-z0-9-]+):\s*(#[0-9a-f]{6});/g)) {
    out[m[1] ?? ''] = m[2] ?? '';
  }
  return out;
}

/** The body of the first `<selector> { ... }` block at or after `from`. */
function block(css: string, selector: string, from = 0): { body: string; at: number } {
  const at = css.indexOf(`${selector} {`, from);
  expect(at, selector).toBeGreaterThanOrEqual(0);
  const end = css.indexOf('}', at);
  return { body: css.slice(at, end), at };
}

/** WCAG 2 contrast ratio of two `#rrggbb` colours. */
function contrast(a: string, b: string): number {
  const la = luminance(a);
  const lb = luminance(b);
  return (Math.max(la, lb) + 0.05) / (Math.min(la, lb) + 0.05);
}

function luminance(hex: string): number {
  const [r, g, b] = [1, 3, 5].map((i) => {
    const v = parseInt(hex.slice(i, i + 2), 16) / 255;
    return v <= 0.03928 ? v / 12.92 : ((v + 0.055) / 1.055) ** 2.4;
  });
  return 0.2126 * (r ?? 0) + 0.7152 * (g ?? 0) + 0.0722 * (b ?? 0);
}

const STATES = ['ok', 'warn', 'danger', 'info'] as const;

describe('THEMES', () => {
  it('is theme-vectors.json, in picker order', () => {
    expect([...THEME_TOKENS]).toEqual(vectors.meta.tokens);
    expect(THEMES.map((t) => ({ ...t }))).toEqual(vectors.themes);
    expect(DEFAULT_THEME).toBe(vectors.meta.default);
    expect(RETIRED_THEMES).toEqual(vectors.meta.retired);
  });

  it('has unique, valid ids, the default among them, and retired ids pointing at themes', () => {
    const ids = THEMES.map((t) => t.id as string);
    expect(new Set(ids).size).toBe(ids.length);
    for (const id of ids) expect(id).toMatch(/^[a-z][a-z0-9-]{0,23}$/);
    expect(ids).toContain(DEFAULT_THEME);
    for (const [old, replacement] of Object.entries(RETIRED_THEMES)) {
      expect(ids).not.toContain(old);
      expect(ids).toContain(replacement);
    }
  });

  it('has at least 13 themes, Cobalt first and the default', () => {
    expect(THEMES.length).toBeGreaterThanOrEqual(13);
    expect(THEMES[0].id).toBe('cobalt');
    expect(DEFAULT_THEME).toBe('cobalt');
  });
});

describe('contrast (themes.md §2.4)', () => {
  let shared: { light: Record<string, string>; dark: Record<string, string> };
  beforeAll(async () => {
    const css = await readSource('index.css');
    const darkAt = css.indexOf('@media (prefers-color-scheme: dark)');
    expect(darkAt).toBeGreaterThan(0);
    shared = { light: colorVars(css.slice(0, darkAt)), dark: colorVars(css.slice(darkAt)) };
  });

  for (const theme of THEMES) {
    for (const mode of ['light', 'dark'] as const) {
      it(`${theme.id} ${mode}`, () => {
        const t: Tokens = theme[mode];
        const s = shared[mode];
        const rows: [string, string, string, string, number][] = [];
        const pair = (fg: ThemeToken, bg: ThemeToken, min: number) =>
          rows.push([fg, t[fg], bg, t[bg], min]);
        for (const bg of ['paper', 'surface', 'sunken'] as const) pair('ink', bg, 7);
        for (const bg of ['paper', 'surface'] as const) pair('ink-soft', bg, 7);
        for (const bg of ['paper', 'surface'] as const) pair('muted', bg, 4.5);
        for (const bg of ['paper', 'surface', 'accent-soft'] as const)
          pair('accent-strong', bg, 4.5);
        for (const bg of ['accent', 'accent-strong'] as const) pair('on-accent', bg, 4.5);
        pair('ink', 'accent-soft', 4.5);
        for (const bg of ['paper', 'surface'] as const) pair('accent', bg, 3);
        pair('line-strong', 'paper', 1.5);
        for (const state of STATES) {
          const fg = s[state] ?? '';
          const soft = s[`${state}-soft`] ?? '';
          expect(fg, state).toMatch(/^#[0-9a-f]{6}$/);
          expect(soft, `${state}-soft`).toMatch(/^#[0-9a-f]{6}$/);
          for (const bg of ['paper', 'surface'] as const) rows.push([state, fg, bg, t[bg], 4.5]);
          rows.push(['ink', t.ink, `${state}-soft`, soft, 4.5]);
        }
        const failures = rows
          .map(([fg, a, bg, b, min]) => ({ fg, bg, ratio: contrast(a, b), min }))
          .filter((r) => r.ratio < r.min)
          .map((r) => `${r.fg} on ${r.bg} ${r.ratio.toFixed(2)} < ${r.min}`);
        expect(failures).toEqual([]);
      });
    }
  }
});

describe('themes.css', () => {
  let css = '';
  beforeAll(async () => {
    css = await readSource('themes.css');
  });

  it('declares the default theme as @theme and the bare dark :root', () => {
    const def = THEMES.find((t) => t.id === DEFAULT_THEME);
    expect(def).toBeDefined();
    expect(colorVars(block(css, '@theme').body)).toEqual(def?.light);
    const darkAt = css.indexOf('@media (prefers-color-scheme: dark) {');
    expect(darkAt).toBeGreaterThan(0);
    expect(colorVars(block(css, '  :root', darkAt).body)).toEqual(def?.dark);
    // Nothing more specific than the bare :root may name the default (themes.md §2.3).
    expect(css).not.toContain(`[data-app-theme='${DEFAULT_THEME}']`);
  });

  it('gives every other theme a light selector before the dark block and a dark one inside it', () => {
    const darkAt = css.indexOf('@media (prefers-color-scheme: dark) {');
    for (const theme of THEMES.filter((t) => t.id !== DEFAULT_THEME)) {
      const selector = `:root[data-app-theme='${theme.id}']`;
      const light = block(css, selector);
      expect(light.at, theme.id).toBeLessThan(darkAt);
      expect(colorVars(light.body)).toEqual(theme.light);
      const dark = block(css, selector, darkAt);
      expect(colorVars(dark.body)).toEqual(theme.dark);
    }
  });
});
