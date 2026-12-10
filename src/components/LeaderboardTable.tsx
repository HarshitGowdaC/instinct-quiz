import { formatMs } from '../lib/time';
import type { LeaderboardEntry } from '../lib/types';
import { Badge, Panel } from './ui';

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
    <Panel
      label="STANDINGS"
      rightSlot={
        <span className="font-mono-tech text-[11px] text-[var(--text-muted)]">PTS / TIME</span>
      }
    >
      {rows.length === 0 ? (
        <p className="py-4 text-center font-mono-tech text-xs text-[var(--text-muted)]">
          NO SCORES RECORDED YET.
        </p>
      ) : (
        <div className="divide-y divide-[var(--border-hairline)] -m-4">
          {rows.map((row) => {
            const isMine = myTeamId && row.team_id === myTeamId;
            return (
              <div
                key={row.team_id || `${row.rank}-${row.team_name}`}
                className={`px-4 py-2.5 flex items-center justify-between gap-2 text-sm ${
                  isMine
                    ? 'bg-[var(--accent-amber)]/15 border-l-2 border-l-[var(--accent-amber)] text-[var(--text-primary)] font-bold'
                    : 'text-[var(--text-primary)]'
                }`}
              >
                <div className="flex items-center gap-2.5 min-w-0">
                  <span className="w-7 shrink-0 font-mono-tech text-xs font-bold tabular-nums text-[var(--accent-amber)]">
                    #{row.rank}
                  </span>
                  <span
                    className={`truncate ${
                      showElimination && row.eliminated
                        ? 'line-through text-[var(--text-muted)]'
                        : ''
                    }`}
                  >
                    {row.team_name}
                    {isMine ? ' (YOU)' : ''}
                  </span>
                  {row.is_tied && <Badge tone="amber">TIE</Badge>}
                  {showElimination &&
                    row.eliminated !== null &&
                    row.eliminated !== undefined && (
                      <Badge tone={row.eliminated ? 'red' : 'green'}>
                        {row.eliminated ? 'ELIMINATED' : 'SAFE'}
                      </Badge>
                    )}
                </div>
                <div className="shrink-0 font-mono-tech tabular-nums font-bold text-xs">
                  {row.points} pts · {formatMs(row.total_ms)}
                </div>
              </div>
            );
          })}

          {myRow && !myInTop && (
            <div className="px-4 py-2.5 flex items-center justify-between gap-2 text-sm bg-[var(--accent-amber)]/15 border-t-2 border-t-[var(--accent-amber)] font-bold">
              <div className="flex items-center gap-2.5 min-w-0">
                <span className="w-7 shrink-0 font-mono-tech text-xs tabular-nums text-[var(--accent-amber)]">
                  #{myRow.rank}
                </span>
                <span
                  className={`truncate ${
                    showElimination && myRow.eliminated ? 'line-through text-[var(--text-muted)]' : ''
                  }`}
                >
                  {myRow.team_name} (YOU)
                </span>
                {myRow.is_tied && <Badge tone="amber">TIE</Badge>}
                {showElimination &&
                  myRow.eliminated !== null &&
                  myRow.eliminated !== undefined && (
                    <Badge tone={myRow.eliminated ? 'red' : 'green'}>
                      {myRow.eliminated ? 'ELIMINATED' : 'SAFE'}
                    </Badge>
                  )}
              </div>
              <div className="shrink-0 font-mono-tech tabular-nums text-xs">
                {myRow.points} pts · {formatMs(myRow.total_ms)}
              </div>
            </div>
          )}
        </div>
      )}
    </Panel>
  );
}
