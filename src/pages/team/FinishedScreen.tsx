import { Badge, Panel, Stat } from '../../components/ui';

interface FinishedScreenProps {
  finalRevealed: boolean;
  teamName: string;
  finalRank: number | null;
  eliminated: boolean;
  points: number | null;
}

export function FinishedScreen({
  finalRevealed,
  teamName,
  finalRank,
  eliminated,
  points,
}: FinishedScreenProps) {
  if (!finalRevealed) {
    return (
      <Panel label="PROTOCOL COMPLETE">
        <div className="py-6 text-center space-y-4">
          <Badge tone="amber">VERIFYING RESULTS</Badge>
          <h1 className="font-display text-3xl sm:text-4xl uppercase text-[var(--text-primary)]">
            Quiz complete. Results are being verified. Please wait.
          </h1>
          <p className="font-mono-tech text-xs text-[var(--text-muted)] uppercase">
            UNIT: {teamName}
            {points !== null ? ` · SCORE: ${points} PTS` : ''}
          </p>
        </div>
      </Panel>
    );
  }

  return (
    <div
      className={`border p-6 space-y-5 ${
        eliminated
          ? 'border-[var(--accent-red)] bg-[var(--accent-red)]/12 text-[var(--text-primary)]'
          : 'border-[var(--accent-green)] bg-[var(--accent-green)]/12 text-[var(--text-primary)]'
      }`}
    >
      <div className="flex items-center justify-between border-b border-current/25 pb-3">
        <Badge tone={eliminated ? 'red' : 'green'}>
          {eliminated ? 'ELIMINATED' : 'SAFE // ADVANCE'}
        </Badge>
        <span className="font-mono-tech text-xs font-bold uppercase">{teamName}</span>
      </div>

      <h1
        className={`font-display text-4xl sm:text-5xl uppercase leading-tight ${
          eliminated ? 'text-[var(--accent-red)]' : 'text-[var(--accent-green)]'
        }`}
      >
        {eliminated
          ? 'Your mission ends here. Thank you for playing.'
          : 'YOU HAVE REACHED THE SAFE POINT. Proceed to Round 2.'}
      </h1>

      <div className="grid grid-cols-2 gap-4 border-t border-current/25 pt-4">
        <Stat label="FINAL RANK" value={`#${finalRank ?? '-'}`} />
        <Stat label="TOTAL POINTS" value={points ?? 0} accent={eliminated ? 'red' : 'green'} />
      </div>
    </div>
  );
}
