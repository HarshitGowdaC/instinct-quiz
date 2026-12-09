interface FinishedScreenProps {
  finalRevealed: boolean;
  teamName: string;
  finalRank: number | null;
  eliminated: boolean;
  points: number;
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
      <div className="border-4 border-black bg-white p-6 text-center space-y-4">
        <p className="text-xs font-bold uppercase tracking-widest">PROTOCOL COMPLETE</p>
        <h1 className="font-display text-3xl sm:text-4xl uppercase">
          Quiz complete. Results are being verified. Please wait.
        </h1>
        <p className="text-xs font-bold">
          TEAM: {teamName} · CURRENT SCORE: {points} PTS
        </p>
      </div>
    );
  }

  return (
    <div
      className={`border-4 border-black p-6 space-y-5 ${
        eliminated ? 'bg-white text-black' : 'bg-black text-white'
      }`}
    >
      <div className="border-b-2 border-current pb-3 flex items-center justify-between">
        <span className="text-xs font-bold uppercase tracking-widest">FINAL DISPOSITION</span>
        <span className="text-xs font-bold uppercase">{teamName}</span>
      </div>

      <h1 className="font-display text-3xl sm:text-4xl uppercase leading-tight">
        {eliminated
          ? 'Your mission ends here. Thank you for playing.'
          : 'YOU HAVE REACHED THE SAFE POINT. Proceed to Round 2.'}
      </h1>

      <div className="grid grid-cols-2 gap-3 border-t-2 border-current pt-4">
        <div>
          <p className="text-[11px] font-bold uppercase opacity-80">FINAL RANK</p>
          <p className="font-display text-4xl">#{finalRank ?? '-'}</p>
        </div>
        <div>
          <p className="text-[11px] font-bold uppercase opacity-80">TOTAL POINTS</p>
          <p className="font-display text-4xl">{points}</p>
        </div>
      </div>
    </div>
  );
}
