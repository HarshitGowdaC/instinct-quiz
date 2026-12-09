import type { AdminTeamRow } from '../../lib/types';

interface AdminPrintCodesProps {
  teams: AdminTeamRow[];
}

export function AdminPrintCodes({ teams }: AdminPrintCodesProps) {
  const active = teams.filter((t) => t.status === 'active' && !t.is_test);

  return (
    <div className="space-y-4">
      <div className="no-print flex items-center justify-between border-4 border-black bg-white p-4">
        <div>
          <p className="font-display text-2xl uppercase">PRINT TEAM CODES</p>
          <p className="text-xs">A4 cut-friendly cards ({active.length} active teams)</p>
        </div>
        <button
          type="button"
          onClick={() => window.print()}
          className="px-5 py-2.5 bg-black text-white text-xs font-bold uppercase"
        >
          PRINT CARDS
        </button>
      </div>

      <div className="grid grid-cols-2 sm:grid-cols-3 gap-3 print:grid-cols-3 print:gap-2">
        {active.map((t) => (
          <div
            key={t.id}
            className="border-2 border-dashed border-black p-4 bg-white break-inside-avoid flex flex-col justify-between min-h-[120px]"
          >
            <div>
              <p className="text-[10px] font-bold uppercase tracking-wider">
                THE INSTINCT // ROUND 1
              </p>
              <p className="font-bold text-sm mt-1 truncate">{t.team_name}</p>
            </div>
            <div className="mt-3 border-t-2 border-black pt-2 text-center">
              <span className="font-mono text-2xl font-bold tracking-[0.25em]">
                {t.team_code}
              </span>
            </div>
          </div>
        ))}
      </div>
    </div>
  );
}
