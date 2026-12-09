import type { ReactNode } from 'react';

type BadgeTone = 'amber' | 'red' | 'green' | 'neutral';

interface BadgeProps {
  tone?: BadgeTone;
  children: ReactNode;
  className?: string;
}

const TONE_CLASSES: Record<BadgeTone, string> = {
  amber: 'border-[var(--accent-amber)] text-[var(--accent-amber)] bg-[var(--accent-amber)]/10',
  red: 'border-[var(--accent-red)] text-[var(--accent-red)] bg-[var(--accent-red)]/10',
  green: 'border-[var(--accent-green)] text-[var(--accent-green)] bg-[var(--accent-green)]/10',
  neutral: 'border-[var(--border-hairline)] text-[var(--text-muted)] bg-[var(--bg-elevated)]',
};

export function Badge({ tone = 'neutral', children, className = '' }: BadgeProps) {
  return (
    <span
      className={`inline-flex items-center px-2 py-0.5 border font-mono-tech text-[11px] font-bold uppercase tracking-wider ${TONE_CLASSES[tone]} ${className}`}
    >
      {children}
    </span>
  );
}
