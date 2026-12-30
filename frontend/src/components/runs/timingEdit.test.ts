/** The Edit times model: the server's T2–T5 rules client-side, and the body a save sends. */
import { afterEach, describe, expect, it } from 'vitest';

import type { Timing } from '../../client';
import { parseInstant } from '../../lib/runs/instant';
import {
  checkTimingDraft,
  draftFromTiming,
  fromLocalInput,
  joinLocal,
  localTimeNote,
  needsLevel4,
  nudgeRange,
  nudgeTarget,
  SERVER_BEHIND,
  splitLocal,
  timingFieldOf,
  toLocalSeconds,
  withNewPause,
  withNewSegment,
  withNudge,
  withSegmentStep,
  type TimingDraft,
} from './timingEdit';

const steps = [
  { key: 'shower', label: 'Shower' },
  { key: 'dress', label: 'Dress' },
  { key: 'coffee', label: 'Coffee' },
];

/** Shower 0:00–4:00.250 (paused 1:00–1:30), a lap to 5:00, Dress to 9:00; Coffee skipped. */
const timing: Timing = {
  started_at: '2026-10-23T07:00:00.000Z',
  ended_at: '2026-10-23T07:09:00.000Z',
  active_ms: 510_000,
  paused_ms: 30_000,
  complete: false,
  edited: false,
  terminal_id: null,
  marks: [],
  auto_ended: false,
  segments: [
    seg('step', 'shower', 'Shower', '07:00:00.000', '07:04:00.250', 30_000),
    seg('lap', null, 'Lap 1', '07:04:00.250', '07:05:00.000', 0),
    seg('step', 'dress', 'Dress', '07:05:00.000', '07:09:00.000', 0),
  ],
  skipped: ['coffee'],
  pauses: [
    {
      start: '2026-10-23T07:01:00.000Z',
      end: '2026-10-23T07:01:30.000Z',
      id: null,
      start_id: null,
      end_id: null,
    },
  ],
};

function seg(
  kind: 'step' | 'lap',
  step: string | null,
  label: string,
  from: string,
  to: string,
  paused: number,
): Timing['segments'][number] {
  const a = `2026-10-23T${from}Z`;
  const b = `2026-10-23T${to}Z`;
  return {
    kind,
    step,
    label,
    started_at: a,
    ended_at: b,
    active_ms: parseInstant(b) - parseInstant(a) - paused,
    paused_ms: paused,
    lap_type: null,
    event_id: null,
    opened_by: null,
    excluded: false,
  };
}

const local = (iso: string) => toLocalSeconds(parseInstant(iso));
const at = (hms: string) => local(`2026-10-23T${hms}.000Z`);
/** Well after the run, so the 24-hour bound only bites where a test means it to. */
const NOW = Date.parse('2026-12-01T00:00:00Z');
function segAt(d: TimingDraft, i: number) {
  const s = d.segments[i];
  if (!s) throw new Error(`no segment ${String(i)}`);
  return s;
}
const check = (d: TimingDraft, now = NOW) => checkTimingDraft(d, steps, now);

describe('localTimeNote (clock changes)', () => {
  const env = (globalThis as unknown as { process: { env: Record<string, string | undefined> } })
    .process.env;
  const previous = env.TZ;
  afterEach(() => {
    if (previous === undefined) delete env.TZ;
    else env.TZ = previous;
  });

  it('notes a time that happens twice, and one that is skipped', () => {
    env.TZ = 'Europe/London';
    // Clocks went back at 02:00 BST on 2026-10-25, and forward at 01:00 GMT on 2026-03-29.
    expect(localTimeNote('2026-10-25T01:30:00')).toBe(
      '01:30:00 happens twice that day (the clocks went back): the earlier one is used.',
    );
    expect(localTimeNote('2026-03-29T01:30')).toBe(
      'There is no 01:30:00 that day (the clocks went forward): it reads as 02:30:00.',
    );
    expect(localTimeNote('2026-10-24T01:30:00')).toBeNull();
    expect(localTimeNote('')).toBeNull();
  });
});

describe('timing edit model', () => {
  it('round-trips local input values to the second', () => {
    const ms = parseInstant('2026-10-23T07:04:05.000Z');
    expect(fromLocalInput(toLocalSeconds(ms))).toBe(ms);
    expect(fromLocalInput('nope')).toBeNull();
  });

  it('an untouched draft sends the run’s exact instants, milliseconds included', () => {
    const r = check(draftFromTiming(timing));
    expect(r.errors).toEqual({});
    expect(r.edit).toEqual({
      started_at: '2026-10-23T07:00:00Z',
      segments: [
        { kind: 'step', step: 'shower', ended_at: '2026-10-23T07:04:00.250000Z' },
        { kind: 'lap', step: null, ended_at: '2026-10-23T07:05:00Z' },
        { kind: 'step', step: 'dress', ended_at: '2026-10-23T07:09:00Z' },
      ],
      skipped: ['coffee'],
      pauses: [{ start: '2026-10-23T07:01:00Z', end: '2026-10-23T07:01:30Z' }],
    });
    expect(r.active_ms).toBe(timing.active_ms);
    expect(r.paused_ms).toBe(30_000);
    expect(r.segments.map((s) => [s.label, s.active_ms])).toEqual([
      ['Shower', 210_250],
      ['Lap 1', 59_750],
      ['Dress', 240_000],
    ]);
  });

  it('an edited end moves the next segment’s start and the totals (T2, T5)', () => {
    const d = draftFromTiming(timing);
    d.segments[0] = { ...segAt(d, 0), ended_at: at('07:03:00') };
    const r = check(d);
    expect(r.edit?.segments[0]?.ended_at).toBe('2026-10-23T07:03:00Z');
    expect(r.segments.map((s) => s.active_ms)).toEqual([150_000, 120_000, 240_000]);
    expect(r.active_ms).toBe(510_000);
  });

  it('refuses a segment ending before it starts (T2)', () => {
    const d = draftFromTiming(timing);
    d.segments[2] = { ...segAt(d, 2), ended_at: at('07:04:30') };
    const r = check(d);
    expect(r.errors).toEqual({ 'segments.2.ended_at': 'Before the segment’s start' });
    expect(r.edit).toBeNull();
  });

  it('refuses a step twice, or timed and skipped (T4), and a step not of the version', () => {
    const twice = withSegmentStep(draftFromTiming(timing), 1, 'shower');
    expect(check(twice).errors).toEqual({
      'segments.1.step': "Step 'Shower' appears more than once",
    });
    const d = draftFromTiming(timing);
    d.skipped = ['coffee', 'dress'];
    expect(check(d).errors).toEqual({ 'skipped.1': "Step 'Dress' appears more than once" });
    const gone = draftFromTiming(timing);
    gone.segments[0] = { ...segAt(gone, 0), step: 'bath' };
    expect(check(gone).errors).toEqual({
      'segments.0.step': "'bath' is not a step of the run's version",
    });
  });

  it('timing a skipped step takes it off the skipped list', () => {
    const d = withSegmentStep(draftFromTiming(timing), 1, 'coffee');
    expect(d.skipped).toEqual([]);
    expect(check(d).edit?.segments[1]).toMatchObject({ kind: 'step', step: 'coffee' });
  });

  it('refuses pauses out of order, reversed or outside the run (T3)', () => {
    const before = draftFromTiming(timing);
    before.pauses = [{ uid: 'p', start: at('06:59:00'), end: at('07:01:00') }];
    expect(check(before).errors).toEqual({
      'pauses.0.start': 'Before the run’s start or the previous pause’s end',
    });
    const reversed = draftFromTiming(timing);
    reversed.pauses = [{ uid: 'p', start: at('07:02:00'), end: at('07:01:00') }];
    expect(check(reversed).errors).toEqual({ 'pauses.0.end': 'Before the pause’s start' });
    const after = draftFromTiming(timing);
    after.pauses = [{ uid: 'p', start: at('07:08:00'), end: at('07:10:00') }];
    expect(check(after).errors).toEqual({ 'pauses.0.end': 'After the run’s end' });
    const overlap = draftFromTiming(timing);
    overlap.pauses = [
      { uid: 'p', start: at('07:01:00'), end: at('07:03:00') },
      { uid: 'q', start: at('07:02:00'), end: at('07:04:00') },
    ];
    expect(Object.keys(check(overlap).errors)).toEqual(['pauses.1.start']);
  });

  it('refuses a run longer than 7 days, an empty run and unparsable times', () => {
    const long = draftFromTiming(timing);
    long.segments[2] = { ...segAt(long, 2), ended_at: local('2026-10-31T07:00:00.000Z') };
    expect(check(long).errors).toEqual({
      'segments.2.ended_at': 'More than 7 days after the start',
    });
    const empty = { ...draftFromTiming(timing), segments: [], pauses: [] };
    expect(check(empty).errors).toEqual({ segments: 'Keep at least one segment' });
    const blank = { ...draftFromTiming(timing), started_at: '' };
    expect(check(blank).errors.started_at).toBe('Enter a date and time');
  });

  it('a new segment times the first unused step, else a lap; lap labels follow the order', () => {
    const d = draftFromTiming({ ...timing, skipped: [] });
    const one = withNewSegment(d, steps);
    expect(one.segments[3]).toMatchObject({
      kind: 'step',
      step: 'coffee',
      ended_at: at('07:09:00'),
    });
    const two = withNewSegment(one, steps);
    expect(two.segments[4]).toMatchObject({ kind: 'lap', step: null });
    const laps = withSegmentStep(two, 0, null);
    expect(check(laps).segments.map((s) => s.label)).toEqual([
      'Lap 1',
      'Lap 2',
      'Dress',
      'Coffee',
      'Lap 3',
    ]);
  });

  it('a new segment or pause copies the run end’s exact millisecond (zero length is fine)', () => {
    const odd: Timing = {
      ...timing,
      ended_at: '2026-10-23T07:09:00.750Z',
      segments: [
        ...timing.segments.slice(0, 2),
        seg('step', 'dress', 'Dress', '07:05:00.000', '07:09:00.750', 0),
      ],
    };
    const d = withNewPause(withNewSegment(draftFromTiming(odd), steps));
    const r = check(d);
    expect(r.errors).toEqual({});
    expect(r.edit?.segments[3]?.ended_at).toBe('2026-10-23T07:09:00.750000Z');
    expect(r.edit?.pauses[1]).toEqual({
      start: '2026-10-23T07:09:00.750000Z',
      end: '2026-10-23T07:09:00.750000Z',
    });
  });

  it('untouched fields showing the same second keep their own milliseconds', () => {
    const close: Timing = {
      ...timing,
      started_at: '2026-10-23T07:00:01.100Z',
      ended_at: '2026-10-23T07:00:01.900Z',
      skipped: [],
      segments: [seg('step', 'shower', 'Shower', '07:00:01.100', '07:00:01.900', 0)],
      pauses: [],
    };
    const d = draftFromTiming(close);
    expect(d.started_at).toBe(segAt(d, 0).ended_at);
    expect(check(d).edit).toMatchObject({
      started_at: '2026-10-23T07:00:01.100000Z',
      segments: [{ ended_at: '2026-10-23T07:00:01.900000Z' }],
    });
    // Edited and set back to the same text: the field's own original again.
    const back = { ...d, started_at: at('07:00:00') };
    expect(check({ ...back, started_at: d.started_at }).edit?.started_at).toBe(
      '2026-10-23T07:00:01.100000Z',
    );
  });

  it('accepts a zero-length segment, exactly 7 days, and a pause starting at the run’s start', () => {
    const zero = draftFromTiming(timing);
    zero.segments[0] = { ...segAt(zero, 0), ended_at: at('07:04:30') };
    zero.segments[1] = { ...segAt(zero, 1), ended_at: at('07:04:30') };
    expect(check(zero).errors).toEqual({});
    expect(check(zero).segments[1]?.active_ms).toBe(0);

    const week = draftFromTiming(timing);
    week.segments[2] = { ...segAt(week, 2), ended_at: local('2026-10-30T07:00:00.000Z') };
    expect(check(week).errors).toEqual({});
    week.segments[2] = { ...segAt(week, 2), ended_at: local('2026-10-30T07:00:01.000Z') };
    expect(check(week).errors).toEqual({
      'segments.2.ended_at': 'More than 7 days after the start',
    });

    const atStart = draftFromTiming(timing);
    atStart.pauses = [{ uid: 'p', start: atStart.started_at, end: at('07:00:30') }];
    expect(check(atStart).errors).toEqual({});
    atStart.pauses.push({ uid: 'q', start: at('07:00:30'), end: at('07:01:00') });
    expect(check(atStart).errors).toEqual({});
  });

  it('checks the captured_at bounds on every instant', () => {
    const d = draftFromTiming(timing);
    expect(check({ ...d, started_at: '1999-12-31T12:00:00' }).errors.started_at).toBe(
      'Must not be before 2000-01-01',
    );
    const now = Date.parse('2026-10-23T07:00:00Z');
    expect(check(d, now).errors).toEqual({});
    const late = { ...d, pauses: [{ uid: 'p', start: at('07:08:00'), end: at('07:08:30') }] };
    expect(check(late, now - 24 * 3_600_000 + 8 * 60_000).errors).toEqual({
      'segments.2.ended_at': 'Must not be more than 24 hours in the future',
      'pauses.0.end': 'Must not be more than 24 hours in the future',
    });
  });

  it('maps the server’s field paths onto the form’s', () => {
    expect(timingFieldOf('timing.segments.1.ended_at')).toBe('segments.1.ended_at');
    expect(timingFieldOf('timing')).toBe('');
    expect(timingFieldOf('captured_at')).toBeNull();
  });
});

/** The steppers (iOS: `TimingEditNudgeTests`, the same cases). */
describe('the level-4 fields through a save (run-epic.md §1.2, §1.4)', () => {
  /** Inhale, Hold (bad data), Inhale again (named, out of rotation), then a step. */
  const typed: Timing = {
    ...timing,
    skipped: ['coffee', 'dress'],
    segments: [
      {
        ...seg('lap', null, 'Inhale 1', '07:00:00.000', '07:02:00.000', 30_000),
        lap_type: 'inhale',
      },
      {
        ...seg('lap', null, 'Hold 1', '07:02:00.000', '07:04:00.250', 0),
        lap_type: 'hold',
        excluded: true,
      },
      { ...seg('lap', null, 'Inhale 2', '07:04:00.250', '07:05:00.000', 0), lap_type: 'inhale' },
      { ...seg('step', 'shower', 'Shower', '07:05:00.000', '07:09:00.000', 0), excluded: true },
    ],
  };
  const sent = (draft: TimingDraft, level4 = true) =>
    checkTimingDraft(draft, steps, NOW, level4).edit?.segments.map((s) => ({
      kind: s.kind,
      lap_type: s.lap_type,
      excluded: s.excluded,
    }));

  it('keeps lap_type and excluded through a save', () => {
    expect(sent(draftFromTiming(typed))).toEqual([
      { kind: 'lap', lap_type: 'inhale', excluded: undefined },
      { kind: 'lap', lap_type: 'hold', excluded: true },
      { kind: 'lap', lap_type: 'inhale', excluded: undefined },
      { kind: 'step', lap_type: undefined, excluded: true },
    ]);
  });

  it('keeps the fields of segments it does not touch: an edited time, a removed and an added one', () => {
    let draft = draftFromTiming(typed);
    draft = withNudge(draft, 'segments.0.ended_at', -10, NOW);
    draft = { ...draft, segments: draft.segments.filter((_, i) => i !== 2) };
    draft = withNewSegment(draft, []);
    expect(sent(draft)).toEqual([
      { kind: 'lap', lap_type: 'inhale', excluded: undefined },
      { kind: 'lap', lap_type: 'hold', excluded: true },
      { kind: 'step', lap_type: undefined, excluded: true },
      // Added here: no type (the server gives it the next one) and no flag.
      { kind: 'lap', lap_type: undefined, excluded: undefined },
    ]);
  });

  it('a segment that changes kind loses its type, and keeps its flag', () => {
    const draft = draftFromTiming(typed);
    expect(sent(withSegmentStep(draft, 1, 'dress'))?.[1]).toEqual({
      kind: 'step',
      lap_type: undefined,
      excluded: true,
    });
    expect(sent(withSegmentStep(draft, 3, null))?.[3]).toEqual({
      kind: 'lap',
      lap_type: undefined,
      excluded: true,
    });
    expect(sent(withSegmentStep(draft, 0, null))?.[0]?.lap_type).toBe('inhale');
  });

  it('sends neither key for a timing that has neither', () => {
    const plain = checkTimingDraft(draftFromTiming(timing), steps, NOW).edit;
    for (const s of plain?.segments ?? [])
      expect(Object.keys(s).sort()).toEqual(['ended_at', 'kind', 'step']);
  });

  // Review F3 of https://github.com/Richard-Lynch/quickr/pull/474
  describe('to a level-3 server', () => {
    const breath = ['inhale', 'hold', 'exhale', 'rest'].map((key) => ({ key, label: key }));
    const lap = (key: string, from: string, to: string) => ({
      ...seg('lap', null, `${key} 1`, from, to, 0),
      lap_type: key,
    });
    const rotation: Timing = {
      ...timing,
      skipped: [],
      segments: [
        lap('inhale', '07:00:00.000', '07:02:00.000'),
        lap('hold', '07:02:00.000', '07:04:00.000'),
        lap('exhale', '07:04:00.000', '07:06:00.000'),
        lap('rest', '07:06:00.000', '07:09:00.000'),
      ],
    };
    const old = (draft: TimingDraft) => checkTimingDraft(draft, steps, NOW, false, breath);

    it('sends neither key when every lap has the type rotation gives it', () => {
      const draft = draftFromTiming(rotation);
      expect(needsLevel4(draft, breath)).toBe(false);
      const edit = old(draft).edit;
      expect(edit?.segments).toHaveLength(4);
      for (const s of edit?.segments ?? [])
        expect(Object.keys(s).sort()).toEqual(['ended_at', 'kind', 'step']);
    });

    it('refuses a save whose edited laps no longer follow rotation, where it used to strip them', () => {
      // Remove Hold: Exhale and Rest keep their types, which a level-3 server would rename.
      const loaded = draftFromTiming(rotation);
      const draft = { ...loaded, segments: loaded.segments.filter((_, i) => i !== 1) };
      expect(draft.segments.map((s) => s.lap_type)).toEqual(['inhale', 'exhale', 'rest']);
      expect(needsLevel4(draft, breath)).toBe(true);
      const checked = old(draft);
      expect(checked.edit).toBeNull();
      expect(checked.errors['']).toBe(SERVER_BEHIND);
      // The same draft saves, typed, once the server is at level 4.
      expect(
        checkTimingDraft(draft, steps, NOW, true, breath).edit?.segments.map((s) => s.lap_type),
      ).toEqual(['inhale', 'exhale', 'rest']);
    });

    it('refuses a flagged segment and a named lap', () => {
      expect(old(draftFromTiming(typed)).errors['']).toBe(SERVER_BEHIND);
      const flagged = draftFromTiming(rotation);
      flagged.segments[0] = { ...segAt(flagged, 0), excluded: true };
      expect(old(flagged).edit).toBeNull();
    });
  });
});

describe('withNudge', () => {
  const ms = (hms: string) => Date.parse(`2026-10-23T${hms}Z`);
  const nudge = (d: TimingDraft, path: string, ...steps: number[]) =>
    steps.reduce((x, s) => withNudge(x, path, s, NOW), d);
  const sent = (d: TimingDraft) => {
    const edit = check(d).edit;
    if (!edit) throw new Error(JSON.stringify(check(d).errors));
    return edit.segments.map((x) => parseInstant(x.ended_at));
  };

  it('−10 s three times moves a lap point 30 s; the durations follow, its neighbour keeps its ms', () => {
    const d = nudge(draftFromTiming(timing), 'segments.1.ended_at', -10, -10, -10);
    expect(segAt(d, 1).ended_at).toBe(at('07:04:30'));
    expect(check(d).segments.map((x) => x.active_ms)).toEqual([210_250, 29_750, 270_000]);
    expect(sent(d)).toEqual([ms('07:04:00.250'), ms('07:04:30.000'), ms('07:09:00.000')]);
  });

  it('clamps onto the earlier neighbour’s exact instant, then stops', () => {
    const d = nudge(draftFromTiming(timing), 'segments.1.ended_at', -60);
    expect(sent(d)[1]).toBe(ms('07:04:00.250'));
    expect(nudgeTarget(d, 'segments.1.ended_at', -1, NOW)).toBeNull();
    expect(nudgeTarget(d, 'segments.1.ended_at', 1, NOW)).toBe(ms('07:04:01.250'));
  });

  it('clamps at the later neighbour', () => {
    const d = nudge(draftFromTiming(timing), 'segments.1.ended_at', 60, 60, 60, 60);
    expect(sent(d)[1]).toBe(ms('07:09:00.000'));
    expect(nudgeTarget(d, 'segments.1.ended_at', 1, NOW)).toBeNull();
  });

  it('keeps the start before the first pause and a pause end after its start', () => {
    const d = nudge(draftFromTiming(timing), 'started_at', 60);
    expect(d.started_at).toBe(at('07:01:00'));
    expect(nudgeTarget(d, 'started_at', 1, NOW)).toBeNull();
    const p = nudge(draftFromTiming(timing), 'pauses.0.end', -60);
    expect(p.pauses[0]?.end).toBe(at('07:01:00'));
    expect(nudgeTarget(p, 'pauses.0.start', 1, NOW)).toBeNull();
  });

  it('skips a neighbour that doesn’t parse and bounds by the next one, as the check does', () => {
    const base = draftFromTiming(timing);
    const d: TimingDraft = {
      ...base,
      segments: base.segments.map((x, i) => (i === 1 ? { ...x, ended_at: '' } : x)),
    };
    // Dress's end can't pass Shower's (4:00.250), past the blank lap.
    const moved = nudge(d, 'segments.2.ended_at', -60, -60, -60, -60, -60);
    expect(nudgeTarget(moved, 'segments.2.ended_at', -1, NOW)).toBeNull();
    const fixed = {
      ...moved,
      segments: moved.segments.map((x, i) => (i === 1 ? { ...x, ended_at: at('07:04:00') } : x)),
    };
    expect(check(fixed).errors['segments.2.ended_at']).toBeUndefined();
    expect(nudgeTarget(d, 'segments.1.ended_at', 1, NOW)).toBeNull();
    // A blank pause start: its end is bounded by the run's start, and bounds the start.
    const q: TimingDraft = { ...base, pauses: base.pauses.map((x) => ({ ...x, start: '' })) };
    expect(nudgeTarget(nudge(q, 'pauses.0.end', -60, -60), 'pauses.0.end', -1, NOW)).toBeNull();
    expect(nudge(q, 'started_at', 60, 60).started_at).toBe(at('07:01:30'));
  });

  it('floors a pause start at the last pause end or the start, never a pause start', () => {
    const base = draftFromTiming(timing);
    const first = base.pauses[0];
    if (!first) throw new Error('no pause');
    const d: TimingDraft = {
      ...base,
      pauses: [
        { ...first, uid: 'p0', start: at('06:59:00'), end: '' },
        { ...first, uid: 'p1', start: at('07:01:00'), end: at('07:01:30') },
      ],
    };
    expect(nudgeRange(d, 'pauses.1.start', NOW)?.lo).toBe(ms('07:00:00.000'));
  });

  it('keeps the run’s end within 24 hours of now', () => {
    const d = nudge(draftFromTiming(timing), 'segments.2.ended_at', 60);
    const near = ms('07:09:00.000');
    const end = nudgeTarget(d, 'segments.2.ended_at', 60, near);
    expect(end).toBeLessThanOrEqual(near + 24 * 3_600_000);
  });
});

describe('splitLocal / joinLocal', () => {
  it('splits a value into its date and time of day, and joins them back', () => {
    expect(splitLocal('2026-10-23T07:04:05')).toEqual({ date: '2026-10-23', time: '07:04:05' });
    expect(splitLocal('2026-10-23')).toEqual({ date: '2026-10-23', time: '' });
    expect(splitLocal('T07:04')).toEqual({ date: '', time: '07:04' });
    expect(joinLocal('2026-10-24', '07:04:05')).toBe('2026-10-24T07:04:05');
    expect(joinLocal('2026-10-24', '')).toBe('2026-10-24');
    expect(joinLocal('', '07:04:05')).toBe('T07:04:05');
    for (const value of ['2026-10-23T07:04:05', '2026-10-23', 'T07:04', '', 'nope']) {
      const { date, time } = splitLocal(value);
      expect(joinLocal(date, time)).toBe(value);
    }
  });
});
