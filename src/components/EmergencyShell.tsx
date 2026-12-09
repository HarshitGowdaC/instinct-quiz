import type { ReactNode } from 'react';
import { HazardBar } from './HazardBar';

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
      strokeWidth={2.5}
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
    <div className="min-h-dvh flex flex-col bg-white text-black">
      <header className="bg-black text-white px-3 py-2 flex items-center justify-between gap-2 border-b-2 border-black">
        <div className="flex items-center gap-2 min-w-0">
          <WarningIcon className="w-4 h-4 shrink-0" />
          <span className="text-[11px] sm:text-xs font-bold tracking-wider truncate">
            EMERGENCY ALERT // SURVIVAL PROTOCOL ACTIVE
          </span>
        </div>
        {rightBadge && <div className="shrink-0">{rightBadge}</div>}
      </header>
      <HazardBar compact />

      {reconnecting && (
        <div
          role="status"
          className="bg-black text-white text-xs font-bold text-center py-1.5 px-3 border-b-2 border-black tracking-wider"
        >
          RECONNECTING TO SERVER... DO NOT CLOSE THIS TAB
        </div>
      )}

      <main
        className={`flex-1 w-full mx-auto px-3 sm:px-5 py-4 ${
          wide ? 'max-w-6xl' : 'max-w-xl'
        }`}
      >
        {children}
      </main>

      <footer className="border-t-2 border-black px-3 py-2.5 text-[11px] font-bold tracking-wider flex flex-wrap items-center justify-between gap-2 bg-white">
        <span>THE INSTINCT // ROUND 1</span>
        <span>AWS SBG CLUB, DBIT</span>
      </footer>
    </div>
  );
}
