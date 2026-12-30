// Active-card redesign evidence (PWA), after pwa-active-card-shots.mjs: the app's fake server
// (src/test/fakeRunServer.ts) installed in the page, only /api/v1/ faked, system Chrome with a
// fresh profile, 390 px, localhost only.
// Usage: node pwa-redesign-shots.mjs <vite base url> <out dir> <prefix> [frames]
// Shots of the card: Morning (steps) running and paused, and TikTok (laps typed Run and Rest, Run
// with an alert at 0:50) running its first lap; in light, dark and large text (root font 175%).
// With "frames", also the Pause → Resume → Pause transition every ~60 ms.
import { chromium } from "playwright";
const [BASE, out, prefix, frames] = process.argv.slice(2);
const browser = await chromium.launch({
  executablePath:
    "/Applications/Google Chrome.app/Contents/MacOS/Google Chrome",
});

const HOLD = () => {
  let ready;
  window.__fake = new Promise((r) => (ready = r));
  window.__installFake = (f) => ready(f);
  const real = window.fetch.bind(window);
  window.fetch = async (input, init) => {
    const url =
      typeof input === "string"
        ? input
        : input instanceof URL
          ? input.href
          : input.url;
    if (new URL(url, location.href).pathname.startsWith("/api/v1/"))
      return (await window.__fake)(input, init);
    return real(input, init);
  };
};

// state: 'running' | 'paused' (Morning, 1:44 in, Dress open) | 'typed' (TikTok, Run 0:20 in).
const INSTALL = async (state) => {
  const { fakeRunServer } = await import("/src/test/fakeRunServer.ts");
  const { normalTimer } = await import("/src/test/timer.ts");
  const T = Date.now();
  const iso = (s) => new Date(T - s * 1000).toISOString();
  const typed = state === "typed";
  const timer = typed
    ? normalTimer({
        steps: [],
        laps: [
          {
            key: "run",
            label: "Run",
            alerts: [{ key: "cue", label: "Cue", at: "50s", at_ms: 50000 }],
          },
          { key: "rest", label: "Rest", alerts: [] },
        ],
      })
    : normalTimer({
        steps: ["Shower", "Dress", "Breakfast", "Teeth"].map((label) => ({
          key: label.toLowerCase(),
          label,
        })),
      });
  const topic = {
    id: "6f1c0000-0000-4000-8000-0000000000d1",
    slug: typed ? "tiktok" : "morning",
    name: typed ? "TikTok" : "Morning",
    description: "",
    status: "active",
    current_version: 1,
    revision: 1,
    question_count: 0,
    entry_count: 3,
    last_captured_at: iso(86400),
    created_at: "2026-10-01T00:00:00Z",
    updated_at: "2026-10-01T00:00:00Z",
    archived_at: null,
    schedule: null,
    schedule_updated_at: null,
    due: null,
    timer,
    questions: [],
    last_entry: null,
    appearance: typed
      ? { color: null, icon: null, tags: [] }
      : { color: "blue", icon: { kind: "emoji", value: "☀️" }, tags: [] },
  };
  const versions = [
    {
      version: 1,
      questions: [],
      timer,
      change_note: "",
      created_at: "2026-10-01T00:00:00Z",
      entry_count: 3,
    },
  ];
  const server = fakeRunServer(topic, versions);
  const rid = "7a2c0000-0000-4000-8000-0000000000d3";
  if (typed) {
    server.record(rid, {
      id: rid,
      type: "start",
      at: iso(20),
      topic_id: topic.id,
      version: 1,
    });
  } else {
    server.record(rid, {
      id: rid,
      type: "start",
      at: iso(104),
      topic_id: topic.id,
      version: 1,
    });
    server.record(rid, {
      id: crypto.randomUUID(),
      type: "next",
      at: iso(48),
      seg: 0,
    });
    if (state === "paused")
      server.record(rid, {
        id: crypto.randomUUID(),
        type: "pause",
        at: iso(10),
      });
  }
  const summary = { ...topic };
  delete summary.questions;
  window.__installFake((input, init) => {
    const url = new URL(
      typeof input === "string"
        ? input
        : input instanceof URL
          ? input.href
          : input.url,
      location.href,
    );
    if (url.pathname === "/api/v1/topics")
      return Promise.resolve(
        new Response(
          JSON.stringify({ items: [summary], total: 1, limit: 50, offset: 0 }),
          { status: 200, headers: { "Content-Type": "application/json" } },
        ),
      );
    return server.fetch(input, init);
  });
};

async function open(
  scheme,
  state,
  big = false,
  reducedMotion = "no-preference",
) {
  const ctx = await browser.newContext({
    viewport: { width: 390, height: 844 },
    colorScheme: scheme,
    reducedMotion,
    deviceScaleFactor: 2,
  });
  await ctx.addInitScript(HOLD);
  const page = await ctx.newPage();
  page.on("console", (m) => {
    if (m.type() === "error") console.error("[page]", m.text());
  });
  await page.goto(`${BASE}/`);
  if (big)
    await page.addStyleTag({ content: "html { font-size: 175% !important; }" });
  await page.evaluate(INSTALL, state);
  return { ctx, page };
}

const region = (page) => page.getByRole("region", { name: /Active now/ });
const widths = async (page) => {
  const ids = ["card-primary", "card-stop", "card-pause", "card-resume"];
  const r = [];
  for (const id of ids) {
    const b = await page
      .getByTestId(id)
      .boundingBox()
      .catch(() => null);
    if (b)
      r.push(`${id.slice(5)} ${Math.round(b.width)}x${Math.round(b.height)}`);
  }
  return r.join(", ");
};

// The rendered widths (jsdom has no layout): in a row, each its share of the row; stacked at
// large text, all equal. Throws when off by more than 1 px.
async function checkRatios(page, weights, stacked) {
  const ids = [
    "card-primary",
    "card-stop",
    weights[0] === 1 ? "card-resume" : "card-pause",
  ];
  const boxes = await Promise.all(
    ids.map((id) => page.getByTestId(id).boundingBox()),
  );
  const sum = weights.reduce((a, b) => a + b, 0);
  const room = stacked ? null : boxes.reduce((a, b) => a + b.width, 0);
  boxes.forEach((b, i) => {
    const want = stacked ? boxes[0].width : (room * weights[i]) / sum;
    if (Math.abs(b.width - want) > 1 || b.height < 44)
      throw new Error(
        `${ids[i]}: ${b.width}x${b.height}, want ${want.toFixed(1)} wide, ≥ 44 tall`,
      );
  });
}

for (const [scheme, big, mode] of [
  ["light", false, "light"],
  ["dark", false, "dark"],
  ["light", true, "large-text"],
]) {
  for (const state of ["running", "paused", "typed"]) {
    const { ctx, page } = await open(scheme, state, big);
    await page.getByTestId("active-card").waitFor();
    await page
      .getByTestId(state === "paused" ? "card-resume" : "card-pause")
      .waitFor();
    await page.waitForTimeout(900);
    await region(page).screenshot({
      path: `${out}/${prefix}${state}-${mode}.png`,
    });
    console.log(state, mode, await widths(page));
    if (prefix.includes("after"))
      await checkRatios(page, state === "paused" ? [1, 2, 2] : [3, 1, 1], big);
    await ctx.close();
  }
}
if (frames) {
  const { ctx, page } = await open("light", "running");
  await page.getByTestId("card-pause").waitFor();
  await page.waitForTimeout(900);
  for (const [tap, name] of [
    ["card-pause", "pause"],
    ["card-resume", "resume"],
  ]) {
    await page.getByTestId(tap).click();
    for (let i = 0; i < 10; i++) {
      await region(page).screenshot({
        path: `${out}/${prefix}${name}-frame-${i}.png`,
        animations: "allow",
      });
      await page.waitForTimeout(40);
    }
    await page.waitForTimeout(700);
  }
  await ctx.close();
}
// The motion: 100 ms after Pause the Lap is still on its way (the 500 ms spring); under
// prefers-reduced-motion it is already at its paused width. Throws otherwise.
for (const reduced of ["no-preference", "reduce"]) {
  const { ctx, page } = await open("light", "running", false, reduced);
  await page.getByTestId("card-pause").waitFor();
  await page.waitForTimeout(900);
  const lap = page.getByTestId("card-primary");
  await page.getByTestId("card-pause").click();
  await page.waitForTimeout(100);
  const mid = (await lap.boundingBox()).width;
  await page.waitForTimeout(900);
  const end = (await lap.boundingBox()).width;
  console.log(
    `motion ${reduced}: Lap ${mid.toFixed(1)} at 100 ms, ${end.toFixed(1)} settled`,
  );
  if (reduced === "reduce" ? Math.abs(mid - end) > 1 : Math.abs(mid - end) < 5)
    throw new Error(`motion ${reduced}: ${mid} at 100 ms vs ${end} settled`);
  await ctx.close();
}
await browser.close();
