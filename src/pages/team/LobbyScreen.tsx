interface LobbyScreenProps {
  teamName: string;
  teamsJoined: number;
  connected: boolean;
}

export function LobbyScreen({ teamName, teamsJoined, connected }: LobbyScreenProps) {
  return (
    <div className="border-4 border-black bg-white p-5 sm:p-6 space-y-5">
      <div className="flex items-center justify-between gap-2 border-b-2 border-black pb-3">
        <span className="text-xs font-bold uppercase tracking-wider">STAND BY</span>
        <span className="flex items-center gap-1.5 text-xs font-bold uppercase">
          <span
            className={`inline-block w-2.5 h-2.5 rounded-full border border-black ${
              connected ? 'bg-emerald-500' : 'bg-amber-500'
            }`}
          />
          {connected ? 'CONNECTED' : 'RECONNECTING...'}
        </span>
      </div>

      <div>
        <p className="text-xs font-bold uppercase tracking-wider mb-1">REGISTERED TEAM</p>
        <h1 className="font-display text-3xl sm:text-4xl uppercase break-words">{teamName}</h1>
      </div>

      <div className="border-2 border-black p-4 bg-neutral-100">
        <p className="text-sm font-bold uppercase tracking-wide">
          Waiting for the host to begin
        </p>
        <p className="text-xs mt-1">
          Keep this screen open. Questions will appear automatically.
        </p>
      </div>

      <div className="flex items-center justify-between border-t-2 border-black pt-3 text-xs font-bold uppercase">
        <span>TEAMS JOINED</span>
        <span className="font-display text-2xl">{teamsJoined}</span>
      </div>
    </div>
  );
}
