import { useId, type CSSProperties } from 'react';

import { useMediaQuery } from '../../lib/hooks';
import { useTheme } from '../../lib/theme';
import { THEME_TOKENS, THEMES, type ThemeInfo } from '../../lib/themes.gen';
import { cn } from '../ui/cn';
import { Icon } from '../ui/Icon';

/** A theme's tokens as inline `--color-*` variables, so the utilities inside draw in it. */
function themeVars(theme: ThemeInfo, dark: boolean): CSSProperties {
  const tokens = dark ? theme.dark : theme.light;
  return Object.fromEntries(THEME_TOKENS.map((t) => [`--color-${t}`, tokens[t]]));
}

/**
 * Settings ▸ Appearance ▸ Theme (docs/specs/themes.md §6.2): one native radio per theme, each a
 * card with a small mock drawn in that theme for the current colour scheme. A change applies at
 * once (no Save) and is stored on this device only.
 */
export function ThemePicker() {
  const [current, setTheme] = useTheme();
  const dark = useMediaQuery('(prefers-color-scheme: dark)');
  const id = useId();
  return (
    <fieldset>
      <legend className="sr-only">Theme</legend>
      <div className="grid grid-cols-1 gap-3 min-[360px]:grid-cols-2 sm:grid-cols-3">
        {THEMES.map((theme) => {
          const checked = theme.id === current;
          const blurbId = `${id}-${theme.id}-blurb`;
          return (
            <label key={theme.id} className="relative cursor-pointer">
              <input
                type="radio"
                name="app-theme"
                value={theme.id}
                checked={checked}
                onChange={() => setTheme(theme.id)}
                aria-label={theme.name}
                aria-describedby={blurbId}
                className="peer sr-only"
              />
              <span
                className={cn(
                  'flex min-h-14 flex-col gap-2 rounded-card border border-line bg-surface p-2 transition-colors',
                  // Focus: an opaque ink ring (≥ 7:1 on surface in every theme), apart from the selected outline.
                  'peer-focus-visible:ring-3 peer-focus-visible:ring-ink peer-focus-visible:ring-offset-2 peer-focus-visible:ring-offset-surface hover:border-line-strong',
                  checked && 'border-accent-strong outline-2 outline-accent-strong',
                )}
              >
                <ThemeMock theme={theme} dark={dark} />
                <span className="flex items-center justify-between gap-2 px-1">
                  <span className="font-semibold text-ink">{theme.name}</span>
                  {checked && (
                    <Icon
                      name="check"
                      strokeWidth={3}
                      className="size-5 shrink-0 text-accent-strong"
                    />
                  )}
                </span>
                <span id={blurbId} className="px-1 text-xs text-muted">
                  {theme.blurb}
                </span>
              </span>
            </label>
          );
        })}
      </div>
    </fieldset>
  );
}

/** Paper, a surface tile with an ink title and a muted line, and an accent "Start" pill. */
function ThemeMock({ theme, dark }: { theme: ThemeInfo; dark: boolean }) {
  return (
    <span
      aria-hidden="true"
      data-testid={`theme-mock-${theme.id}`}
      style={themeVars(theme, dark)}
      className="flex flex-col gap-1.5 rounded-xl bg-paper p-2"
    >
      <span className="flex items-center gap-2 rounded-lg border border-line bg-surface p-2">
        <span className="flex min-w-0 flex-1 flex-col gap-1">
          <span className="h-2 w-3/4 rounded-full bg-ink" />
          <span className="h-1.5 w-1/2 rounded-full bg-muted" />
        </span>
        <span className="rounded-full bg-accent px-2 py-0.5 text-[0.625rem] font-semibold text-on-accent">
          Start
        </span>
      </span>
    </span>
  );
}
