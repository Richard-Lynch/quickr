/**
 * A level-3 server's responses, read by this level-4 bundle (docs/specs/run-epic.md §1.1, §1.9;
 * F2 of the review of https://github.com/Richard-Lynch/quickr/pull/472).
 *
 * The generated client validates every response with the generated zod schemas, and
 * `openapi.json` marks the level-4 output keys required. A server still at API level 3 (and a
 * response cached from one) has none of them, so the validator would refuse a run, a timed
 * entry, a timed topic and the timing stats. {@link level3Compat} wraps the client's `fetch`:
 * before the client parses and validates the body, each object that is recognisably one of the
 * shapes level 4 extended gets the missing keys with their documented defaults. Keys that are
 * present are never changed, and a fresh response from a server that reports level 4 or more is
 * passed through untouched.
 *
 * Objects are recognised by shape (the keys every server sends for them), not by route: the
 * same shapes are nested in many responses (an entry page, the change feed, a run's reply to an
 * event). The generated schemas strip keys they don't know, so a default added to an object that
 * only looks like one of these shapes is harmless, except inside a free-form map, whose keys are
 * the user's or another system's: those ({@link FREE_FORM}) are never read or changed.
 */
import { isCachedResponse } from '../lib/runs/serverClock';
import { API_LEVEL_HEADER, parseApiLevel } from './clientVersion';

/** The level whose response keys this file fills in. */
const LEVEL = 4;

type Json = Record<string, unknown>;

const isObject = (v: unknown): v is Json =>
  typeof v === 'object' && v !== null && !Array.isArray(v);
const has = (o: Json, ...keys: string[]): boolean => keys.every((k) => k in o);

/** Set `o[key]` to `value` when the key is missing. True when it was. */
function fill(o: Json, key: string, value: unknown): boolean {
  if (key in o) return false;
  o[key] = value;
  return true;
}

/** The missing level-4 keys of one object, by its shape. True when any was added. */
function fillObject(o: Json): boolean {
  let changed = false;
  const add = (key: string, value: unknown): void => {
    if (fill(o, key, value)) changed = true;
  };
  // RunEventOut
  if (has(o, 'type', 'at', 'arrival', 'effect')) {
    for (const key of ['lap_type', 'label', 'kind', 'excluded', 'gap', 'auto']) add(key, null);
  }
  // RunState
  if (has(o, 'status', 'segments', 'pauses', 'effects')) {
    add('marks', []);
    add('last_activity_at', null);
  }
  // RunOpenSegment (a closed segment has `ended_at`)
  if (has(o, 'index', 'kind', 'label', 'started_at') && !('ended_at' in o)) {
    add('excluded', false);
    add('event_id', null);
    add('opened_by', null);
  }
  // TimingSegment
  if (has(o, 'kind', 'started_at', 'ended_at', 'active_ms', 'paused_ms')) add('excluded', false);
  // Timing
  if (has(o, 'segments', 'pauses', 'complete', 'edited')) {
    add('marks', []);
    add('auto_ended', false);
  }
  // EntryOut
  if (has(o, 'topic_id', 'captured_at', 'answers', 'revision')) add('excluded', false);
  // Timer (output: the server always sends all three lists)
  if (Array.isArray(o.steps) && Array.isArray(o.laps) && Array.isArray(o.variables)) {
    add('auto_end_ms', null);
    add('run_noun', null);
    for (const lap of o.laps) if (isObject(lap) && fill(lap, 'target_ms', null)) changed = true;
  }
  // TopicTiming
  if (has(o, 'runs', 'complete_runs', 'series')) add('excluded_runs', 0);
  // TimingLapTypeStats
  if (has(o, 'key', 'label', 'laps', 'best_ms', 'median_ms', 'mean_ms')) {
    add('target_ms', null);
    add('runs_met', 0);
  }
  // TimingSeriesPoint: with no flag on the wire, everything active counted
  if (has(o, 'entry_id', 'active_ms', 'paused_ms', 'steps', 'lap_types')) {
    add('excluded', false);
    add('counted_ms', o.active_ms);
    add('cycles', 0);
  }
  return changed;
}

/**
 * The response fields that hold a free-form map (`additionalProperties` in `openapi.json`), not
 * an API object: an entry's string `meta`, a question type's JSON Schema, a feedback source's own
 * document, and the maps keyed by event id, option, step or lap type. A key in one of them can be
 * any string, so a map can look like one of the shapes above, and an added key would make the
 * validator refuse it (a string map with a null in it). None holds anything level 4 extended.
 */
const FREE_FORM = new Set([
  'meta',
  'json_schema',
  'source_data',
  'effects',
  'option_counts',
  'steps',
  'lap_types',
]);

/** Whether `value`, found under `key`, is a free-form map (`steps` and `lap_types` are also lists). */
const isFreeForm = (key: string, value: unknown): boolean => FREE_FORM.has(key) && isObject(value);

/**
 * Fill every missing level-4 key in `value`, in place, all the way down, leaving free-form maps
 * ({@link FREE_FORM}) alone. True when anything was added (false for a level-4 response: nothing
 * to do).
 */
export function normaliseLevel3(value: unknown): boolean {
  let changed = false;
  if (Array.isArray(value)) {
    for (const item of value) if (normaliseLevel3(item)) changed = true;
  } else if (isObject(value)) {
    if (fillObject(value)) changed = true;
    for (const [key, child] of Object.entries(value))
      if (!isFreeForm(key, child) && normaliseLevel3(child)) changed = true;
  }
  return changed;
}

/** Whether `res` may lack level-4 keys: cached, or from a server that doesn't report level 4. */
function mayBeOlder(res: Response): boolean {
  if (isCachedResponse(res)) return true;
  const level = parseApiLevel(res.headers.get(API_LEVEL_HEADER));
  return level === null || level < LEVEL;
}

/**
 * `base` with every successful JSON response that may come from an older server normalised
 * ({@link normaliseLevel3}) before the client reads it. A body that isn't JSON after all is
 * passed through as it came: the client reports it.
 */
export function level3Compat(base: typeof fetch): typeof fetch {
  return async (input, init) => {
    const res = await base(input, init);
    if (!res.ok || res.status === 204 || !mayBeOlder(res)) return res;
    if (!(res.headers.get('Content-Type') ?? '').includes('json')) return res;
    let body: unknown;
    try {
      body = await res.clone().json();
    } catch {
      return res; // not JSON: the client's own parse says so
    }
    if (!normaliseLevel3(body)) return res;
    const headers = new Headers(res.headers);
    headers.delete('Content-Length');
    return new Response(JSON.stringify(body), {
      status: res.status,
      statusText: res.statusText,
      headers,
    });
  };
}
