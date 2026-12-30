/**
 * A level-3 server's responses pass the generated validator once normalised (F2 of the review
 * of https://github.com/Richard-Lynch/quickr/pull/472; docs/specs/run-epic.md §1.9). Every
 * success fixture in shared/fixtures/api is stripped to what a level-3 server sends (the same
 * key list as iOS's `FixtureCoverageTests.level3ResponseDecodes`), normalised and validated
 * with its operation's generated zod schema; and one goes through the real client.
 */
import { afterAll, afterEach, beforeAll, describe, expect, it, vi } from 'vitest';

import { getRun } from '../client';
import { client } from '../client/client.gen';
import * as schemas from '../client/zod.gen';
import { API_LEVEL_HEADER } from './clientVersion';
import { FROM_CACHE_HEADER } from './constants';
import { level3Compat, normaliseLevel3 } from './level3Compat';

interface Fixture {
  operation_id: string;
  status: number;
  body: unknown;
}

const files = import.meta.glob<string>('../../../shared/fixtures/api/*.json', {
  query: '?raw',
  import: 'default',
  eager: true,
});
const fixtures = Object.entries(files)
  .map(([path, raw]) => ({
    name: path.slice(path.lastIndexOf('/') + 1, -'.json'.length),
    ...(JSON.parse(raw) as Fixture),
  }))
  .filter((f) => f.status >= 200 && f.status < 300 && f.body != null);

/** The response keys API level 4 added (run-epic.md §1.1), as paths; iOS's `level4Keys`. */
const LEVEL4_KEYS = [
  /\/excluded$/,
  /\/events\/\d+\/(lap_type|label|kind|gap|auto)$/,
  /\/open\/(event_id|opened_by)$/,
  /\/state\/(marks|last_activity_at)$/,
  /\/timing\/(marks|auto_ended)$/,
  /\/timer\/(auto_end_ms|run_noun)$/,
  /\/timer\/laps\/\d+\/target_ms$/,
  /\/lap_types\/\d+\/(target_ms|runs_met)$/,
  /\/series\/\d+\/(counted_ms|cycles)$/,
  /\/excluded_runs$/,
];
const FREE_FORM = new Set(['meta', 'option_counts', 'json_schema', 'effects']);

/** `value` as a level-3 server would have sent it: every level-4 key removed. */
function asLevel3(value: unknown, path = ''): unknown {
  if (Array.isArray(value)) return value.map((v, i) => asLevel3(v, `${path}/${String(i)}`));
  if (typeof value !== 'object' || value === null) return value;
  const out: Record<string, unknown> = {};
  for (const [key, child] of Object.entries(value)) {
    const childPath = `${path}/${key}`;
    if (LEVEL4_KEYS.some((re) => re.test(childPath))) continue;
    out[key] = FREE_FORM.has(key) ? child : asLevel3(child, childPath);
  }
  return out;
}

interface Schema {
  safeParse(data: unknown): { success: boolean; error?: unknown };
}
function schemaOf(operationId: string): Schema | null {
  const name = `z${operationId.charAt(0).toUpperCase()}${operationId.slice(1)}Response`;
  const schema = (schemas as Record<string, unknown>)[name];
  return schema === undefined ? null : (schema as Schema);
}

function fixture(name: string): unknown {
  const f = fixtures.find((x) => x.name === name);
  if (!f) throw new Error(`no fixture ${name}`);
  return f.body;
}
const copy = <T>(v: T): T => JSON.parse(JSON.stringify(v)) as T;

describe('normaliseLevel3', () => {
  it('finds the fixtures and their schemas', () => {
    expect(fixtures.length).toBeGreaterThan(50);
    expect(fixtures.filter((f) => schemaOf(f.operation_id) === null).map((f) => f.name)).toEqual(
      [],
    );
  });

  it('means something: the validator refuses a level-3 run, timed entry, timed topic and stats', () => {
    for (const name of [
      'getRun',
      'getEntry.v1_timing',
      'getTopic.smoke',
      'getTopicTiming.lap_types',
    ]) {
      const f = fixtures.find((x) => x.name === name);
      const schema = f && schemaOf(f.operation_id);
      if (!f || !schema) throw new Error(`no fixture or schema for ${name}`);
      expect(schema.safeParse(asLevel3(f.body)).success, name).toBe(false);
    }
  });

  it.each(fixtures.map((f) => [f.name, f] as const))(
    '%s as a level-3 server sends it is valid once normalised',
    (_name, f) => {
      const body = asLevel3(f.body);
      normaliseLevel3(body);
      const result = schemaOf(f.operation_id)?.safeParse(body);
      expect(result?.error).toBeUndefined();
      expect(result?.success).toBe(true);
    },
  );

  it.each(fixtures.map((f) => [f.name, f] as const))(
    '%s as a level-4 server sends it is left alone',
    (_name, f) => {
      const body = copy(f.body);
      expect(normaliseLevel3(body)).toBe(false);
      expect(body).toEqual(f.body);
    },
  );

  it('fills the documented defaults', () => {
    const run = asLevel3(fixture('getRun')) as {
      state: Record<string, unknown> & { open: Record<string, unknown> | null };
      events: Record<string, unknown>[];
    };
    normaliseLevel3(run);
    expect(run.state.marks).toEqual([]);
    expect(run.state.last_activity_at).toBeNull();
    for (const e of run.events)
      expect(e).toMatchObject({
        lap_type: null,
        label: null,
        kind: null,
        excluded: null,
        gap: null,
        auto: null,
      });

    const entry = asLevel3(fixture('getEntry.v1_timing')) as {
      excluded?: boolean;
      timing: { marks?: unknown; auto_ended?: boolean; segments: { excluded?: boolean }[] };
    };
    normaliseLevel3(entry);
    expect(entry.excluded).toBe(false);
    expect(entry.timing.marks).toEqual([]);
    expect(entry.timing.auto_ended).toBe(false);
    expect(entry.timing.segments.every((s) => s.excluded === false)).toBe(true);

    const topic = asLevel3(fixture('getTopic.smoke')) as {
      timer: { auto_end_ms?: unknown; run_noun?: unknown; laps: { target_ms?: unknown }[] };
    };
    normaliseLevel3(topic);
    expect(topic.timer.auto_end_ms).toBeNull();
    expect(topic.timer.run_noun).toBeNull();
    expect(topic.timer.laps.length).toBeGreaterThan(0);
    expect(topic.timer.laps.every((l) => l.target_ms === null)).toBe(true);

    const stats = asLevel3(fixture('getTopicTiming.lap_types')) as {
      excluded_runs?: number;
      lap_types: { target_ms?: unknown; runs_met?: number }[];
      series: { active_ms: number; counted_ms?: number; cycles?: number; excluded?: boolean }[];
    };
    normaliseLevel3(stats);
    expect(stats.excluded_runs).toBe(0);
    expect(stats.lap_types.every((t) => t.target_ms === null && t.runs_met === 0)).toBe(true);
    expect(
      stats.series.every(
        (p) => p.excluded === false && p.cycles === 0 && p.counted_ms === p.active_ms,
      ),
    ).toBe(true);
  });

  it('leaves a free-form map alone, whatever its keys look like', () => {
    // An entry's meta is the owner's string map: these four keys are a run event's.
    const meta = { type: 'x', at: 'x', arrival: 'x', effect: 'x' };
    const entry = asLevel3(fixture('getEntry.v1_timing')) as Record<string, unknown>;
    entry.meta = { ...meta };
    const point = {
      entry_id: 'x',
      active_ms: 5,
      paused_ms: 0,
      steps: { status: 1, segments: 2, pauses: 3, effects: 4 },
      lap_types: { key: 1, label: 2, laps: 3, best_ms: 4, median_ms: 5, mean_ms: 6 },
    };
    const type = { json_schema: { type: 'object', at: {}, arrival: {}, effect: {} } };
    expect(normaliseLevel3([entry, point, type])).toBe(true);
    expect(entry.meta).toEqual(meta);
    expect(entry.excluded).toBe(false);
    expect(Object.keys(point.steps)).toHaveLength(4);
    expect(Object.keys(point.lap_types)).toHaveLength(6);
    expect(Object.keys(type.json_schema)).toHaveLength(4);
    expect(schemas.zEntryOut.safeParse(entry).success).toBe(true);
  });

  it('never changes a key that is there', () => {
    const point = {
      entry_id: 'x',
      active_ms: 5,
      paused_ms: 0,
      steps: {},
      lap_types: {},
      counted_ms: 3,
    };
    normaliseLevel3(point);
    expect(point.counted_ms).toBe(3);
  });
});

describe('level3Compat', () => {
  const body = fixture('getRun') as { id: string };
  const json = (data: unknown, headers: Record<string, string>) =>
    new Response(JSON.stringify(data), {
      status: 200,
      headers: { 'Content-Type': 'application/json', ...headers },
    });

  // Node's Request needs absolute URLs; the app itself uses same-origin paths.
  beforeAll(() => {
    client.setConfig({ baseUrl: 'http://localhost' });
  });
  afterAll(() => {
    client.setConfig({ baseUrl: '' });
  });
  afterEach(() => {
    vi.unstubAllGlobals();
  });

  it('lets the generated client read a level-3 run', async () => {
    vi.stubGlobal(
      'fetch',
      vi.fn(() => Promise.resolve(json(asLevel3(body), { [API_LEVEL_HEADER]: '3' }))),
    );
    const { data } = await getRun({ path: { run_id: body.id }, throwOnError: true });
    expect(data.state.marks).toEqual([]);
    expect(data.state.last_activity_at).toBeNull();
  });

  it('normalises a cached response whatever level it says', async () => {
    const res = await level3Compat(() =>
      Promise.resolve(json(asLevel3(body), { [API_LEVEL_HEADER]: '4', [FROM_CACHE_HEADER]: '1' })),
    )('http://localhost/x');
    expect(((await res.json()) as { state: { marks: unknown } }).state.marks).toEqual([]);
  });

  it('passes a fresh level-4 response, an error and a non-JSON body through untouched', async () => {
    for (const res of [
      json(asLevel3(body), { [API_LEVEL_HEADER]: '4' }),
      new Response('{"code":"x"}', {
        status: 422,
        headers: { 'Content-Type': 'application/json' },
      }),
      new Response('<html>', { status: 200, headers: { 'Content-Type': 'text/html' } }),
      new Response('not json', { status: 200, headers: { 'Content-Type': 'application/json' } }),
    ]) {
      expect(await level3Compat(() => Promise.resolve(res))('http://localhost/x')).toBe(res);
    }
  });
});
