// Edit times at large text (#350), after ../../edit-times/scripts/pwa-edit-times-shots.mjs: the
// app's fake server (src/test/fakeRunServer.ts) installed in the page; only /api/v1/ faked, system
// Chrome with a fresh profile, 390 px, localhost only.
// Usage: node pwa-large-text-shots.mjs <vite base url> <out dir> <prefix>
// Shots: Morning's finished run in Edit times, at the top (Started) and opened from Dress's row,
// in light and dark, at the default size and at a root font of 175%; Dress's card and an
// added pause's card whole. It logs each visible time
// input's width (rem) and value, then steps Dress's end −10 s at 175% and logs the values again.
import { chromium } from 'playwright';
const [BASE, out, prefix, after] = process.argv.slice(2);
const browser = await chromium.launch({
  executablePath: '/Applications/Google Chrome.app/Contents/MacOS/Google Chrome',
});
const RID = '7a2c0000-0000-4000-8000-0000000000e3';

const HOLD = () => {
  let ready;
  window.__fake = new Promise((r) => (ready = r));
  window.__installFake = (f) => ready(f);
  const real = window.fetch.bind(window);
  window.fetch = async (input, init) => {
    const url = typeof input === 'string' ? input : input instanceof URL ? input.href : input.url;
    if (new URL(url, location.href).pathname.startsWith('/api/v1/'))
      return (await window.__fake)(input, init);
    return real(input, init);
  };
};

// running: a second run of Morning open on the record page (for the stop toast).
const INSTALL = async ([rid, running]) => {
  const { fakeRunServer } = await import('/src/test/fakeRunServer.ts');
  const { normalTimer } = await import('/src/test/timer.ts');
  const day = Math.floor(Date.now() / 86_400_000) - 1;
  const at = (min) => new Date(day * 86_400_000 + 7 * 3_600_000 + min * 60_000).toISOString();
  const steps = ['Shower', 'Dress', 'Breakfast', 'Teeth'].map((label) => ({
    key: label.toLowerCase(), label,
  }));
  const timer = normalTimer({ steps });
  const topic = {
    id: '6f1c0000-0000-4000-8000-0000000000d1', slug: 'morning', name: 'Morning', description: '',
    status: 'active', current_version: 1, revision: 1, question_count: 0, entry_count: 1,
    last_captured_at: at(13), created_at: '2026-10-01T00:00:00Z', updated_at: '2026-10-01T00:00:00Z',
    archived_at: null, schedule: null, schedule_updated_at: null, due: null, timer, questions: [],
    last_entry: null, appearance: { color: null, icon: null, tags: [] },
  };
  const versions = [{ version: 1, questions: [], timer, change_note: '', created_at: '2026-10-01T00:00:00Z', entry_count: 1 }];
  const server = fakeRunServer(topic, versions);
  server.record(rid, { id: rid, type: 'start', at: at(0), topic_id: topic.id, version: 1 });
  [4, 9, 10].forEach((m, seg) =>
    server.record(rid, { id: crypto.randomUUID(), type: 'next', at: at(m), seg }));
  server.record(rid, { id: crypto.randomUUID(), type: 'stop', at: at(13) });
  if (running) {
    const r2 = '7a2c0000-0000-4000-8000-0000000000e4';
    server.record(r2, { id: r2, type: 'start', at: new Date(Date.now() - 95_000).toISOString(), topic_id: topic.id, version: 1 });
  }
  const summary = { ...topic }; delete summary.questions;
  window.__installFake((input, init) => {
    const url = new URL(typeof input === 'string' ? input : input instanceof URL ? input.href : input.url, location.href);
    const method = (init?.method ?? (input instanceof Request ? input.method : 'GET')).toUpperCase();
    const ok = (body) => Promise.resolve(new Response(JSON.stringify(body), { status: 200, headers: { 'Content-Type': 'application/json' } }));
    if (url.pathname === '/api/v1/topics') return ok({ items: [summary], total: 1, limit: 50, offset: 0 });
    const one = /^\/api\/v1\/entries\/([^/]+)$/.exec(url.pathname);
    if (one && method === 'GET') {
      const e = server.entries.find((x) => x.id === one[1]);
      if (e) return ok(e);
    }
    return server.fetch(input, init);
  });
};

async function open(scheme, path, big = false, running = false) {
  const ctx = await browser.newContext({
    viewport: { width: 390, height: 844 }, colorScheme: scheme, deviceScaleFactor: 2,
  });
  await ctx.addInitScript(HOLD);
  const page = await ctx.newPage();
  page.on('console', (m) => { if (m.type() === 'error') console.error('[page]', m.text()); });
  await page.goto(`${BASE}${path}`);
  if (big) await page.addStyleTag({ content: 'html { font-size: 175% !important; }' });
  await page.evaluate(INSTALL, [RID, running]);
  return { ctx, page };
}

const settle = (page) => page.waitForTimeout(900);
const sheet = (page) => page.getByRole('form', { name: 'Edit times' });
const inputs = (page) =>
  page.evaluate(() => {
    const rem = parseFloat(getComputedStyle(document.documentElement).fontSize);
    return [...document.querySelectorAll('form[aria-label="Edit times"] input')]
      .filter((i) => ['datetime-local', 'date', 'time'].includes(i.type) && i.offsetParent !== null)
      .map((i) => `${i.type} ${(i.getBoundingClientRect().width / rem).toFixed(1)}rem ${i.value}`);
  });

for (const [scheme, big, name] of [
  ['light', false, 'light'], ['dark', false, 'dark'],
  ['light', true, 'large-text-light'], ['dark', true, 'large-text-dark'],
]) {
  const { ctx, page } = await open(scheme, `/t/morning/entries/${RID}`, big);
  await page.getByTestId('entry-timing-edit').waitFor();
  await settle(page);
  await page.getByTestId('entry-timing-edit').click();
  await sheet(page).waitFor();
  await settle(page);
  console.log(name, 'top:', (await inputs(page)).slice(0, 2).join(' | '));
  await page.screenshot({ path: `${out}/${prefix}-sheet-${name}.png` });
  await page.getByRole('button', { name: 'Close' }).click();
  await page.getByTestId('entry.timing.segment.edit.1').click();
  await sheet(page).waitFor();
  await settle(page);
  await page.screenshot({ path: `${out}/${prefix}-sheet-from-row-${name}.png` });
  // Dress's card whole: its select, its end's date and time of day, and the steppers.
  await sheet(page).locator('li').nth(1).screenshot({ path: `${out}/${prefix}-dress-card-${name}.png` });
  if (big) {
    const minus10 = page.getByRole('button', { name: 'Segment 2 ended: 10 seconds earlier' });
    const before = await inputs(page);
    await minus10.click();
    await settle(page);
    const after = await inputs(page);
    console.log(name, 'Dress −10 s:', before.filter((x, i) => x !== after[i]).join(' | '), '->',
      after.filter((x, i) => x !== before[i]).join(' | '));
  }
  // A pause (Morning has none): its start goes under the remove button when the card is narrow.
  await sheet(page).getByRole('button', { name: 'Add pause' }).click();
  await settle(page);
  const pause = sheet(page).locator('section[aria-label="Pauses"] li').first();
  await pause.scrollIntoViewIfNeeded();
  await pause.screenshot({ path: `${out}/${prefix}-pause-card-${name}.png` });
  await ctx.close();
}
await browser.close();
