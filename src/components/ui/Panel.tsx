import type { ReactNode } from 'react';

interface PanelProps {
  label?: string;
  rightSlot?: ReactNode;
  children: ReactNode;
  className?: string;
}

export function Panel({ label, rightSlot, children, className = '' }: PanelProps) {
  return (
    <section
      className={`rounded-xl border border-[var(--border-hairline)] bg-[var(--bg-panel)] text-[var(--text-primary)] ${className}`}
    >
      {(label || rightSlot) && (
        <div className="rounded-t-xl px-4 py-2 border-b border-[var(--border-hairline)] bg-[var(--bg-elevated)] flex items-center justify-between gap-2">
          {label ? (
            <span className="font-mono-tech text-[11px] font-bold uppercase tracking-widest text-[var(--text-muted)]">
              {label}
            </span>
          ) : (
            <span />
          )}
          {rightSlot && <div className="shrink-0">{rightSlot}</div>}
        </div>
      )}
      <div className="p-4">{children}</div>
    </section>
  );
}
