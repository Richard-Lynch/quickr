/**
 * Topic builder: editable draft state <-> API question config.
 *
 * Drafts keep every constraint as a string (straight from inputs) plus a bit of
 * UI bookkeeping (`uid`, `keyEdited`, `locked`). The schema factories below validate a
 * draft with the same rules as the backend (`backend/app/schemas/questions.py`,
 * `api.py`), using the ceilings from `GET /limits`, and transform it into the API
 * shape; each question is finally checked against the generated zod schema for its
 * type so the client can never drift from the OpenAPI contract.
 */
import { z } from 'zod';

import { cleanMessage } from '../api/errors';
import { FALLBACK_LIMITS, patternOf } from '../api/limits';
import type { Limits, TimerInput as Timer, TimerOutput, Variable } from '../client';
import {
  zDoubleQuestionInput,
  zEnumQuestionInput,
  zIntQuestionInput,
  zStrQuestionInput,
} from '../client/zod.gen';
import { parseNumberInput } from './answerSchema';
import type { Question, QuestionInput, QuestionType } from './questions';
import {
  emptyScheduleDraft,
  scheduleFromDraft,
  type ScheduleDraft,
  type ScheduleInput,
} from './schedule';
import { plural } from './format';
import { fmtDuration } from './runs/format';
import { MAX_EXPR_MS, tryEvaluate } from './runs/timerExpr';
import { casefold } from './caseFold';
import { builderStrip, charCount } from './text';

export interface DraftOption {
  uid: string;
  value: string;
  label: string;
  archived: boolean;
  /** Value was typed by hand — stop deriving it from the label. */
  valueEdited: boolean;
  /** Exists in a published version: can be archived, never removed or renamed. */
  locked: boolean;
}

export interface DraftQuestion {
  uid: string;
  type: QuestionType;
  key: string;
  label: string;
  help_text: string;
  required: boolean;
  /** Key was typed by hand — stop deriving it from the label. */
  keyEdited: boolean;
  /** Exists in the published version: key and type are immutable. */
  locked: boolean;
  // numeric
  min: string;
  max: string;
  unit: string;
  decimals: string;
  // str
  min_length: string;
  max_length: string;
  multiline: boolean;
  // enum
  options: DraftOption[];
  multiple: boolean;
  min_selected: string;
  max_selected: string;
  /** Published as multi-select: can never go back to single-select under this key. */
  publishedMultiple: boolean;
}

/** An alert on a step or lap type (timers2.md §1.1): a cue at `at` (an expression, §2). */
export interface DraftAlert {
  uid: string;
  /** Derived from the label (unique within its owner) until published; fixed from then on. */
  key: string;
  label: string;
  /** The expression as typed: never trimmed, so an error's position is an offset into it. */
  at: string;
  /** Exists in the base version: renaming keeps its key. */
  locked: boolean;
}

/** A named step of a timed topic (timers.md §2.1). */
export interface DraftStep {
  uid: string;
  /** Derived from the label until the step is published; fixed from then on. */
  key: string;
  label: string;
  /** Exists in the base version: renaming keeps its key, so stats join across versions. */
  locked: boolean;
  alerts: DraftAlert[];
}

/** A lap type (timers2.md §1.1): laps cycle through them; its key shares the steps' namespace. */
export interface DraftLapType {
  uid: string;
  /** Derived from the label until the lap type is published; fixed from then on. */
  key: string;
  label: string;
  /** Exists in the base version: renaming keeps its key, so stats join across versions. */
  locked: boolean;
  alerts: DraftAlert[];
  /** The type's target per run in ms (run-epic.md §1.7). The PWA has no field for it yet: it is
   * carried from the loaded timer to the published one, so an edit here never drops it. */
  target_ms?: number | null | undefined;
}

/** A variable alerts refer to (timers2.md §1.1): a name and a duration typed as `m:ss` or
 * `h:mm:ss`. */
export interface DraftVariable {
  uid: string;
  /** Lowercased on entry. */
  name: string;
  duration: string;
}

export interface TopicDraft {
  name: string;
  slug: string;
  slugEdited: boolean;
  description: string;
  questions: DraftQuestion[];
  /** The topic is timed: publishing sends a `timer` (with `steps`), else `timer: null`. */
  timed: boolean;
  /** The timer's steps, in order. Empty while timed is a plain stopwatch. */
  steps: DraftStep[];
  /** The timer's lap types, in order. Empty: laps are untyped ("Lap n"). */
  laps: DraftLapType[];
  /** The variables the alerts refer to. */
  variables: DraftVariable[];
  /** The timer's automatic end and run noun (run-epic.md §1.6): carried through like a lap
   * type's `target_ms`. */
  auto_end_ms?: number | null | undefined;
  run_noun?: string | null | undefined;
  /** Only used when publishing a new version. */
  change_note: string;
  /** Only used when creating a topic (an existing topic's schedule is edited in settings). */
  schedule: ScheduleDraft;
}

let uidCounter = 0;
export function uid(prefix = 'd'): string {
  uidCounter += 1;
  return `${prefix}${Date.now().toString(36)}${uidCounter.toString(36)}`;
}

const DIACRITICS = /[̀-ͯ]/g;

/** "Hours slept (approx.)" -> "hours_slept_approx". Always matches the key pattern or is ''. */
export function toSnakeKey(label: string): string {
  return label
    .normalize('NFKD')
    .replace(DIACRITICS, '')
    .toLowerCase()
    .replace(/[^a-z0-9]+/g, '_')
    .replace(/^_+|_+$/g, '')
    .replace(/^[0-9_]+/, '')
    .slice(0, 63)
    .replace(/_+$/, '');
}

/** Mirrors backend `slugify`. */
export function slugify(name: string): string {
  return name
    .normalize('NFKD')
    .replace(DIACRITICS, '')
    .toLowerCase()
    .replace(/[^a-z0-9]+/g, '-')
    .replace(/^-+|-+$/g, '')
    .slice(0, 64)
    .replace(/-+$/, '');
}

/** First key based on `base` not present in `taken` (base, base_2, base_3, ...). */
export function uniqueKey(base: string, taken: Iterable<string>): string {
  const used = new Set(taken);
  const root = base || 'question';
  if (!used.has(root)) return root;
  for (let i = 2; ; i++) {
    const suffix = `_${i}`;
    const candidate = root.slice(0, 63 - suffix.length) + suffix;
    if (!used.has(candidate)) return candidate;
  }
}

export function newDraftOption(label = '', taken: Iterable<string> = []): DraftOption {
  const derived = toSnakeKey(label);
  return {
    uid: uid('o'),
    value: label ? uniqueKey(derived || 'option', taken) : '',
    label,
    archived: false,
    valueEdited: false,
    locked: false,
  };
}

export function newDraftQuestion(type: QuestionType): DraftQuestion {
  const options: DraftOption[] = [];
  if (type === 'enum') {
    options.push(newDraftOption('Yes'), newDraftOption('No', ['yes']));
  }
  return {
    uid: uid('q'),
    type,
    key: '',
    label: '',
    help_text: '',
    required: true,
    keyEdited: false,
    locked: false,
    min: '',
    max: '',
    unit: '',
    decimals: type === 'double' ? '1' : '',
    min_length: '0',
    max_length: '500',
    multiline: false,
    options,
    multiple: false,
    min_selected: '',
    max_selected: '',
    publishedMultiple: false,
  };
}

const s = (v: number | null | undefined): string =>
  v === null || v === undefined ? '' : String(v);

/** Draft from a published question. `locked` marks it as existing server-side. */
export function draftFromQuestion(q: Question, locked: boolean): DraftQuestion {
  const base = newDraftQuestion(q.type);
  const common = {
    ...base,
    key: q.key,
    label: q.label,
    help_text: q.help_text ?? '',
    required: q.required,
    keyEdited: true,
    locked,
  };
  switch (q.type) {
    case 'int':
      return { ...common, min: s(q.min), max: s(q.max), unit: q.unit ?? '' };
    case 'double':
      return {
        ...common,
        min: s(q.min),
        max: s(q.max),
        unit: q.unit ?? '',
        decimals: s(q.decimals),
      };
    case 'str':
      return {
        ...common,
        min_length: String(q.min_length),
        max_length: String(q.max_length),
        multiline: q.multiline,
      };
    case 'enum':
      return {
        ...common,
        options: q.options.map((o) => ({
          uid: uid('o'),
          value: o.value,
          label: o.label,
          archived: o.archived,
          valueEdited: true,
          locked,
        })),
        multiple: q.multiple,
        min_selected: s(q.min_selected),
        max_selected: s(q.max_selected),
        publishedMultiple: locked && q.multiple,
      };
  }
}

/** The timer fields of a draft. */
export type TimerDraft = Pick<
  TopicDraft,
  'timed' | 'steps' | 'laps' | 'variables' | 'auto_end_ms' | 'run_noun'
>;

type AlertLike = Pick<
  NonNullable<Timer['steps'][number]['alerts']>[number],
  'key' | 'label' | 'at'
>;

const draftAlerts = (alerts: readonly AlertLike[] | undefined): DraftAlert[] =>
  (alerts ?? []).map((a) => ({
    uid: uid('a'),
    key: a.key,
    label: a.label,
    at: a.at,
    locked: true,
  }));

/** The draft a published timer opens as: its steps, lap types and alerts locked, so their keys
 * never change. A v1 timer (`{steps}`) opens with no lap types, variables or alerts. */
export function draftFromTimer(timer: Timer | null): TimerDraft {
  return {
    timed: timer !== null,
    steps: (timer?.steps ?? []).map((s) => ({
      uid: uid('s'),
      key: s.key,
      label: s.label,
      locked: true,
      alerts: draftAlerts(s.alerts),
    })),
    laps: (timer?.laps ?? []).map((l) => ({
      uid: uid('l'),
      key: l.key,
      label: l.label,
      locked: true,
      alerts: draftAlerts(l.alerts),
      target_ms: l.target_ms ?? null,
    })),
    variables: (timer?.variables ?? []).map((v) => ({
      uid: uid('v'),
      name: v.name,
      duration: durationText(v.ms),
    })),
    auto_end_ms: timer?.auto_end_ms ?? null,
    run_noun: timer?.run_noun ?? null,
  };
}

/** `timer`: the base version's (`TopicVersionOut.timer`); TopicDetail doesn't carry it. */
export function draftFromTopic(
  topic: {
    name: string;
    slug: string;
    description: string;
    questions: readonly Question[];
  },
  timer: Timer | null = null,
): TopicDraft {
  return {
    name: topic.name,
    slug: topic.slug,
    slugEdited: true,
    change_note: '',
    description: topic.description,
    questions: topic.questions.map((q) => draftFromQuestion(q, true)),
    ...draftFromTimer(timer),
    schedule: emptyScheduleDraft(),
  };
}

/** A new topic starts with no questions: as it is, logging it takes one tap. */
export function emptyTopicDraft(): TopicDraft {
  return {
    name: '',
    slug: '',
    slugEdited: false,
    description: '',
    questions: [],
    timed: false,
    steps: [],
    laps: [],
    variables: [],
    change_note: '',
    schedule: emptyScheduleDraft(),
  };
}

/** A step's key from its label: snake_case, unique among `taken`; '' for a blank label. */
/** A step key some version of the topic has used, with its latest label (`stepHistory`). */
export interface HistoricStep {
  key: string;
  label: string;
}

/**
 * Every step key any version has used, with the label of the latest version that has it
 * (versions in any order). Stats join on keys across versions (timers.md §2.1, §9), so a
 * new step must not take a retired step's key unless it is that step.
 */
export function stepHistory(
  versions: readonly { version: number; timer: Timer | null }[],
): HistoricStep[] {
  const labels = new Map<string, string>();
  for (const v of [...versions].sort((a, b) => a.version - b.version))
    for (const step of v.timer?.steps ?? []) labels.set(step.key, step.label);
  return [...labels].map(([key, label]) => ({ key, label }));
}

/**
 * A new step's key from its label; '' for a blank label. `taken`: the other draft steps'
 * keys. A label matching (ignoring case and surrounding space) a historic step whose key is
 * free is that step again, and takes its key; otherwise the key is derived from the label
 * and unique among `taken` and every historic key (`prep`, else `prep_2`…).
 */
export function stepKeyFor(
  label: string,
  taken: Iterable<string>,
  history: readonly HistoricStep[] = [],
): string {
  if (!builderStrip(label)) return '';
  const used = new Set(taken);
  const same = history.find((h) => !used.has(h.key) && fold(h.label) === fold(label));
  if (same) return same.key;
  return uniqueKey(toSnakeKey(label) || 'step', [...used, ...history.map((h) => h.key)]);
}

/** A new, unpublished step. `taken`: the other steps' keys (and the lap types', which share the
 * namespace: {@link takenTimerKeys}); `history`: see {@link stepKeyFor}. */
export function newDraftStep(
  label = '',
  taken: Iterable<string> = [],
  history: readonly HistoricStep[] = [],
): DraftStep {
  return {
    uid: uid('s'),
    key: stepKeyFor(label, taken, history),
    label,
    locked: false,
    alerts: [],
  };
}

/** Rename a step. A published step keeps its key; a new one re-derives it from the label. */
export function withStepLabel(
  step: DraftStep,
  label: string,
  takenKeys: Iterable<string>,
  history: readonly HistoricStep[] = [],
): DraftStep {
  if (step.locked) return { ...step, label };
  return { ...step, label, key: stepKeyFor(label, takenKeys, history) };
}

// ---------------------------------------------------------------------------
// Timer v2: lap types, variables, alerts (timers2.md §1)
// ---------------------------------------------------------------------------

/** Every key the topic's versions have used, for steps and for lap types (one namespace). */
export interface TimerHistory {
  steps: HistoricStep[];
  laps: HistoricStep[];
}

/** {@link stepHistory} for steps and for lap types. */
export function timerHistory(
  versions: readonly { version: number; timer: Timer | null }[],
): TimerHistory {
  const laps = new Map<string, string>();
  for (const v of [...versions].sort((a, b) => a.version - b.version))
    for (const lap of v.timer?.laps ?? []) laps.set(lap.key, lap.label);
  return {
    steps: stepHistory(versions),
    laps: [...laps].map(([key, label]) => ({ key, label })),
  };
}

/**
 * The keys a step (`kind: 'step'`) or lap type at `index` must avoid, beyond its own kind's
 * history: the draft's other steps and lap types (one namespace, timers2.md §1.1), and for a
 * step the historic lap-type keys (a lap type's key function adds the historic step keys).
 */
export function takenTimerKeys(
  draft: Pick<TimerDraft, 'steps' | 'laps'>,
  kind: 'step' | 'lap',
  index: number,
  history: TimerHistory = { steps: [], laps: [] },
): string[] {
  const steps = draft.steps.filter((_, i) => kind !== 'step' || i !== index).map((x) => x.key);
  const laps = draft.laps.filter((_, i) => kind !== 'lap' || i !== index).map((x) => x.key);
  return kind === 'step'
    ? [...steps, ...laps, ...history.laps.map((h) => h.key)]
    : [...laps, ...steps];
}

/**
 * A new lap type's key from its label; '' for a blank label. As {@link stepKeyFor}, with the
 * lap-type history: a label matching a retired lap type whose key is free takes that key back;
 * otherwise the key is derived (`lap` for a label with no letters) and avoids `taken` (the
 * draft's other lap types and its steps), every historic lap-type key and every historic step
 * key.
 */
export function lapTypeKeyFor(
  label: string,
  taken: Iterable<string>,
  history: TimerHistory = { steps: [], laps: [] },
): string {
  if (!builderStrip(label)) return '';
  const used = new Set(taken);
  const same = history.laps.find((h) => !used.has(h.key) && fold(h.label) === fold(label));
  if (same) return same.key;
  return uniqueKey(toSnakeKey(label) || 'lap', [
    ...used,
    ...history.laps.map((h) => h.key),
    ...history.steps.map((h) => h.key),
  ]);
}

/** A new, unpublished lap type. */
export function newDraftLapType(
  label = '',
  taken: Iterable<string> = [],
  history: TimerHistory = { steps: [], laps: [] },
): DraftLapType {
  return {
    uid: uid('l'),
    key: lapTypeKeyFor(label, taken, history),
    label,
    locked: false,
    alerts: [],
  };
}

/** Rename a lap type. A published one keeps its key; a new one re-derives it. */
export function withLapTypeLabel(
  lap: DraftLapType,
  label: string,
  takenKeys: Iterable<string>,
  history: TimerHistory = { steps: [], laps: [] },
): DraftLapType {
  if (lap.locked) return { ...lap, label };
  return { ...lap, label, key: lapTypeKeyFor(label, takenKeys, history) };
}

/** An alert's key from its label, unique among `taken` (its owner's other alerts); `alert` for a
 * label with no letters, '' for a blank one. */
export function alertKeyFor(label: string, taken: Iterable<string>): string {
  if (!builderStrip(label)) return '';
  return uniqueKey(toSnakeKey(label) || 'alert', taken);
}

/** A new, unpublished alert. */
export function newDraftAlert(label = '', taken: Iterable<string> = [], at = ''): DraftAlert {
  return { uid: uid('a'), key: alertKeyFor(label, taken), label, at, locked: false };
}

/** Rename an alert. A published one keeps its key; a new one re-derives it. */
export function withAlertLabel(
  alert: DraftAlert,
  label: string,
  takenKeys: Iterable<string>,
): DraftAlert {
  if (alert.locked) return { ...alert, label };
  return { ...alert, label, key: alertKeyFor(label, takenKeys) };
}

export function newDraftVariable(name = '', duration = ''): DraftVariable {
  return { uid: uid('v'), name: name.toLowerCase(), duration };
}

/** A variable's name as entered: lowercased (the server stores it so, timers2.md §1.1). */
export function withVariableName(v: DraftVariable, name: string): DraftVariable {
  return { ...v, name: name.toLowerCase() };
}

const DURATION_RE = /^(?:(\d+):([0-5]\d):([0-5]\d)|(\d+):([0-5]\d))(?:\.(\d{1,3}))?$/;

/** `m:ss` or `h:mm:ss` (seconds may carry up to three decimals) as ms; null when it isn't one. */
export function parseDurationText(text: string): number | null {
  const m = DURATION_RE.exec(text.trim());
  if (!m) return null;
  const [, h, hm, hs, mm, ms, frac] = m;
  const hours = h ? Number(h) : 0;
  const minutes = Number(h ? hm : mm);
  const seconds = Number(h ? hs : ms);
  const fraction = frac ? Number(frac.padEnd(3, '0')) : 0;
  const total = ((hours * 60 + minutes) * 60 + seconds) * 1000 + fraction;
  return Number.isSafeInteger(total) ? total : null;
}

/** A variable's duration as the editor shows it: `m:ss` or `h:mm:ss`, with ms when it has any. */
export function durationText(ms: number): string {
  const rest = ms % 1000;
  return rest ? `${fmtDuration(ms)}.${String(rest).padStart(3, '0')}` : fmtDuration(ms);
}

/** Apply a label change, deriving the key while it has not been hand-edited. */
export function withLabel(
  q: DraftQuestion,
  label: string,
  takenKeys: Iterable<string>,
): DraftQuestion {
  if (q.keyEdited || q.locked) return { ...q, label };
  return { ...q, label, key: builderStrip(label) ? uniqueKey(toSnakeKey(label), takenKeys) : '' };
}

// ---------------------------------------------------------------------------
// Validation + transformation
// ---------------------------------------------------------------------------

type Path = (string | number)[];
export interface Issue {
  path: Path;
  message: string;
}

const KEY_MESSAGE = 'Use lower_snake_case: a–z, 0–9, _ (start with a letter, max 63)';

export function keyPattern(limits: Limits): RegExp {
  return patternOf(limits.key_pattern, FALLBACK_LIMITS.key_pattern);
}

export function slugPattern(limits: Limits): RegExp {
  return patternOf(limits.slug_pattern, FALLBACK_LIMITS.slug_pattern);
}

function parseConstraint(
  issues: Issue[],
  raw: string,
  field: string,
  { integer, min, max }: { integer?: boolean; min?: number; max?: number } = {},
): number | null | undefined {
  const t = raw.trim();
  if (t === '') return null;
  const n = parseNumberInput(t);
  const fail = (message: string): undefined => {
    issues.push({ path: [field], message });
    return undefined;
  };
  if (n === null) {
    fail('Enter a number');
    return;
  }
  if (integer && !Number.isInteger(n)) {
    fail('Must be a whole number');
    return;
  }
  if (integer && !Number.isSafeInteger(n)) {
    fail('Number is too large');
    return;
  }
  if (min !== undefined && n < min) {
    fail(`Must be at least ${String(min)}`);
    return;
  }
  if (max !== undefined && n > max) {
    fail(`Must be at most ${String(max)}`);
    return;
  }
  return n;
}

function maxLength(issues: Issue[], path: Path, value: string, max: number): void {
  const count = charCount(value);
  if (count > max)
    issues.push({
      path,
      message: `At most ${String(max)} characters (${String(count)} now)`,
    });
}

/** Indices of items equal (after `norm`) to an earlier one. */
function duplicates(items: readonly string[], norm: (s: string) => string = (x) => x): number[] {
  const seen = new Set<string>();
  const out: number[] = [];
  items.forEach((item, i) => {
    const k = norm(item);
    if (!k) return;
    if (seen.has(k)) out.push(i);
    seen.add(k);
  });
  return out;
}

/** What the server compares labels and names by: stripped, then Python's `str.casefold()`. */
const fold = (v: string) => casefold(builderStrip(v));

const GENERATED = {
  int: zIntQuestionInput,
  double: zDoubleQuestionInput,
  str: zStrQuestionInput,
  enum: zEnumQuestionInput,
} as const;

/**
 * Validate one draft and convert it to the API's question input shape.
 * Returns the issues (paths relative to the question) or the question.
 */
export function convertDraftQuestion(
  d: DraftQuestion,
  limits: Limits = FALLBACK_LIMITS,
): { ok: true; question: QuestionInput } | { ok: false; issues: Issue[] } {
  const issues: Issue[] = [];
  const key = builderStrip(d.key);
  const label = builderStrip(d.label);
  const helpText = builderStrip(d.help_text);
  const keyRe = keyPattern(limits);
  if (!label) issues.push({ path: ['label'], message: 'Required' });
  maxLength(issues, ['label'], label, limits.max_label_length);
  if (!key) issues.push({ path: ['key'], message: 'Required' });
  else if (!keyRe.test(key)) issues.push({ path: ['key'], message: KEY_MESSAGE });
  maxLength(issues, ['help_text'], helpText, limits.max_help_text_length);

  const common = { key, label, help_text: helpText || null, required: d.required };

  let candidate: Record<string, unknown>;
  switch (d.type) {
    case 'int':
    case 'double': {
      const integer = d.type === 'int';
      const min = parseConstraint(issues, d.min, 'min', { integer });
      const max = parseConstraint(issues, d.max, 'max', { integer });
      if (typeof min === 'number' && typeof max === 'number' && min > max) {
        issues.push({ path: ['max'], message: 'Max must be ≥ min' });
      }
      const unit = builderStrip(d.unit);
      maxLength(issues, ['unit'], unit, limits.max_unit_length);
      candidate = {
        ...common,
        type: d.type,
        min: min ?? null,
        max: max ?? null,
        unit: unit || null,
      };
      if (d.type === 'double') {
        candidate.decimals =
          parseConstraint(issues, d.decimals, 'decimals', {
            integer: true,
            min: 0,
            max: limits.max_decimals,
          }) ?? null;
      }
      break;
    }
    case 'str': {
      const lo = parseConstraint(issues, d.min_length, 'min_length', {
        integer: true,
        min: 0,
        max: limits.max_str_length,
      });
      const hi = parseConstraint(issues, d.max_length, 'max_length', {
        integer: true,
        min: 1,
        max: limits.max_str_length,
      });
      const minLength = lo ?? 0;
      const maxLen = hi ?? 500;
      if (typeof lo !== 'undefined' && typeof hi !== 'undefined' && minLength > maxLen) {
        issues.push({ path: ['max_length'], message: 'Max length must be ≥ min length' });
      }
      candidate = {
        ...common,
        type: 'str',
        min_length: minLength,
        max_length: maxLen,
        multiline: d.multiline,
      };
      break;
    }
    case 'enum': {
      d.options.forEach((o, i) => {
        const value = builderStrip(o.value);
        const optLabel = builderStrip(o.label);
        if (!optLabel) issues.push({ path: ['options', i, 'label'], message: 'Required' });
        maxLength(issues, ['options', i, 'label'], optLabel, limits.max_label_length);
        if (!value) issues.push({ path: ['options', i, 'value'], message: 'Required' });
        else if (!keyRe.test(value))
          issues.push({ path: ['options', i, 'value'], message: KEY_MESSAGE });
      });
      for (const i of duplicates(d.options.map((o) => builderStrip(o.value))))
        issues.push({ path: ['options', i, 'value'], message: 'Another option has this value' });
      for (const i of duplicates(
        d.options.map((o) => o.label),
        fold,
      ))
        issues.push({ path: ['options', i, 'label'], message: 'Another option has this label' });
      const active = d.options.filter((o) => !o.archived).length;
      if (d.options.length === 0) {
        issues.push({ path: ['options'], message: 'Add at least one option' });
      } else if (active === 0) {
        issues.push({ path: ['options'], message: 'At least one option must be active' });
      } else if (d.options.length > limits.max_enum_options) {
        issues.push({
          path: ['options'],
          message: `At most ${String(limits.max_enum_options)} options`,
        });
      }

      let minSel: number | null = null;
      let maxSel: number | null = null;
      if (!d.multiple && d.publishedMultiple) {
        issues.push({
          path: ['multiple'],
          message:
            'Published as multi-select: existing answers are lists, so it can’t become single-select. Add a new question instead.',
        });
      }
      if (d.multiple) {
        const lo = parseConstraint(issues, d.min_selected, 'min_selected', {
          integer: true,
          min: 1,
        });
        const hi = parseConstraint(issues, d.max_selected, 'max_selected', {
          integer: true,
          min: 1,
        });
        minSel = lo ?? null;
        maxSel = hi ?? null;
        if (active > 0) {
          if (minSel !== null && minSel > active)
            issues.push({
              path: ['min_selected'],
              message: `Only ${String(active)} active option${active === 1 ? '' : 's'}`,
            });
          if (maxSel !== null && maxSel > active)
            issues.push({
              path: ['max_selected'],
              message: `Only ${String(active)} active option${active === 1 ? '' : 's'}`,
            });
        }
        if (minSel !== null && maxSel !== null && minSel > maxSel)
          issues.push({ path: ['max_selected'], message: 'Max must be ≥ min' });
      }
      candidate = {
        ...common,
        type: 'enum',
        options: d.options.map((o) => ({
          value: builderStrip(o.value),
          label: builderStrip(o.label),
          archived: o.archived,
        })),
        multiple: d.multiple,
        min_selected: minSel,
        max_selected: maxSel,
      };
      break;
    }
  }

  if (issues.length > 0) return { ok: false, issues };

  // Final word goes to the schema generated from the OpenAPI spec.
  const parsed = GENERATED[d.type].safeParse(candidate);
  if (!parsed.success) {
    return {
      ok: false,
      issues: parsed.error.issues.map((i) => ({
        path: i.path.filter((p): p is string | number => typeof p !== 'symbol'),
        message: i.message,
      })),
    };
  }
  // `candidate` is what we send: it passed the generated schema, and unlike
  // `parsed.data` (whose `.nullish()` fields widen to `| undefined`) it is
  // already exact-optional clean — every field is a value or null.
  return { ok: true, question: candidate as QuestionInput };
}

const draftOptionSchema = z.object({
  uid: z.string(),
  value: z.string(),
  label: z.string(),
  archived: z.boolean(),
  valueEdited: z.boolean(),
  locked: z.boolean(),
});

const draftQuestionShape = z.object({
  uid: z.string(),
  type: z.enum(['int', 'double', 'str', 'enum']),
  key: z.string(),
  label: z.string(),
  help_text: z.string(),
  required: z.boolean(),
  keyEdited: z.boolean(),
  locked: z.boolean(),
  min: z.string(),
  max: z.string(),
  unit: z.string(),
  decimals: z.string(),
  min_length: z.string(),
  max_length: z.string(),
  multiline: z.boolean(),
  options: z.array(draftOptionSchema),
  multiple: z.boolean(),
  min_selected: z.string(),
  max_selected: z.string(),
  publishedMultiple: z.boolean(),
});

const scheduleDraftShape = z.object({
  kind: z.enum(['none', 'daily', 'interval']),
  times: z.array(z.object({ value: z.string() })),
  days: z.array(z.number()),
  timezone: z.string(),
  every: z.string(),
  unit: z.enum(['minutes', 'hours', 'days']),
  notify: z.boolean(),
});

/** Draft question -> API question, with issues reported at draft field paths. */
export function makeDraftQuestionSchema(limits: Limits = FALLBACK_LIMITS) {
  return draftQuestionShape.transform((d, ctx): QuestionInput => {
    const r = convertDraftQuestion(d, limits);
    if (r.ok) return r.question;
    for (const i of r.issues) ctx.addIssue({ code: 'custom', message: i.message, path: i.path });
    return z.NEVER;
  });
}

/** Cross-question rules: unique keys, case-insensitive unique labels, at most the limit. No
 *  questions is fine: that topic logs with one tap (a "single" topic). */
export function questionListIssues(
  questions: readonly Pick<DraftQuestion, 'key' | 'label'>[],
  limits: Limits = FALLBACK_LIMITS,
): Issue[] {
  const issues: Issue[] = [];
  if (questions.length > limits.max_questions)
    issues.push({ path: [], message: `At most ${String(limits.max_questions)} questions` });
  for (const i of duplicates(questions.map((q) => builderStrip(q.key))))
    issues.push({ path: [i, 'key'], message: 'Key already used by another question' });
  for (const i of duplicates(
    questions.map((q) => q.label),
    fold,
  ))
    issues.push({ path: [i, 'label'], message: 'Another question has this label' });
  return issues;
}

export function makeQuestionsSchema(limits: Limits = FALLBACK_LIMITS) {
  return z.array(draftQuestionShape).transform((qs, ctx): QuestionInput[] => {
    const issues = questionListIssues(qs, limits);
    const out: QuestionInput[] = [];
    qs.forEach((q, i) => {
      const r = convertDraftQuestion(q, limits);
      if (r.ok) out.push(r.question);
      else issues.push(...r.issues.map((x) => ({ ...x, path: [i, ...x.path] })));
    });
    if (issues.length === 0) return out;
    for (const i of issues) ctx.addIssue({ code: 'custom', message: i.message, path: i.path });
    return z.NEVER;
  });
}

/**
 * The steps' rules (timers.md §2.1, §5): a label (at most the label limit), a key matching the
 * key pattern, keys unique (labels may repeat, as on the server), at most `max_steps`. Paths
 * are relative to the steps list: `[i, 'label']`, `[i, 'key']`, or `[]` for the list.
 */
export function stepIssues(
  steps: readonly Pick<DraftStep, 'key' | 'label'>[],
  limits: Limits = FALLBACK_LIMITS,
): Issue[] {
  const issues: Issue[] = [];
  const keyRe = keyPattern(limits);
  if (steps.length > limits.max_steps)
    issues.push({ path: [], message: `At most ${String(limits.max_steps)} steps` });
  steps.forEach((step, i) => {
    const label = builderStrip(step.label);
    if (!label) issues.push({ path: [i, 'label'], message: 'Required' });
    maxLength(issues, [i, 'label'], label, limits.max_label_length);
    const key = builderStrip(step.key);
    if (label && !key) issues.push({ path: [i, 'key'], message: 'Required' });
    else if (key && !keyRe.test(key)) issues.push({ path: [i, 'key'], message: KEY_MESSAGE });
  });
  for (const i of duplicates(steps.map((x) => builderStrip(x.key))))
    issues.push({ path: [i, 'key'], message: 'Another step has this key' });
  return issues;
}

const RESERVED_VAR_NAMES = new Set(['ms', 's', 'm', 'h']);

function varNamePattern(limits: Limits): RegExp {
  return new RegExp(`^[a-z][a-z0-9_]{0,${String(Math.max(0, limits.max_var_name_length - 1))}}$`);
}

/** One variable's rules (timers2.md §1.3): a name (lowercased; the pattern; not a unit) and a
 * duration of at most 7 days. Paths relative to the variable: `['name']`, `['duration']`. */
export function convertDraftVariable(
  v: Pick<DraftVariable, 'name' | 'duration'>,
  limits: Limits = FALLBACK_LIMITS,
): { ok: true; variable: Variable } | { ok: false; issues: Issue[] } {
  const issues: Issue[] = [];
  const name = builderStrip(v.name).toLowerCase();
  if (!name) issues.push({ path: ['name'], message: 'Required' });
  else if (!varNamePattern(limits).test(name))
    issues.push({
      path: ['name'],
      message: `Use a–z, 0–9, _ (start with a letter, max ${String(limits.max_var_name_length)})`,
    });
  else if (RESERVED_VAR_NAMES.has(name))
    issues.push({
      path: ['name'],
      message: `'${name}' is a unit (ms, s, m, h) and can't be a variable name`,
    });
  const ms = parseDurationText(v.duration);
  if (!v.duration.trim()) issues.push({ path: ['duration'], message: 'Required' });
  else if (ms === null) issues.push({ path: ['duration'], message: 'Enter m:ss or h:mm:ss' });
  else if (ms > MAX_EXPR_MS) issues.push({ path: ['duration'], message: 'At most 7 days' });
  if (issues.length > 0 || ms === null) return { ok: false, issues };
  return { ok: true, variable: { name, ms } };
}

/** The draft's variables an alert can use: the valid ones, the first of a repeated name. */
function usableVariables(
  variables: readonly Pick<DraftVariable, 'name' | 'duration'>[],
  limits: Limits,
): Map<string, number> {
  const out = new Map<string, number>();
  for (const v of variables) {
    const r = convertDraftVariable(v, limits);
    if (r.ok && !out.has(r.variable.name)) out.set(r.variable.name, r.variable.ms);
  }
  return out;
}

/** The text an expression error shows: the server's 422 message as the PWA shows it
 * (`cleanMessage`), so a field reads the same before and after submitting. */
function exprMessage(message: string): string {
  return cleanMessage(message);
}

export type AlertPreview =
  { ok: true; ms: number; text: string } | { ok: false; message: string; pos: number };

/** An alert's live evaluation (timers2.md §1.6): `fmtDuration(at_ms)`, or the error and the
 * code-point offset it is reported at. */
export function alertPreview(
  at: string,
  variables: readonly Pick<DraftVariable, 'name' | 'duration'>[],
  limits: Limits = FALLBACK_LIMITS,
): AlertPreview {
  const r = tryEvaluate(at, usableVariables(variables, limits), {
    maxLength: limits.max_expr_length,
  });
  if (r.ok) return { ok: true, ms: r.ms, text: fmtDuration(r.ms) };
  return { ok: false, message: exprMessage(r.error.message), pos: r.error.pos };
}

interface TimerDraftFields {
  timed: boolean;
  steps: readonly (Pick<DraftStep, 'key' | 'label'> & { alerts: readonly DraftAlert[] })[];
  laps: readonly (Pick<DraftLapType, 'key' | 'label' | 'target_ms'> & {
    alerts: readonly DraftAlert[];
  })[];
  variables: readonly Pick<DraftVariable, 'name' | 'duration'>[];
  auto_end_ms?: number | null | undefined;
  run_noun?: string | null | undefined;
}

/**
 * The timer's rules (timers2.md §1.3), in the server's order, at draft paths: `['steps', i,
 * 'key']`, `['laps', i, 'label']`, `['variables', i, 'name' | 'duration']`, `[owner, i,
 * 'alerts', j, 'key' | 'label' | 'at']` (owner `steps` or `laps`), or a list (`['laps']`). The
 * server reports the first; this reports them all. An expression's message is the server's.
 */
export function timerIssues(draft: TimerDraftFields, limits: Limits = FALLBACK_LIMITS): Issue[] {
  const issues: Issue[] = [];
  const at = (prefix: Path) => (i: Issue) => issues.push({ ...i, path: [...prefix, ...i.path] });
  const keyRe = keyPattern(limits);
  const { steps, laps, variables } = draft;

  const stepList = stepIssues(steps, limits);
  stepList.filter((i) => i.path.length === 0).forEach(at(['steps']));
  if (laps.length > limits.max_lap_types)
    issues.push({ path: ['laps'], message: `At most ${String(limits.max_lap_types)} lap types` });
  if (variables.length > limits.max_variables)
    issues.push({
      path: ['variables'],
      message: `At most ${String(limits.max_variables)} variables`,
    });
  stepList.filter((i) => i.path.length > 0).forEach(at(['steps']));

  const stepKeys = new Set(steps.map((x) => builderStrip(x.key)).filter(Boolean));
  laps.forEach((lap, i) => {
    const label = builderStrip(lap.label);
    const key = builderStrip(lap.key);
    if (label && !key) issues.push({ path: ['laps', i, 'key'], message: 'Required' });
    else if (key && !keyRe.test(key))
      issues.push({ path: ['laps', i, 'key'], message: KEY_MESSAGE });
    else if (key && stepKeys.has(key))
      issues.push({ path: ['laps', i, 'key'], message: 'A step has this key' });
    if (!label) issues.push({ path: ['laps', i, 'label'], message: 'Required' });
    maxLength(issues, ['laps', i, 'label'], label, limits.max_short_label_length);
  });
  for (const i of duplicates(laps.map((x) => builderStrip(x.key))))
    if (!stepKeys.has(builderStrip(laps[i]?.key ?? '')))
      issues.push({ path: ['laps', i, 'key'], message: 'Another lap type has this key' });

  variables.forEach((v, i) => {
    const r = convertDraftVariable(v, limits);
    if (!r.ok) r.issues.forEach(at(['variables', i]));
  });
  for (const i of duplicates(
    variables.map((v) => v.name),
    fold,
  ))
    issues.push({ path: ['variables', i, 'name'], message: 'Another variable has this name' });

  const owners = [
    ['steps', steps],
    ['laps', laps],
  ] as const;
  for (const [owner, items] of owners)
    items.forEach((item, i) => {
      const alerts = item.alerts;
      if (alerts.length > limits.max_alerts)
        issues.push({
          path: [owner, i, 'alerts'],
          message: `At most ${String(limits.max_alerts)} alerts`,
        });
      alerts.forEach((a, j) => {
        const path = [owner, i, 'alerts', j];
        const label = builderStrip(a.label);
        const key = builderStrip(a.key);
        if (!label) issues.push({ path: [...path, 'label'], message: 'Required' });
        maxLength(issues, [...path, 'label'], label, limits.max_short_label_length);
        if (label && !key) issues.push({ path: [...path, 'key'], message: 'Required' });
        else if (key && !keyRe.test(key))
          issues.push({ path: [...path, 'key'], message: KEY_MESSAGE });
      });
      for (const j of duplicates(alerts.map((a) => builderStrip(a.key))))
        issues.push({
          path: [owner, i, 'alerts', j, 'key'],
          message: 'Another alert here has this key',
        });
    });

  const vars = usableVariables(variables, limits);
  for (const [owner, items] of owners)
    items.forEach((item, i) => {
      item.alerts.forEach((a, j) => {
        const r = tryEvaluate(a.at, vars, { maxLength: limits.max_expr_length });
        if (!r.ok)
          issues.push({
            path: [owner, i, 'alerts', j, 'at'],
            message: exprMessage(r.error.message),
          });
      });
    });
  return issues;
}

/** The `timer` a draft publishes: null when not timed, else the normalised v2 timer (every list
 * present, labels trimmed, `at_ms` filled, variable names lowercase; timers2.md §1.4). Issue
 * paths are the draft's ({@link timerIssues}). */
export function timerFromDraft(
  draft: TimerDraftFields,
  limits: Limits = FALLBACK_LIMITS,
): { ok: true; timer: SentTimer | null } | { ok: false; issues: Issue[] } {
  if (!draft.timed) return { ok: true, timer: null };
  const issues = timerIssues(draft, limits);
  if (issues.length > 0) return { ok: false, issues };
  return { ok: true, timer: draftTimer(draft, limits) };
}

const draftAlertShape = z.object({
  uid: z.string(),
  key: z.string(),
  label: z.string(),
  at: z.string(),
  locked: z.boolean(),
});

const draftStepShape = z.object({
  uid: z.string(),
  key: z.string(),
  label: z.string(),
  locked: z.boolean(),
  alerts: z.array(draftAlertShape),
});

const draftLapTypeShape = draftStepShape.extend({ target_ms: z.number().nullable().optional() });

const draftVariableShape = z.object({
  uid: z.string(),
  name: z.string(),
  duration: z.string(),
});

/** The steps field alone (timers.md §2.1); the whole timer is checked by the draft schemas. */
export function makeStepsSchema(limits: Limits = FALLBACK_LIMITS) {
  return z.array(draftStepShape).superRefine((steps, ctx) => {
    for (const i of stepIssues(steps, limits))
      ctx.addIssue({ code: 'custom', message: i.message, path: i.path });
  });
}

const draftTimerShape = z.object({
  steps: z.array(draftStepShape),
  laps: z.array(draftLapTypeShape),
  variables: z.array(draftVariableShape),
  auto_end_ms: z.number().nullable().optional(),
  run_noun: z.string().nullable().optional(),
});

/**
 * Adds the timer's issues ({@link timerIssues}) at the draft's paths, whatever `timed` says
 * (the builder empties the timer fields when Timed is switched off), and even when other
 * fields failed, so they show next to the questions'.
 */
function refineTimer(limits: Limits) {
  return [
    (
      d: { steps: DraftStep[]; laps: DraftLapType[]; variables: DraftVariable[] },
      ctx: z.RefinementCtx,
    ) => {
      for (const i of timerIssues({ timed: true, ...d }, limits))
        ctx.addIssue({ code: 'custom', message: i.message, path: i.path });
    },
    {
      // Zod skips an object's refinements once a field has failed; the timer's rules only need
      // its own (shape-checked) fields.
      when: (payload: { value: unknown }) => draftTimerShape.safeParse(payload.value).success,
    },
  ] as const;
}

/** What changed in the timer between two versions, for the review sheet; [] when nothing.
 * Steps, then lap types, variables and alerts (timers2.md §1.6). */
export function timerChanges(base: Timer | null, next: Timer | null): string[] {
  if (base === null && next === null) return [];
  if (next === null) return ['No longer timed'];
  const out: string[] = [];
  if (base === null) {
    const n = next.steps.length;
    out.push(n ? `Timed, with ${plural(n, 'step')}` : 'Timed, as a stopwatch (no steps)');
  } else {
    out.push(...listChanges(base.steps, next.steps, 'Step', 'Steps'));
  }
  const was: Timer = base ?? { steps: [] };
  out.push(...listChanges(was.laps ?? [], next.laps ?? [], 'Lap type', 'Lap types'));
  out.push(...variableChanges(was.variables ?? [], next.variables ?? []));
  out.push(...alertChanges(was, next));
  return out;
}

/** Added / renamed / removed / reordered, by key. */
function listChanges(
  before: readonly { key: string; label: string }[],
  after: readonly { key: string; label: string }[],
  noun: string,
  plural_: string,
): string[] {
  const out: string[] = [];
  const old = new Map(before.map((s) => [s.key, s]));
  const now = new Set(after.map((s) => s.key));
  for (const s of after) {
    const o = old.get(s.key);
    if (!o) out.push(`${noun} added: ${s.label}`);
    else if (o.label !== s.label) out.push(`${noun} renamed: ${o.label} → ${s.label}`);
  }
  for (const s of before) if (!now.has(s.key)) out.push(`${noun} removed: ${s.label}`);
  const keptBefore = before.filter((s) => now.has(s.key)).map((s) => s.key);
  const keptAfter = after.filter((s) => old.has(s.key)).map((s) => s.key);
  if (keptBefore.join('\n') !== keptAfter.join('\n')) out.push(`${plural_} reordered`);
  return out;
}

function variableChanges(before: readonly Variable[], after: readonly Variable[]): string[] {
  const out: string[] = [];
  const old = new Map(before.map((v) => [v.name, v]));
  const now = new Set(after.map((v) => v.name));
  for (const v of after) {
    const o = old.get(v.name);
    if (!o) out.push(`Variable added: ${v.name} = ${durationText(v.ms)}`);
    else if (o.ms !== v.ms)
      out.push(`Variable changed: ${v.name}, ${durationText(o.ms)} → ${durationText(v.ms)}`);
  }
  for (const v of before) if (!now.has(v.name)) out.push(`Variable removed: ${v.name}`);
  return out;
}

/** Per owner in the new timer's order (steps, then lap types): added, renamed, changed, then
 * removed alerts. A removed owner's alerts go with it; a new owner's are listed as added. */
function alertChanges(base: Timer, next: Timer): string[] {
  const out: string[] = [];
  const owners = (t: Timer) => [
    ...t.steps.map((s) => ['step', s] as const),
    ...(t.laps ?? []).map((l) => ['lap', l] as const),
  ];
  const old = new Map(owners(base).map(([kind, o]) => [`${kind}:${o.key}`, o]));
  for (const [kind, owner] of owners(next)) {
    const before = old.get(`${kind}:${owner.key}`)?.alerts ?? [];
    const after = owner.alerts ?? [];
    const was = new Map(before.map((a) => [a.key, a]));
    const now = new Set(after.map((a) => a.key));
    const name = owner.label;
    for (const a of after) {
      const o = was.get(a.key);
      if (!o) {
        out.push(`Alert added: ${name} · ${a.label} at ${a.at}`);
        continue;
      }
      if (o.label !== a.label) out.push(`Alert renamed: ${name} · ${o.label} → ${a.label}`);
      if (o.at !== a.at) out.push(`Alert changed: ${name} · ${a.label}, ${o.at} → ${a.at}`);
    }
    for (const a of before) if (!now.has(a.key)) out.push(`Alert removed: ${name} · ${a.label}`);
  }
  return out;
}

function nameSchema(limits: Limits) {
  return z
    .string()
    .overwrite(builderStrip)
    .min(1, 'Give the topic a name')
    .refine(
      (v) => charCount(v) <= limits.max_topic_name_length,
      `At most ${String(limits.max_topic_name_length)} characters`,
    );
}

function descriptionSchema(limits: Limits) {
  return z
    .string()
    .overwrite(builderStrip)
    .refine(
      (v) => charCount(v) <= limits.max_description_length,
      `At most ${String(limits.max_description_length)} characters`,
    );
}

const SLUG_MESSAGE = 'Lowercase letters, digits and dashes (start with a letter or digit, max 64)';

export function makeScheduleSchema(limits: Limits = FALLBACK_LIMITS) {
  return scheduleDraftShape.transform((d, ctx): ScheduleInput | null => {
    const r = scheduleFromDraft(d, limits);
    if (r.ok) return r.schedule;
    for (const i of r.issues) ctx.addIssue({ code: 'custom', message: i.message, path: i.path });
    return z.NEVER;
  });
}

/** Validates a whole topic draft and outputs a `TopicCreate` body. */
export function makeTopicDraftSchema(limits: Limits = FALLBACK_LIMITS) {
  const slugRe = slugPattern(limits);
  return z
    .object({
      name: nameSchema(limits),
      slug: z
        .string()
        .overwrite(builderStrip)
        .refine((v) => v === '' || slugRe.test(v), SLUG_MESSAGE)
        .transform((v) => (v === '' ? null : v)),
      slugEdited: z.boolean(),
      description: descriptionSchema(limits),
      questions: makeQuestionsSchema(limits),
      timed: z.boolean(),
      ...draftTimerShape.shape,
      change_note: z.string(),
      schedule: makeScheduleSchema(limits),
    })
    .superRefine(...refineTimer(limits))
    .transform(
      ({
        name,
        slug,
        description,
        questions,
        schedule,
        timed,
        steps,
        laps,
        variables,
        auto_end_ms,
        run_noun,
      }) => ({
        name,
        slug,
        description,
        questions,
        schedule,
        timer: timed ? draftTimer({ steps, laps, variables, auto_end_ms, run_noun }, limits) : null,
      }),
    );
}

/** The timer a draft sends: the normalised timer, its level-4 fields present only when set. */
export type SentTimer = Omit<TimerOutput, 'laps' | 'auto_end_ms' | 'run_noun'> & {
  laps: (Omit<TimerOutput['laps'][number], 'target_ms'> & { target_ms?: number })[];
  auto_end_ms?: number;
  run_noun?: string;
};

/** A valid timer draft ({@link timerIssues} passed) as the API's normalised timer. */
function draftTimer(
  d: Pick<TimerDraftFields, 'steps' | 'laps' | 'variables' | 'auto_end_ms' | 'run_noun'>,
  limits: Limits,
): SentTimer {
  const vars = usableVariables(d.variables, limits);
  const alerts = (list: readonly DraftAlert[]) =>
    list.map((a) => {
      const r = tryEvaluate(a.at, vars, { maxLength: limits.max_expr_length });
      return {
        key: builderStrip(a.key),
        label: builderStrip(a.label),
        at: a.at,
        at_ms: r.ok ? r.ms : 0,
      };
    });
  return {
    steps: d.steps.map((s) => ({
      key: builderStrip(s.key),
      label: builderStrip(s.label),
      alerts: alerts(s.alerts),
    })),
    laps: d.laps.map((l) => ({
      key: builderStrip(l.key),
      label: builderStrip(l.label),
      alerts: alerts(l.alerts),
      // The level-4 fields (run-epic.md §1.6, §1.7) are sent only when set: a server still at
      // level 3 refuses a key it doesn't know, and an unset one reads null either way.
      ...(l.target_ms != null ? { target_ms: l.target_ms } : {}),
    })),
    variables: [...vars].map(([name, ms]) => ({ name, ms })),
    ...(d.auto_end_ms != null ? { auto_end_ms: d.auto_end_ms } : {}),
    ...(d.run_noun != null ? { run_noun: d.run_noun } : {}),
  };
}

export type TopicDraftOutput = z.output<ReturnType<typeof makeTopicDraftSchema>>;

/** Questions + change note for checking / publishing a new version. */
export function makeVersionDraftSchema(limits: Limits = FALLBACK_LIMITS) {
  return z
    .object({
      name: z.string(),
      slug: z.string(),
      slugEdited: z.boolean(),
      description: z.string(),
      questions: makeQuestionsSchema(limits),
      timed: z.boolean(),
      ...draftTimerShape.shape,
      change_note: z
        .string()
        .overwrite(builderStrip)
        .refine(
          (v) => charCount(v) <= limits.max_change_note_length,
          `At most ${String(limits.max_change_note_length)} characters`,
        ),
      // Not part of a version (edited in topic settings); shape-checked only.
      schedule: scheduleDraftShape,
    })
    .superRefine(...refineTimer(limits))
    .transform(
      ({ questions, change_note, timed, steps, laps, variables, auto_end_ms, run_noun }) => ({
        questions,
        change_note,
        timer: timed ? draftTimer({ steps, laps, variables, auto_end_ms, run_noun }, limits) : null,
      }),
    );
}

export type VersionDraftOutput = z.output<ReturnType<typeof makeVersionDraftSchema>>;

/** Topic metadata only (PATCH). */
export function makeTopicMetaSchema(limits: Limits = FALLBACK_LIMITS) {
  const slugRe = slugPattern(limits);
  return z.object({
    name: nameSchema(limits),
    slug: z.string().overwrite(builderStrip).min(1, 'Required').regex(slugRe, SLUG_MESSAGE),
    description: descriptionSchema(limits),
  });
}

/** Fill defaults so an input-shaped question renders like an API one. */
export function toOutputShape(q: QuestionInput): Question {
  const common = {
    key: q.key,
    label: q.label,
    help_text: q.help_text ?? null,
    required: q.required ?? true,
  };
  switch (q.type) {
    case 'int':
      return {
        ...common,
        type: 'int',
        min: q.min ?? null,
        max: q.max ?? null,
        unit: q.unit ?? null,
      };
    case 'double':
      return {
        ...common,
        type: 'double',
        min: q.min ?? null,
        max: q.max ?? null,
        unit: q.unit ?? null,
        decimals: q.decimals ?? null,
      };
    case 'str':
      return {
        ...common,
        type: 'str',
        min_length: q.min_length ?? 0,
        max_length: q.max_length ?? 500,
        multiline: q.multiline ?? false,
      };
    case 'enum':
      return {
        ...common,
        type: 'enum',
        options: q.options.map((o) => ({
          value: o.value,
          label: o.label,
          archived: o.archived ?? false,
        })),
        multiple: q.multiple ?? false,
        min_selected: q.min_selected ?? null,
        max_selected: q.max_selected ?? null,
      };
    default:
      throw new Error('question type missing');
  }
}

/**
 * Best-effort conversion of one draft for the live preview: placeholder key /
 * label are filled in and invalid constraints are dropped rather than failing.
 */
export function previewQuestion(d: DraftQuestion, index: number): Question {
  const keyRe = keyPattern(FALLBACK_LIMITS);
  const filled: DraftQuestion = {
    ...d,
    key: keyRe.test(builderStrip(d.key)) ? builderStrip(d.key) : `question_${String(index + 1)}`,
    label: builderStrip(d.label) || `Question ${String(index + 1)}`,
  };
  const r = convertDraftQuestion(filled);
  if (r.ok) return toOutputShape(r.question);
  const bad = new Set(r.issues.map((i) => String(i.path[0])));
  const relaxed: DraftQuestion = {
    ...filled,
    help_text: bad.has('help_text') ? '' : filled.help_text,
    unit: bad.has('unit') ? '' : filled.unit,
    min: bad.has('min') || bad.has('max') ? '' : filled.min,
    max: bad.has('min') || bad.has('max') ? '' : filled.max,
    decimals: bad.has('decimals') ? '' : filled.decimals,
    min_length: bad.has('min_length') || bad.has('max_length') ? '0' : filled.min_length,
    max_length: bad.has('min_length') || bad.has('max_length') ? '500' : filled.max_length,
    multiple: filled.multiple || filled.publishedMultiple,
    min_selected: bad.has('min_selected') || bad.has('max_selected') ? '' : filled.min_selected,
    max_selected: bad.has('min_selected') || bad.has('max_selected') ? '' : filled.max_selected,
    options: filled.options
      .filter((o) => builderStrip(o.label))
      .map((o, i) => ({
        ...o,
        value: keyRe.test(o.value) ? o.value : `option_${String(i + 1)}`,
      }))
      .filter((o, i, all) => all.findIndex((x) => x.value === o.value) === i)
      .filter((o, i, all) => all.findIndex((x) => fold(x.label) === fold(o.label)) === i),
    publishedMultiple: false,
  };
  if (relaxed.type === 'enum' && relaxed.options.every((o) => o.archived)) {
    relaxed.options = [];
  }
  const again = convertDraftQuestion(relaxed);
  if (again.ok) return toOutputShape(again.question);
  // Enum with no usable options yet — render it with none.
  return {
    key: filled.key,
    label: filled.label,
    help_text: null,
    required: filled.required,
    type: 'enum',
    options: [],
    multiple: relaxed.multiple,
    min_selected: null,
    max_selected: null,
  };
}

// T2-M3 (F3-EDIT): appearance in the new-topic and settings forms (appearance.md §1.1, §1.3, §7).
// M1 owns the rest of this file, so this block is appended whole (t2-plan.md "Shared files"): it
// reaches `TopicDraft` by declaration merging and wraps M1's schemas instead of editing them.
import {
  checkIcon,
  checkTags,
  COLOR_NAMES,
  EMPTY_APPEARANCE,
  isBlankTag,
  type Appearance,
  type ColorName,
} from './appearance';
import {
  appearanceLimitsOf,
  type AppearanceUpdate,
  type TopicCreateBody,
} from './topicAppearanceSeam';

/**
 * The Appearance card's state: `icon` is the emoji field's text (`''` for none); `tagInput` the tag
 * being typed, which must be added or cleared before the form submits.
 */
export interface AppearanceDraft {
  color: ColorName | null;
  icon: string;
  tags: string[];
  tagInput: string;
}

export interface TopicDraft {
  /** Present in the forms that show the Appearance card (new topic, topic settings). */
  appearance?: AppearanceDraft | undefined;
}

export function appearanceDraftOf(a: Appearance | null): AppearanceDraft {
  return {
    color: a?.color ?? null,
    icon: a?.icon?.value ?? '',
    tags: [...(a?.tags ?? [])],
    tagInput: '',
  };
}

/** An Appearance draft → the wire `Appearance`, with `checkIcon`/`checkTags` and the limits. */
export function makeAppearanceSchema(limits: Limits = FALLBACK_LIMITS) {
  const l = appearanceLimitsOf(limits);
  return z
    .object({
      color: z
        .enum(COLOR_NAMES)
        .nullable()
        .refine((c) => c === null || l.color_names.includes(c), 'Pick one of the colours'),
      icon: z.string().transform((v, ctx): Appearance['icon'] => {
        if (v.trim() === '') return null;
        const r = checkIcon(v.trim(), l.max_icon_length);
        if (r.ok) return { kind: 'emoji', value: r.value };
        ctx.addIssue({ code: 'custom', message: r.message });
        return z.NEVER;
      }),
      tags: z.array(z.string()).transform((tags, ctx) => {
        const r = checkTags(tags, { maxTags: l.max_tags, maxLength: l.max_tag_length });
        if (r.ok) return r.value;
        ctx.addIssue({ code: 'custom', message: r.message, path: r.index < 0 ? [] : [r.index] });
        return z.NEVER;
      }),
      // The editor adds a valid tag on Enter, comma or blur, so text left here is one it refused.
      tagInput: z.string().refine(isBlankTag, 'Fix this tag or clear it'),
    })
    .transform(({ color, icon, tags }): Appearance => ({ color, icon, tags }));
}

/**
 * `makeTopicDraftSchema` plus the appearance: a `TopicCreate` body that carries `appearance` only
 * when it isn't the default (a topic created without one gets the defaults, §1.1).
 */
export function makeTopicDraftAppearanceSchema(limits: Limits = FALLBACK_LIMITS) {
  return z
    .intersection(
      makeTopicDraftSchema(limits),
      z.object({ appearance: makeAppearanceSchema(limits).optional() }),
    )
    .transform(({ appearance, ...body }): TopicCreateBody => {
      const changed = appearance && appearanceChanges(null, appearance);
      return changed ? { ...body, appearance } : body;
    });
}

/** `makeTopicMetaSchema` plus the appearance (topic settings). */
export function makeTopicMetaAppearanceSchema(limits: Limits = FALLBACK_LIMITS) {
  return makeTopicMetaSchema(limits).extend({ appearance: makeAppearanceSchema(limits) });
}

/** The fields of `next` that differ from `base`, for a PATCH; `null` when nothing changed. */
export function appearanceChanges(
  base: Appearance | null,
  next: Appearance,
): AppearanceUpdate | null {
  const b = base ?? EMPTY_APPEARANCE;
  const out: AppearanceUpdate = {};
  if (next.color !== b.color) out.color = next.color;
  if ((next.icon?.value ?? null) !== (b.icon?.value ?? null)) out.icon = next.icon;
  if (next.tags.length !== b.tags.length || next.tags.some((t, i) => t !== b.tags[i]))
    out.tags = next.tags;
  return Object.keys(out).length > 0 ? out : null;
}
// end T2-M3
