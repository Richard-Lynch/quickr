import { render, screen, within } from '@testing-library/react';
import userEvent from '@testing-library/user-event';
import { afterEach, beforeEach, describe, expect, it } from 'vitest';

import { resetThemeStateForTests, THEME_KEY } from '../../lib/theme';
import { DEFAULT_THEME, THEMES } from '../../lib/themes.gen';
import { ThemePicker } from './AppearanceSection';

beforeEach(() => resetThemeStateForTests());
afterEach(() => resetThemeStateForTests());

describe('ThemePicker', () => {
  it('is a group of radios named after the themes, in picker order, described by their blurbs', () => {
    render(<ThemePicker />);
    const group = screen.getByRole('group', { name: 'Theme' });
    const radios = within(group).getAllByRole('radio');
    expect(radios.map((r) => r.getAttribute('aria-label'))).toEqual(THEMES.map((t) => t.name));
    for (const theme of THEMES) {
      const radio = screen.getByRole('radio', { name: theme.name });
      expect(radio).toHaveAccessibleDescription(theme.blurb);
    }
  });

  it('checks the default when nothing is stored, and the stored theme otherwise', () => {
    const { unmount } = render(<ThemePicker />);
    const def = THEMES.find((t) => t.id === DEFAULT_THEME);
    if (!def) throw new Error('no default theme');
    expect(screen.getByRole('radio', { name: def.name })).toBeChecked();
    expect(
      screen.getAllByRole('radio').filter((r) => (r as HTMLInputElement).checked),
    ).toHaveLength(1);
    unmount();
    resetThemeStateForTests();
    localStorage.setItem(THEME_KEY, 'pine');
    render(<ThemePicker />);
    expect(screen.getByRole('radio', { name: 'Pine' })).toBeChecked();
  });

  it('applies and stores a click at once', async () => {
    const user = userEvent.setup();
    render(<ThemePicker />);
    await user.click(screen.getByRole('radio', { name: 'Crimson' }));
    expect(screen.getByRole('radio', { name: 'Crimson' })).toBeChecked();
    expect(localStorage.getItem(THEME_KEY)).toBe('crimson');
    expect(document.documentElement.dataset.appTheme).toBe('crimson');
  });

  it('moves with the arrow keys, like any radio group', async () => {
    const user = userEvent.setup();
    render(<ThemePicker />);
    const [first, second] = THEMES;
    screen.getByRole('radio', { name: first.name }).focus();
    await user.keyboard('{ArrowRight}');
    expect(screen.getByRole('radio', { name: second.name })).toBeChecked();
    expect(localStorage.getItem(THEME_KEY)).toBe(second.id);
  });

  it('draws each mock in its own theme (inline --color-* variables), hidden from assistive tech', () => {
    render(<ThemePicker />);
    for (const theme of THEMES) {
      const mock = screen.getByTestId(`theme-mock-${theme.id}`);
      expect(mock).toHaveAttribute('aria-hidden', 'true');
      expect(mock.style.getPropertyValue('--color-accent')).toBe(theme.light.accent);
      expect(mock.style.getPropertyValue('--color-paper')).toBe(theme.light.paper);
    }
  });
});
