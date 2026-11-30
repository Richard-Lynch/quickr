import { useSyncExternalStore } from 'react';

import { readStored, STORAGE_PREFIX, writeStored } from './storage';
import { DEFAULT_THEME, RETIRED_THEMES, THEMES, type ThemeId } from './themes.gen';

/**
 * The app theme (docs/specs/themes.md §5.1): per device, in localStorage, applied as
 * `<html data-app-theme>` (themes.css) and the two `theme-color` metas. index.html's inline script
 * copies the stored id onto `<html>` before the first paint; `initTheme()` then maps retired ids
 * and fixes the metas.
 */
export const THEME_KEY = `${STORAGE_PREFIX}theme`;

/**
 * `id` as a shipped theme: a retired id becomes its replacement, anything else the default.
 * `retired` is a parameter for the tests (the shipped map may be empty).
 */
export function resolveTheme(
  id: string | null | undefined,
  retired: Readonly<Record<string, ThemeId>> = RETIRED_THEMES,
): ThemeId {
  if (!id) return DEFAULT_THEME;
  const shipped = THEMES.find((t) => t.id === id);
  if (shipped) return shipped.id;
  // Own keys only: a stored "constructor" must not find Object.prototype's.
  return Object.hasOwn(retired, id) ? (retired[id] ?? DEFAULT_THEME) : DEFAULT_THEME;
}

/** The stored theme, resolved (§5.1). */
export function storedTheme(): ThemeId {
  return resolveTheme(readStored(THEME_KEY));
}

/** Sets `<html data-app-theme>` and both theme-color metas to `id`'s light and dark paper. */
export function applyTheme(id: ThemeId, doc: Document = document): void {
  const theme = THEMES.find((t) => t.id === id) ?? THEMES.find((t) => t.id === DEFAULT_THEME);
  if (!theme) return;
  doc.documentElement.dataset.appTheme = theme.id;
  for (const meta of doc.querySelectorAll<HTMLMetaElement>('meta[name="theme-color"]')) {
    const dark = meta.media.includes('dark');
    meta.content = dark ? theme.dark.paper : theme.light.paper;
  }
}

// The in-memory snapshot: the choice holds for the session even when the storage write fails
// (private mode, disabled storage), and a same-tab clear (no `storage` event) resets it.
let current: ThemeId | null = null;
const listeners = new Set<() => void>();

function snapshot(): ThemeId {
  current ??= storedTheme();
  return current;
}

function publish(id: ThemeId): void {
  current = id;
  applyTheme(id);
  for (const listener of listeners) listener();
}

function onStorage(e: StorageEvent): void {
  // `key === null`: another tab cleared localStorage.
  if (e.key === THEME_KEY || e.key === null) publish(storedTheme());
}

/** Applies the stored theme and follows other tabs' changes. Call before rendering. */
export function initTheme(): void {
  current = storedTheme();
  applyTheme(current);
  // The same function twice is one listener, so a second call adds nothing.
  window.addEventListener('storage', onStorage);
}

/** Persists (never throws), applies and notifies subscribers. */
export function setTheme(id: ThemeId): void {
  writeStored(THEME_KEY, id);
  publish(id);
}

/** Back to the default on the page and in memory ("Clear local data" removes the key itself). */
export function resetTheme(): void {
  publish(DEFAULT_THEME);
}

function subscribe(listener: () => void): () => void {
  listeners.add(listener);
  return () => listeners.delete(listener);
}

/** The current theme and its setter. */
export function useTheme(): [ThemeId, (id: ThemeId) => void] {
  const id = useSyncExternalStore(subscribe, snapshot);
  return [id, setTheme];
}

/** Tests only: forget the in-memory snapshot, the subscribers and the `storage` listener. */
export function resetThemeStateForTests(): void {
  current = null;
  listeners.clear();
  window.removeEventListener('storage', onStorage);
}
