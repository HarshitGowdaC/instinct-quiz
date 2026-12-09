import { formatMs } from '../lib/time';
import type { LeaderboardEntry } from '../lib/types';

interface LeaderboardTableProps {
  rows: LeaderboardEntry[];
  myTeamId?: string;
  myRow?: LeaderboardEntry | null;
  showElimination?: boolean;
}

export function LeaderboardTable({
  rows,
  myTeamId,
  myRow,
  showElimination = false,
}: LeaderboardTableProps) {
  const myInTop = myRow && rows.some((r) => r.team_id === myRow.team_id);

  return (
    <div className="border-2 border-black bg-white">
      <div className="bg-black text-white px-3 py-2 text-xs font-bold uppercase tracking-wider flex justify-between">
        <span>STANDINGS</span>
        <span>PTS / TIME</span>
      </div>
      {rows.length === 0 ? (
        <div className="p-4 text-xs font-bold text-center">NO SCORES RECORDED YET.</div>
      ) : (
        <div className="divide-y-2 divide-black">
          {rows.map((row) => {
            const isMine = myTeamId && row.team_id === myTeamId;
            return (
              <div
                key={`${row.rank}-${row.team_name}`}
                className={`px-3 py-2 flex items-center justify-between gap-2 text-sm ${
                  isMine ? 'bg-black text-white font-bold' : 'bg-white text-black'
                }`}
              >
                <div className="flex items-center gap-2 min-w-0">
                  <span className="w-7 shrink-0 font-bold tabular-nums">#{row.rank}</span>
                  <span
                    className={`truncate ${
                      showElimination && row.eliminated ? 'line-through opacity-70' : ''
                    }`}
                  >
                    {row.team_name}
                  </span>
                  {showElimination && row.eliminated !== null && row.eliminated !== undefined && (
                    <span
                      className={`text-[10px] px-1.5 py-0.5 border font-bold uppercase shrink-0 ${
                        row.eliminated
                          ? 'border-black bg-white text-black'
                          : 'border-black bg-black text-white'
                      }`}
                    >
                      {row.eliminated ? 'ELIMINATED' : 'ADVANCE'}
                    </span>
                  )}
                </div>
                <div className="shrink-0 tabular-nums font-bold text-xs sm:text-sm">
                  {row.points} pts · {formatMs(row.total_ms)}
                </div>
              </div>
            );
          })}

          {myRow && !myInTop && (
            <div className="px-3 py-2 flex items-center justify-between gap-2 text-sm bg-black text-white font-bold border-t-4 border-double border-white">
              <div className="flex items-center gap-2 min-w-0">
                <span className="w-7 shrink-0 tabular-nums">#{myRow.rank}</span>
                <span className="truncate">{myRow.team_name} (YOU)</span>
              </div>
              <div className="shrink-0 tabular-nums text-xs sm:text-sm">
                {myRow.points} pts · {formatMs(myRow.total_ms)}
              </div>
            </div>
          )}
        </div>
      )}
    </div>
  );
}
