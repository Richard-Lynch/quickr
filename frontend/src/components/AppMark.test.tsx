import { render } from '@testing-library/react';
import { describe, expect, it } from 'vitest';

import { APP_MARK_GLYPH } from '../lib/appMark.gen';
import { AppMark } from './AppShell';

describe('AppMark', () => {
  it("draws the default icon's glyph in currentColor on the theme's accent", () => {
    const { container } = render(<AppMark className="size-7" />);
    const svg = container.querySelector('svg');
    expect(svg).toHaveAttribute('aria-hidden', 'true');
    expect(container.querySelector('rect')).toHaveClass('fill-accent');
    const glyph = container.querySelector('g.text-on-accent');
    expect(glyph?.querySelectorAll('path, circle, rect').length).toBeGreaterThan(0);
    // Generated from shared/icons: no placeholders left, no font-dependent text, no fixed colour.
    expect(APP_MARK_GLYPH).not.toMatch(/\{\{|<text|#[0-9a-f]{3,6}/i);
    expect(APP_MARK_GLYPH).toContain('currentColor');
  });
});
