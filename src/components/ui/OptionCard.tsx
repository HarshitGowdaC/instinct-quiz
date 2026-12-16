import type { OptionLetter } from '../../lib/types';

interface OptionCardProps {
  letter: OptionLetter;
  text: string;
  selected: boolean;
  locked: boolean;
  correct?: boolean;
  dimmed: boolean;
  disabled: boolean;
  onSelect: () => void;
}

export function OptionCard({
  letter,
  text,
  selected,
  locked,
  correct,
  dimmed,
  disabled,
  onSelect,
}: OptionCardProps) {
  let containerStyle =
    'border-[var(--border-hairline)] bg-[var(--bg-panel)] text-[var(--text-primary)] hover:border-[var(--text-muted)]';
  let badgeStyle =
    'border-[var(--border-hairline)] bg-[var(--bg-console)] text-[var(--text-primary)]';

  if (locked) {
    containerStyle =
      'border-[var(--accent-green)] bg-[var(--accent-green)]/12 text-[var(--text-primary)]';
    badgeStyle =
      'border-[var(--accent-green)] bg-[var(--accent-green)] text-[var(--bg-console)]';
  } else if (correct) {
    containerStyle =
      'border-[var(--accent-green)] bg-[var(--accent-green)]/12 text-[var(--text-primary)]';
    badgeStyle =
      'border-[var(--accent-green)] bg-[var(--accent-green)] text-[var(--bg-console)]';
  } else if (selected) {
    containerStyle =
      'border-[var(--accent-amber)] bg-[var(--accent-amber)]/10 text-[var(--text-primary)] shadow-[0_0_0_1px_rgba(255,176,0,0.45)]';
    badgeStyle =
      'border-[var(--accent-amber)] bg-[var(--accent-amber)] text-[var(--bg-console)]';
  }

  return (
    <button
      type="button"
      disabled={disabled}
      aria-pressed={selected || locked}
      onClick={onSelect}
      onContextMenu={(e) => e.preventDefault()}
      className={`flex min-h-[56px] w-full items-center gap-3 rounded-lg border p-3 text-left transition-colors duration-150 focus-visible:outline-2 focus-visible:outline-offset-2 focus-visible:outline-[var(--accent-amber)] ${containerStyle} ${
        dimmed ? 'opacity-45' : ''
      } ${disabled ? 'cursor-default' : 'cursor-pointer active:translate-y-px'}`}
    >
      <span
        className={`flex size-8 shrink-0 items-center justify-center rounded-md border font-mono-tech text-sm font-bold ${badgeStyle}`}
      >
        {locked ? '✓' : letter}
      </span>
      <span className="flex-1 font-sans-body text-[16px] leading-snug font-medium">
        {text}
      </span>
      {locked && (
        <span className="shrink-0 font-mono-tech text-[10px] font-bold uppercase tracking-wider px-2 py-0.5 border border-[var(--accent-green)] text-[var(--accent-green)]">
          LOCKED
        </span>
      )}
    </button>
  );
}
