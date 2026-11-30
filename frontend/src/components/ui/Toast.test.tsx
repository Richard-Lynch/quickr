import { act, render, screen } from '@testing-library/react';
import userEvent from '@testing-library/user-event';
import { afterEach, describe, expect, it, vi } from 'vitest';

import { ToastProvider, useToast, type ToastInput } from './Toast';

function Show({ input }: { input: ToastInput }) {
  const { toast } = useToast();
  return (
    <button type="button" onClick={() => toast(input)}>
      show
    </button>
  );
}

afterEach(() => {
  vi.useRealTimers();
});

describe('Toast secondary action', () => {
  it('puts both actions on a row, the secondary first; each runs once and dismisses', async () => {
    const adjust = vi.fn();
    const resume = vi.fn();
    const user = userEvent.setup();
    render(
      <ToastProvider>
        <Show
          input={{
            title: 'Saved Morning: 13:00',
            action: { label: 'Resume', onClick: resume },
            secondary: { label: 'Adjust times', onClick: adjust },
          }}
        />
      </ToastProvider>,
    );
    await user.click(screen.getByRole('button', { name: 'show' }));
    const [first, second] = [
      screen.getByTestId('toast-secondary'),
      screen.getByTestId('toast-action'),
    ];
    expect(first).toHaveTextContent('Adjust times');
    expect(second).toHaveTextContent('Resume');
    expect(first.compareDocumentPosition(second) & Node.DOCUMENT_POSITION_FOLLOWING).toBeTruthy();
    await user.click(first);
    expect(adjust).toHaveBeenCalledOnce();
    expect(resume).not.toHaveBeenCalled();
    expect(screen.queryByRole('status')).toBeNull();
  });

  it('keeps an actionable toast for 6 s, a secondary-only one too', async () => {
    vi.useFakeTimers();
    render(
      <ToastProvider>
        <Show input={{ title: 'Saved', secondary: { label: 'Adjust times', onClick: vi.fn() } }} />
      </ToastProvider>,
    );
    act(() => screen.getByRole('button', { name: 'show' }).click());
    await act(() => vi.advanceTimersByTimeAsync(5900));
    expect(screen.getByRole('status')).toBeInTheDocument();
    await act(() => vi.advanceTimersByTimeAsync(200));
    expect(screen.queryByRole('status')).toBeNull();
  });
});
