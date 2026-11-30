// Edit-times evidence (PWA), after docs/evidence/active-card/scripts/pwa-active-card-shots.mjs:
// the app's fake server (src/test/fakeRunServer.ts) installed in the page, plus a GET of the one
// entry; only /api/v1/ faked, system Chrome with a fresh profile, 390 px, localhost only.
// Usage: node pwa-edit-times-shots.mjs <vite base url> <out dir> <prefix> [after]
// Shots: Morning's finished run (Shower 4:00, Dress 5:00, Breakfast 1:00, Teeth 3:00) on its
// entry page and in Edit times, in light, dark and large text (root font 175%). With "after",
// also the sheet opened from Dress's row, after −10 s ×3, the entries list and the stop toast.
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

for (const [scheme, big, name] of [['light', false, 'light'], ['dark', false, 'dark'], ['light', true, 'large-text']]) {
  const { ctx, page } = await open(scheme, `/t/morning/entries/${RID}`, big);
  await page.getByTestId('entry-timing-edit').waitFor();
  await settle(page);
  await page.screenshot({ path: `${out}/${prefix}-entry-${name}.png` });
  await page.getByTestId('entry-timing-edit').click();
  await sheet(page).waitFor();
  await settle(page);
  await page.screenshot({ path: `${out}/${prefix}-sheet-${name}.png` });
  if (after) {
    await page.getByRole('button', { name: 'Close' }).click();
    await page.getByTestId('entry.timing.segment.edit.1').click();
    await sheet(page).waitFor();
    await settle(page);
    await page.screenshot({ path: `${out}/${prefix}-sheet-from-row-${name}.png` });
    const minus10 = page.getByRole('button', { name: 'Segment 2 ended: 10 seconds earlier' });
    for (let i = 0; i < 3; i += 1) await minus10.click();
    await settle(page);
    console.log(name, 'after −10 s ×3:', await page.getByText(/^Dress: /).first().textContent(),
      '|', await page.getByText(/^Breakfast: /).first().textContent());
    await page.screenshot({ path: `${out}/${prefix}-sheet-nudged-${name}.png` });
  }
  await ctx.close();
}
if (after) {
  {
    const { ctx, page } = await open('light', '/t/morning/entries');
    await page.getByTestId('entry-edit-times').first().waitFor();
    await settle(page);
    await page.screenshot({ path: `${out}/${prefix}-entries-list.png` });
    await page.getByTestId('entry-edit-times').first().click();
    await sheet(page).waitFor();
    console.log('list Edit times ->', new URL(page.url()).pathname + new URL(page.url()).search);
    await ctx.close();
  }
  {
    const { ctx, page } = await open('light', '/t/morning/record', false, true);
    await page.getByTestId('run-stop').waitFor();
    await settle(page);
    await page.getByTestId('run-stop').click();
    await page.getByTestId('toast-secondary').waitFor();
    await settle(page);
    await page.screenshot({ path: `${out}/${prefix}-stop-toast.png` });
    await page.getByTestId('toast-secondary').click();
    await sheet(page).waitFor();
    console.log('toast Adjust times ->', new URL(page.url()).pathname);
    await ctx.close();
  }
}
await browser.close();
