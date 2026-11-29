// lap-move Phase B evidence (PWA, B6): tappable live rows, the boundary sheet, the Move sheet,
// the table after a move, and Move on the entry detail. After docs/evidence/active-card: the
// app's fake server (src/test/fakeRunServer.ts) installed in the page, so only /api/v1/ is
// faked; Playwright also aborts any /api/ or non-localhost request that would escape. System
// Chrome, a fresh profile per context, 390 px wide, against a local vite dev server only.
// Usage: PW=<path to playwright-core> node shots.mjs http://127.0.0.1:<port> <out dir>
const { chromium } = await import(process.env.PW ?? 'playwright-core');
const [BASE, out] = process.argv.slice(2);
if (!/^http:\/\/(127\.0\.0\.1|localhost):\d+$/.test(BASE ?? '')) throw new Error('localhost only');
const browser = await chromium.launch({
  executablePath: '/Applications/Google Chrome.app/Contents/MacOS/Google Chrome',
});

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

// "Intervals": Run / Rest laps. `stopped`: the run ended 2 min ago (its entry); else open.
const INSTALL = async (stopped) => {
  const { fakeRunServer } = await import('/src/test/fakeRunServer.ts');
  const { normalTimer } = await import('/src/test/timer.ts');
  const T = Date.now() - (stopped ? 120_000 : 0);
  const at = (s) => new Date(T - 180_000 + s * 1000).toISOString();
  const timer = normalTimer({
    steps: [],
    laps: [
      { key: 'run', label: 'Run' },
      { key: 'rest', label: 'Rest' },
    ],
  });
  const topic = {
    id: '6f1c0000-0000-4000-8000-0000000000d1', slug: 'intervals', name: 'Intervals',
    description: '', status: 'active', current_version: 1, revision: 1, question_count: 0,
    entry_count: 1, last_captured_at: null, created_at: '2026-10-01T00:00:00Z',
    updated_at: '2026-10-01T00:00:00Z', archived_at: null, schedule: null,
    schedule_updated_at: null, due: null, timer, questions: [], last_entry: null,
    appearance: { color: null, icon: null, tags: [] },
  };
  const versions = [{ version: 1, questions: [], timer, change_note: '', created_at: '2026-10-01T00:00:00Z', entry_count: 1 }];
  const server = fakeRunServer(topic, versions);
  const rid = '7a2c0000-0000-4000-8000-0000000000d3';
  const id = (n) => `7a2c0000-0000-4000-8000-0000000000e${n}`;
  server.record(rid, { id: rid, type: 'start', at: at(0), topic_id: topic.id, version: 1 });
  server.record(rid, { id: id(1), type: 'lap', at: at(60), seg: 0 });
  server.record(rid, { id: id(2), type: 'lap', at: at(100), seg: 1 });
  server.record(rid, { id: id(3), type: 'pause', at: at(120) });
  server.record(rid, { id: id(4), type: 'resume', at: at(135), pause_id: id(3) });
  server.record(rid, { id: id(5), type: 'lap', at: at(150), seg: 2 });
  if (stopped) server.record(rid, { id: id(9), type: 'stop', at: at(180) });
  const summary = { ...topic }; delete summary.questions;
  const json = (status, body) => new Response(JSON.stringify(body), { status, headers: { 'Content-Type': 'application/json' } });
  window.__installFake((input, init) => {
    const url = new URL(typeof input === 'string' ? input : input instanceof URL ? input.href : input.url, location.href);
    const method = init?.method ?? (input instanceof Request ? input.method : 'GET');
    if (url.pathname === '/api/v1/topics')
      return Promise.resolve(json(200, { items: [summary], total: 1, limit: 50, offset: 0 }));
    const one = /^\/api\/v1\/entries\/([^/]+)$/.exec(url.pathname);
    if (one && method === 'GET') {
      const e = server.entries.find((x) => x.id === one[1]);
      return Promise.resolve(e ? json(200, e) : json(404, { code: 'not_found', errors: [] }));
    }
    return server.fetch(input, init);
  });
  return rid;
};

async function open(scheme, path, stopped = false) {
  const ctx = await browser.newContext({
    viewport: { width: 390, height: 844 }, colorScheme: scheme, deviceScaleFactor: 2,
  });
  // Nothing leaves the machine, and nothing reaches a backend: the page's fake answers /api/v1/.
  await ctx.route(
    (u) => !/^(127\.0\.0\.1|localhost)$/.test(u.hostname) || u.pathname.startsWith('/api/'),
    (r) => { console.error('[blocked]', r.request().url()); return r.abort(); },
  );
  await ctx.addInitScript(HOLD);
  const page = await ctx.newPage();
  page.on('console', (m) => { if (m.type() === 'error') console.error('[page]', m.text()); });
  await page.goto(`${BASE}${path}`);
  await page.evaluate(INSTALL, stopped);
  return { ctx, page };
}

const settle = (page) => page.waitForTimeout(700);
const shot = async (page, name) => {
  await settle(page);
  await page.screenshot({ path: `${out}/${name}.png` });
  console.log('shot', name);
};

// Live: the table, the boundary sheet, the Move sheet (light and dark), after the move.
for (const scheme of ['light', 'dark']) {
  const { ctx, page } = await open(scheme, '/t/intervals/record');
  const row = page.getByTestId('run-row-2');
  await row.waitFor();
  await row.scrollIntoViewIfNeeded();
  if (scheme === 'light') {
    await shot(page, 'pwa-live-rows-light');
    await page.getByTestId('run-pause-row-0').click();
    await page.getByTestId('run-boundary-move-end').waitFor();
    await shot(page, 'pwa-pause-boundary-sheet-light');
    await page.keyboard.press('Escape');
    await settle(page);
  }
  await row.click();
  await page.getByTestId('run-boundary-move').waitFor();
  if (scheme === 'light') await shot(page, 'pwa-boundary-sheet-light');
  await page.getByTestId('run-boundary-move').click();
  await page.getByTestId('adjust-time').waitFor();
  await page.getByTestId('adjust-step--10').click();
  await shot(page, `pwa-move-sheet-${scheme}`);
  if (scheme === 'light') {
    await page.getByTestId('adjust-confirm').click();
    await page.getByTestId('adjust-time').waitFor({ state: 'detached' });
    await row.scrollIntoViewIfNeeded();
    await shot(page, 'pwa-after-move-light');
    console.log('after move rows:', await page.getByRole('list', { name: 'Steps' }).innerText());
  }
  await ctx.close();
}

// The entry detail: Move beside Remove, the pause's start/end choice, the Move sheet.
{
  const { ctx, page } = await open('light', '/t/intervals/entries/7a2c0000-0000-4000-8000-0000000000d3', true);
  const move = page.getByTestId('entry-timing-move-1');
  await move.waitFor();
  await page.waitForFunction(() => !document.querySelector('[data-testid="entry-timing-move-1"]')?.disabled);
  await page.getByRole('region', { name: 'Timing' }).scrollIntoViewIfNeeded();
  await shot(page, 'pwa-entry-move-light');
  await page.getByTestId('entry-timing-pause-move-0').click();
  await page.getByTestId('entry-timing-pause-move-start').waitFor();
  await shot(page, 'pwa-entry-pause-choice-light');
  await page.keyboard.press('Escape');
  await settle(page);
  await move.click();
  await page.getByTestId('adjust-time').waitFor();
  await page.getByTestId('adjust-step-+5').click();
  await shot(page, 'pwa-entry-move-sheet-light');
  await ctx.close();
}
await browser.close();
