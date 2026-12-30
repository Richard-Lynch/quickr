import { QueryClient } from '@tanstack/react-query';
import { act, renderHook } from '@testing-library/react';
import { afterEach, beforeEach, describe, expect, it, vi } from 'vitest';

import { clearLocalData } from './localData';
import { resetThemeStateForTests, setTheme, THEME_KEY, useTheme } from './theme';
import { DEFAULT_THEME } from './themes.gen';

// The stores clearLocalData empties besides localStorage: stubbed, as they need IndexedDB.
vi.mock('./outbox/client', () => ({ outbox: { clear: vi.fn(() => Promise.resolve()) } }));
vi.mock('../api/persist', () => ({ clearPersistedCache: vi.fn(() => Promise.resolve()) }));
vi.mock('./badge', () => ({ clearAppBadge: vi.fn(() => Promise.resolve()) }));

beforeEach(() => resetThemeStateForTests());
afterEach(() => resetThemeStateForTests());

describe('clearLocalData', () => {
  it('removes the stored theme and puts the page back on the default (no storage event here)', async () => {
    const { result } = renderHook(() => useTheme());
    act(() => setTheme('pine'));
    expect(document.documentElement.dataset.appTheme).toBe('pine');
    await act(() => clearLocalData(new QueryClient()));
    expect(localStorage.getItem(THEME_KEY)).toBeNull();
    expect(result.current[0]).toBe(DEFAULT_THEME);
    expect(document.documentElement.dataset.appTheme).toBe(DEFAULT_THEME);
  });
});
