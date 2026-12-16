import { Badge, Button, Stat } from '../../components/ui';

interface LobbyScreenProps {
  teamName: string;
  members?: string | null;
  teamsJoined: number;
  connected: boolean;
  onOpenRules: () => void;
}

export function LobbyScreen({
  teamName,
  members,
  teamsJoined,
  connected,
  onOpenRules,
}: LobbyScreenProps) {
  return (
    <section className="overflow-hidden rounded-2xl border border-[var(--border-hairline)] bg-[var(--bg-panel)] shadow-xl">
      <div className="instinct-lobby-art">
        <p className="instinct-round-label">Round 1 <span aria-hidden="true">/</span> Lobby</p>
        <h1 className="break-words font-display text-4xl uppercase sm:text-5xl">{teamName}</h1>
        {members && <p className="mt-2 break-words text-sm text-[var(--text-muted)]">{members}</p>}
      </div>
      <div className="space-y-5 p-4 sm:p-6">
        <div className="flex flex-wrap items-start justify-between gap-3">
          <div>
            <h2 className="text-lg font-semibold">Waiting for the host</h2>
            <p className="mt-1 text-sm leading-relaxed text-[var(--text-muted)]">
              Keep this screen open. It will update when the host is ready.
            </p>
          </div>
          <Badge tone={connected ? 'green' : 'amber'}>
            {connected ? 'CONNECTED' : 'RECONNECTING'}
          </Badge>
        </div>
        <div className="flex flex-wrap items-center justify-between gap-3 border-t border-[var(--border-hairline)] pt-4">
          <Stat label="TEAMS ONLINE" value={teamsJoined} accent="amber" />
          <Button type="button" variant="secondary" onClick={onOpenRules}>
            View rules
          </Button>
        </div>
      </div>
    </section>
  );
}
