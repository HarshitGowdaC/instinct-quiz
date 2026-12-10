import type { ReactNode } from 'react';

interface EmergencyShellProps {
  children: ReactNode;
  rightBadge?: ReactNode;
  reconnecting?: boolean;
  wide?: boolean;
}

export function WarningIcon({ className = 'w-5 h-5' }: { className?: string }) {
  return (
    <svg
      viewBox="0 0 24 24"
      fill="none"
      stroke="currentColor"
      strokeWidth={2.2}
      className={className}
      aria-hidden="true"
    >
      <path d="M12 3L2 21h20L12 3z" strokeLinejoin="miter" />
      <line x1="12" y1="9" x2="12" y2="14" />
      <rect x="11" y="17" width="2" height="2" fill="currentColor" stroke="none" />
    </svg>
  );
}

export function EmergencyShell({
  children,
  rightBadge,
  reconnecting = false,
  wide = false,
}: EmergencyShellProps) {
  return (
    <div className="min-h-dvh flex flex-col bg-[var(--bg-console)] text-[var(--text-primary)] console-scanline">
      <header className="no-print bg-[var(--bg-panel)] border-b border-[var(--border-hairline)] px-3 sm:px-5 py-2.5 flex items-center justify-between gap-2">
        <div className="flex items-center gap-2 min-w-0">
          <WarningIcon className="w-4 h-4 shrink-0 text-[var(--accent-amber)]" />
          <span className="font-mono-tech text-[11px] font-bold tracking-wider uppercase truncate text-[var(--text-primary)]">
            EMERGENCY OPS // SURVIVAL PROTOCOL
          </span>
        </div>
        {rightBadge && <div className="shrink-0">{rightBadge}</div>}
      </header>
      <div aria-hidden="true" className="no-print w-full h-1.5 hazard-stripe-sm opacity-80" />

      {reconnecting && (
        <div
          role="status"
          className="no-print bg-[var(--accent-amber)] text-[var(--bg-console)] font-mono-tech text-xs font-bold text-center py-1.5 px-3 tracking-wider uppercase"
        >
          Reconnecting... Keep this screen open
        </div>
      )}

      <main
        className={`flex-1 w-full mx-auto px-3 sm:px-5 py-4 ${
          wide ? 'max-w-7xl' : 'max-w-xl'
        }`}
      >
        {children}
      </main>

      <footer className="no-print border-t border-[var(--border-hairline)] px-3 sm:px-5 py-2.5 font-mono-tech text-[11px] tracking-wider flex flex-wrap items-center justify-between gap-2 bg-[var(--bg-panel)] text-[var(--text-muted)]">
        <span>THE INSTINCT // ROUND 1</span>
        <span>AWS SBG CLUB, DBIT</span>
      </footer>
    </div>
  );
}
