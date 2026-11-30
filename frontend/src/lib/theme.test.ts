import { act, renderHook } from '@testing-library/react';
import { afterEach, beforeEach, describe, expect, it, vi } from 'vitest';

import { clearStored } from './storage';
import {
  applyTheme,
  initTheme,
  resetTheme,
  resetThemeStateForTests,
  resolveTheme,
  setTheme,
  storedTheme,
  THEME_KEY,
  useTheme,
} from './theme';
import { DEFAULT_THEME, THEMES } from './themes.gen';

const pine = THEMES.find((t) => t.id === 'pine');
const signal = THEMES.find((t) => t.id === 'signal');
if (!pine || !signal) throw new Error('pine and signal are shipped themes');
const cobalt = THEMES.find((t) => t.id === DEFAULT_THEME);
if (!cobalt) throw new Error('no default theme');

function metas(): { light: HTMLMetaElement; dark: HTMLMetaElement } {
  const make = (media: string) => {
    const m = document.createElement('meta');
    m.name = 'theme-color';
    m.media = media;
    m.content = '#000000';
    document.head.append(m);
    return m;
  };
  return {
    light: make('(prefers-color-scheme: light)'),
    dark: make('(prefers-color-scheme: dark)'),
  };
}

function storageEvent(key: string | null, newValue: string | null): StorageEvent {
  return new StorageEvent('storage', { key, newValue });
}

beforeEach(() => {
  resetThemeStateForTests();
  delete document.documentElement.dataset.appTheme;
  document.head.querySelectorAll('meta[name="theme-color"]').forEach((m) => m.remove());
});

afterEach(() => {
  vi.restoreAllMocks();
  resetThemeStateForTests();
});

describe('resolveTheme and storedTheme', () => {
  it('keeps a shipped id, and falls back to the default for unset, unknown and malformed ids', () => {
    expect(resolveTheme('pine')).toBe('pine');
    for (const id of [null, undefined, '', 'ochre', 'PINE', 'pine\n']) {
      expect(resolveTheme(id)).toBe(DEFAULT_THEME);
    }
  });

  it('maps a retired id to its replacement, and ignores inherited property names', () => {
    expect(resolveTheme('lagoon-old', { 'lagoon-old': 'pine' })).toBe('pine');
    for (const id of ['constructor', '__proto__', 'toString', 'hasOwnProperty']) {
      expect(resolveTheme(id)).toBe(DEFAULT_THEME);
      expect(resolveTheme(id, { 'lagoon-old': 'pine' })).toBe(DEFAULT_THEME);
    }
    localStorage.setItem(THEME_KEY, 'constructor');
    expect(storedTheme()).toBe(DEFAULT_THEME);
  });

  it('reads the stored id', () => {
    expect(storedTheme()).toBe(DEFAULT_THEME);
    localStorage.setItem(THEME_KEY, 'signal');
    expect(storedTheme()).toBe('signal');
    localStorage.setItem(THEME_KEY, 'nope');
    expect(storedTheme()).toBe(DEFAULT_THEME);
  });

  it('uses the quickr. prefix, so "Clear local data" removes it', () => {
    expect(THEME_KEY).toBe('quickr.theme');
  });
});

describe('applyTheme', () => {
  it('sets <html data-app-theme> and both theme-color metas to the paper', () => {
    const m = metas();
    applyTheme('pine');
    expect(document.documentElement.dataset.appTheme).toBe('pine');
    expect(m.light.content).toBe(pine.light.paper);
    expect(m.dark.content).toBe(pine.dark.paper);
  });
});

describe('the store', () => {
  it('initTheme applies the stored theme', () => {
    const m = metas();
    localStorage.setItem(THEME_KEY, 'signal');
    initTheme();
    expect(document.documentElement.dataset.appTheme).toBe('signal');
    expect(m.light.content).toBe(signal.light.paper);
  });

  it('initTheme turns an unknown stored id (set by the boot script) into the default', () => {
    localStorage.setItem(THEME_KEY, 'retired-or-bogus');
    document.documentElement.dataset.appTheme = 'retired-or-bogus';
    initTheme();
    expect(document.documentElement.dataset.appTheme).toBe(DEFAULT_THEME);
  });

  it('setTheme persists, applies and re-renders useTheme', () => {
    const { result } = renderHook(() => useTheme());
    expect(result.current[0]).toBe(DEFAULT_THEME);
    act(() => result.current[1]('pine'));
    expect(result.current[0]).toBe('pine');
    expect(localStorage.getItem(THEME_KEY)).toBe('pine');
    expect(document.documentElement.dataset.appTheme).toBe('pine');
  });

  it('keeps the choice in memory when the storage write fails', () => {
    vi.spyOn(Storage.prototype, 'setItem').mockImplementation(() => {
      throw new DOMException('quota', 'QuotaExceededError');
    });
    const { result } = renderHook(() => useTheme());
    act(() => setTheme('signal'));
    expect(result.current[0]).toBe('signal');
    expect(document.documentElement.dataset.appTheme).toBe('signal');
  });

  it('follows another tab: a changed key, and a cleared storage', () => {
    initTheme();
    const { result } = renderHook(() => useTheme());
    localStorage.setItem(THEME_KEY, 'pine');
    act(() => {
      window.dispatchEvent(storageEvent(THEME_KEY, 'pine'));
    });
    expect(result.current[0]).toBe('pine');
    expect(document.documentElement.dataset.appTheme).toBe('pine');

    localStorage.removeItem(THEME_KEY);
    act(() => {
      window.dispatchEvent(storageEvent(THEME_KEY, null));
    });
    expect(result.current[0]).toBe(DEFAULT_THEME);

    localStorage.setItem(THEME_KEY, 'signal');
    act(() => {
      window.dispatchEvent(storageEvent('quickr.other', 'x'));
    });
    expect(result.current[0]).toBe(DEFAULT_THEME); // another key: ignored

    localStorage.clear();
    act(() => setTheme('pine'));
    localStorage.clear();
    act(() => {
      window.dispatchEvent(storageEvent(null, null)); // another tab's localStorage.clear()
    });
    expect(result.current[0]).toBe(DEFAULT_THEME);
  });

  it('resetTheme (after clearStored, same tab: no storage event) goes back to the default', () => {
    const m = metas();
    const { result } = renderHook(() => useTheme());
    act(() => setTheme('pine'));
    clearStored();
    expect(localStorage.getItem(THEME_KEY)).toBeNull();
    act(() => resetTheme());
    expect(result.current[0]).toBe(DEFAULT_THEME);
    expect(document.documentElement.dataset.appTheme).toBe(DEFAULT_THEME);
    expect(m.light.content).toBe(cobalt.light.paper);
  });

  it('every shipped theme round-trips through setTheme', () => {
    for (const theme of THEMES) {
      act(() => setTheme(theme.id));
      expect(storedTheme()).toBe(theme.id);
    }
  });
});
