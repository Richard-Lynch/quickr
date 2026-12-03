/** What the feedback pages share (feedback.md §11): status and kind labels, the status badge. */
import type { FeedbackOut } from '../../client';
import { Badge, type Tone } from '../../components/ui/Card';

export type FeedbackStatus = FeedbackOut['status'];
export type FeedbackKind = FeedbackOut['kind'];

export const STATUS_LABELS: Record<FeedbackStatus, string> = {
  new: 'New',
  triaged: 'Triaged',
  done: 'Done',
  wontfix: 'Won’t fix',
};

const STATUS_TONES: Record<FeedbackStatus, Tone> = {
  new: 'accent',
  triaged: 'info',
  done: 'ok',
  wontfix: 'neutral',
};

export const STATUSES = Object.keys(STATUS_LABELS) as FeedbackStatus[];

export const isStatus = (v: string | null): v is FeedbackStatus =>
  v !== null && Object.hasOwn(STATUS_LABELS, v);

export const isKind = (v: string | null): v is FeedbackKind => v === 'screenshot' || v === 'crash';

export function StatusBadge({ status }: { status: FeedbackStatus }) {
  return (
    <Badge tone={STATUS_TONES[status]} className="shrink-0">
      {STATUS_LABELS[status]}
    </Badge>
  );
}

/** "1.4.2 (20261201.092155)", either half alone, or null when the build isn't known. */
export function buildLabel(build: FeedbackOut['build']): string | null {
  if (!build) return null;
  const { app_version: version, build_number: number } = build;
  if (version && number) return `${version} (${number})`;
  return version ?? number;
}

/** Why a screenshot isn't available, in words. */
export const SCREENSHOT_ERRORS: Record<NonNullable<FeedbackScreenshotError>, string> = {
  too_large: 'The image was larger than the size limit.',
  unsupported_type: 'The image wasn’t a supported type.',
  download_failed: 'The image couldn’t be downloaded from App Store Connect.',
};

type FeedbackScreenshotError = NonNullable<FeedbackOut['screenshots']>[number]['error'];

/** Names for the sources we know; any other source shows its id, words split and capitalised. */
const SOURCE_LABELS: Record<string, string> = { testflight: 'TestFlight' };

export function sourceLabel(source: string): string {
  const known = Object.hasOwn(SOURCE_LABELS, source) ? SOURCE_LABELS[source] : undefined;
  if (known) return known;
  const words = source
    .split(/[_\s-]+/)
    .filter(Boolean)
    .join(' ');
  return words.charAt(0).toUpperCase() + words.slice(1);
}

/** Where the feedback came from (feedback.md: `source` is one of the basics). */
export function SourceChip({ source }: { source: string }) {
  return (
    <span data-testid="feedback-source" className="inline-flex shrink-0">
      <Badge>{sourceLabel(source)}</Badge>
    </span>
  );
}
