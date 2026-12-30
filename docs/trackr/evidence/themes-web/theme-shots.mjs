// TW themes-web evidence (docs/specs/themes.md §7.3). Two parts, both headless and on localhost only:
//
// 1. Computed styles, asserted, on the BUILT app (`vite preview`, PREVIEW): for no data-app-theme,
//    the default id, a non-default id and an unknown id, each in light and dark, the root's
//    --color-paper and a real `bg-paper` element's background equal THEMES; the boot script set the
//    attribute before the app's own script ran; and the theme-color metas follow the theme.
// 2. Screenshots, light and dark, of Settings ▸ Appearance and the home page (two due topics from
//    shared/fixtures/api/listTopics.json) for Cobalt and two other themes.
//
// Usage: node theme-shots.mjs <frontend dir> <out dir>   (needs `playwright` resolvable from here;
// uses the installed Google Chrome). Exits 1 on any failed assertion.
import { chromium } from 'playwright';
import { readFileSync } from 'node:fs';

const [frontend, out] = process.argv.slice(2);
const PREVIEW = 'http://localhost:5461';

// The themes, from the fixture themes.gen.ts is generated with (themes.test.ts checks they agree).
const vectors = JSON.parse(readFileSync(`${frontend}/../shared/fixtures/theme-vectors.json`, 'utf8'));
const THEMES = vectors.themes;
const DEFAULT = vectors.meta.default;
const byId = Object.fromEntries(THEMES.map((t) => [t.id, t]));

const browser = await chromium.launch({
  executablePath: '/Applications/Google Chrome.app/Contents/MacOS/Google Chrome',
});
let failures = 0;
const fail = (msg) => {
  failures++;
  console.error('FAIL', msg);
};

const hex = (rgb) => {
  const m = /rgba?\((\d+),\s*(\d+),\s*(\d+)/.exec(rgb);
  return m ? '#' + m.slice(1, 4).map((n) => Number(n).toString(16).padStart(2, '0')).join('') : rgb;
};

// Part 1: computed styles on the built app.
const cases = [
  ['no attribute', null, DEFAULT],
  ['default id', DEFAULT, DEFAULT],
  ['non-default id', 'pine', 'pine'],
  ['unknown id', 'bogus', DEFAULT],
];
for (const scheme of ['light', 'dark']) {
  for (const [label, stored, expected] of cases) {
    const ctx = await browser.newContext({ colorScheme: scheme, viewport: { width: 390, height: 844 } });
    if (stored) await ctx.addInitScript((id) => localStorage.setItem('quickr.theme', id), stored);
    // What the boot script left on <html> before any module ran.
    await ctx.addInitScript(() => {
      document.addEventListener('DOMContentLoaded', () => {
        window.__bootAttr = document.documentElement.dataset.appTheme ?? null;
      }, { once: true });
    });
    const page = await ctx.newPage();
    // Keep the raw stored id on <html> (as the boot script leaves it) for the CSS check: block
    // the app's own script so initTheme() doesn't normalise it.
    await page.route('**/assets/*.js', (r) => r.abort());
    await page.goto(`${PREVIEW}/settings`);
    const got = await page.evaluate(() => {
      const probe = document.createElement('div');
      probe.className = 'bg-paper text-ink';
      document.body.append(probe);
      const cs = getComputedStyle(probe);
      return {
        attr: document.documentElement.dataset.appTheme ?? null,
        bootAttr: window.__bootAttr,
        rootPaper: getComputedStyle(document.documentElement).getPropertyValue('--color-paper').trim(),
        rootAccent: getComputedStyle(document.documentElement).getPropertyValue('--color-accent').trim(),
        bg: cs.backgroundColor,
        fg: cs.color,
      };
    });
    const want = byId[expected][scheme];
    const tag = `${scheme} / ${label}`;
    if (got.bootAttr !== (stored ?? null)) fail(`${tag}: boot script set ${got.bootAttr}, want ${stored}`);
    if (got.rootPaper !== want.paper) fail(`${tag}: --color-paper ${got.rootPaper}, want ${want.paper}`);
    if (got.rootAccent !== want.accent) fail(`${tag}: --color-accent ${got.rootAccent}, want ${want.accent}`);
    if (hex(got.bg) !== want.paper) fail(`${tag}: bg-paper ${hex(got.bg)}, want ${want.paper}`);
    if (hex(got.fg) !== want.ink) fail(`${tag}: text-ink ${hex(got.fg)}, want ${want.ink}`);
    console.log(`${tag}: attr=${got.attr} paper=${got.rootPaper} bg=${hex(got.bg)} ink=${hex(got.fg)}`);
    // First paint: with the app's JS blocked, only the boot script and the CSS have run, so this is
    // what shows before React renders (no flash of the default theme).
    if (label === 'non-default id') await page.screenshot({ path: `${out}/first-paint-before-app-js-pine-${scheme}.png` });
    await ctx.close();
  }
}

// With the app running: initTheme() normalises an unknown id and sets the metas.
for (const [stored, expected] of [['pine', 'pine'], ['bogus', DEFAULT], [null, DEFAULT]]) {
  const ctx = await browser.newContext({ viewport: { width: 390, height: 844 } });
  if (stored) await ctx.addInitScript((id) => localStorage.setItem('quickr.theme', id), stored);
  const page = await ctx.newPage();
  await page.goto(`${PREVIEW}/settings`);
  await page.getByRole('group', { name: 'Theme' }).waitFor();
  const got = await page.evaluate(() => ({
    attr: document.documentElement.dataset.appTheme,
    metas: [...document.querySelectorAll('meta[name="theme-color"]')].map((m) => [m.media, m.content]),
  }));
  const want = byId[expected];
  const metas = Object.fromEntries(got.metas.map(([media, c]) => [media.includes('dark') ? 'dark' : 'light', c]));
  if (got.attr !== expected) fail(`app ${stored}: attr ${got.attr}, want ${expected}`);
  if (metas.light !== want.light.paper || metas.dark !== want.dark.paper)
    fail(`app ${stored}: metas ${JSON.stringify(metas)}, want ${want.light.paper}/${want.dark.paper}`);
  console.log(`app stored=${stored}: attr=${got.attr} theme-color light=${metas.light} dark=${metas.dark}`);
  // Picking a theme in Settings applies it and updates the metas at once.
  if (stored === null) {
    // Keyboard, as the sticky header can cover a card scrolled into view.
    await page.getByRole('radio', { name: 'Crimson' }).focus();
    await page.keyboard.press('Space');
    const after = await page.evaluate(() => ({
      attr: document.documentElement.dataset.appTheme,
      stored: localStorage.getItem('quickr.theme'),
      paper: getComputedStyle(document.body).backgroundColor,
    }));
    if (after.attr !== 'crimson' || after.stored !== 'crimson') fail(`pick: ${JSON.stringify(after)}`);
    console.log(`pick Crimson: ${JSON.stringify(after)}`);
  }
  await ctx.close();
}

// Part 2: screenshots.
const SHOT_THEMES = [DEFAULT, 'pine', 'crimson'];
for (const id of SHOT_THEMES) {
  for (const scheme of ['light', 'dark']) {
    const ctx = await browser.newContext({ colorScheme: scheme, viewport: { width: 390, height: 844 }, deviceScaleFactor: 2 });
    await ctx.addInitScript((t) => localStorage.setItem('quickr.theme', t), id);
    const page = await ctx.newPage();
    await page.goto(`${PREVIEW}/settings`);
    const group = page.getByRole('group', { name: 'Theme' });
    await group.waitFor();
    await page.getByRole('heading', { name: 'Appearance' }).scrollIntoViewIfNeeded();
    await page.waitForTimeout(400);
    await page.screenshot({ path: `${out}/settings-appearance-${id}-${scheme}.png`, fullPage: false });
    await ctx.close();
  }
}

// The home page with two due topics (one untinted, so its bar and Log are the theme's accent; one
// teal), served from shared/fixtures/api/listTopics.json; every other API call is a 404.
const topics = readFileSync(`${frontend}/../shared/fixtures/api/listTopics.json`, 'utf8');
const topicsBody = JSON.stringify(JSON.parse(topics).body);
for (const id of SHOT_THEMES) {
  for (const scheme of ['light', 'dark']) {
    const ctx = await browser.newContext({ colorScheme: scheme, viewport: { width: 390, height: 844 }, deviceScaleFactor: 2 });
    await ctx.addInitScript((t) => localStorage.setItem('quickr.theme', t), id);
    const page = await ctx.newPage();
    await page.route('**/api/v1/**', (route) => {
      const path = new URL(route.request().url()).pathname;
      if (path === '/api/v1/topics') return route.fulfill({ status: 200, contentType: 'application/json', body: topicsBody });
      return route.fulfill({ status: 404, contentType: 'application/json', body: '{"detail":"not found"}' });
    });
    await page.goto(`${PREVIEW}/`);
    await page.getByText('Water').first().waitFor({ timeout: 15000 }).catch(() => fail(`${id} ${scheme}: home didn't render the topics`));
    await page.waitForTimeout(600);
    await page.screenshot({ path: `${out}/home-${id}-${scheme}.png` });
    await ctx.close();
  }
}

await browser.close();
console.log(failures ? `${failures} failure(s)` : 'all assertions passed');
process.exit(failures ? 1 : 0);
