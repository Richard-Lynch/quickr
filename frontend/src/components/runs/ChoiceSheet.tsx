/**
 * A short sheet of choices, one full-width button each (the run panel's boundary sheet,
 * lap-move.md §4.2, and the entry detail's "Move start" / "Move end" for a pause, §4.3).
 * Picking one closes nothing by itself: the caller opens what comes next.
 */
import { cn } from '../ui/cn';
import { Icon, type IconName } from '../ui/Icon';
import { Sheet } from '../ui/Sheet';

export interface Choice {
  id: string;
  testId: string;
  label: string;
  icon: IconName;
  danger?: boolean;
}

export function ChoiceSheet({
  open,
  title,
  description,
  choices,
  label,
  onPick,
  onClose,
}: {
  open: boolean;
  title: string;
  description?: string | undefined;
  choices: readonly Choice[];
  /** The list's accessible name. */
  label: string;
  onPick: (id: string) => void;
  onClose: () => void;
}) {
  return (
    <Sheet open={open} onClose={onClose} title={title} description={description}>
      <ul className="flex flex-col gap-2 pb-2" aria-label={label}>
        {choices.map((c) => (
          <li key={c.id}>
            <button
              type="button"
              className={cn(
                'flex min-h-14 w-full items-center gap-2 rounded-[1.75rem] px-5 py-3 text-left text-base font-semibold transition-colors active:scale-[0.98] disabled:pointer-events-none disabled:opacity-50 motion-reduce:active:scale-none',
                c.danger
                  ? 'text-danger hover:bg-danger-soft'
                  : 'border border-line-strong bg-surface text-ink hover:bg-sunken',
              )}
              data-testid={c.testId}
              onClick={() => onPick(c.id)}
            >
              <Icon name={c.icon} className="size-4.5 shrink-0" />
              <span className="break-words">{c.label}</span>
            </button>
          </li>
        ))}
      </ul>
    </Sheet>
  );
}
