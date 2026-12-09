import { Button, Panel } from '../../components/ui';
import type { AdminTeamRow } from '../../lib/types';

interface AdminPrintCodesProps {
  teams: AdminTeamRow[];
}

export function AdminPrintCodes({ teams }: AdminPrintCodesProps) {
  const active = teams.filter((t) => t.status === 'active' && !t.is_test);

  return (
    <div className="space-y-4">
      <div className="no-print">
        <Panel
          label="PRINT TEAM CODES"
          rightSlot={
            <Button type="button" onClick={() => window.print()}>
              PRINT CARDS
            </Button>
          }
        >
          <p className="font-mono-tech text-xs text-[var(--text-muted)]">
            A4 cut-friendly cards ({active.length} active teams). Prints in high-contrast black on
            white.
          </p>
        </Panel>
      </div>

      <div className="grid grid-cols-2 sm:grid-cols-3 gap-3 print:grid-cols-3 print:gap-2">
        {active.map((t) => (
          <div
            key={t.id}
            className="border-2 border-dashed border-[var(--border-hairline)] print:border-black p-4 bg-[var(--bg-panel)] print:bg-white print:text-black break-inside-avoid flex flex-col justify-between min-h-[120px]"
          >
            <div>
              <p className="font-mono-tech text-[10px] font-bold uppercase tracking-wider text-[var(--text-muted)] print:text-black">
                THE INSTINCT // ROUND 1
              </p>
              <p className="font-bold text-sm mt-1 truncate">{t.team_name}</p>
            </div>
            <div className="mt-3 border-t border-[var(--border-hairline)] print:border-black pt-2 text-center">
              <span className="font-mono-tech text-2xl font-bold tracking-[0.25em] text-[var(--accent-amber)] print:text-black">
                {t.team_code}
              </span>
            </div>
          </div>
        ))}
      </div>
    </div>
  );
}
