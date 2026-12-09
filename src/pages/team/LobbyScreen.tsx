import { Badge, Panel, Stat } from '../../components/ui';

interface LobbyScreenProps {
  teamName: string;
  teamsJoined: number;
  connected: boolean;
}

export function LobbyScreen({ teamName, teamsJoined, connected }: LobbyScreenProps) {
  return (
    <Panel
      label="STANDBY // PRE-DEPLOYMENT"
      rightSlot={
        <Badge tone={connected ? 'green' : 'amber'}>
          {connected ? 'LINK ACTIVE' : 'RECONNECTING'}
        </Badge>
      }
    >
      <div className="space-y-6 py-2">
        <div className="flex items-center gap-4">
          <div className="relative w-12 h-12 shrink-0 flex items-center justify-center">
            <span
              aria-hidden="true"
              className="absolute inset-0 rounded-full border border-[var(--accent-amber)] animate-radar"
            />
            <span
              aria-hidden="true"
              className="w-3 h-3 rounded-full bg-[var(--accent-amber)]"
            />
          </div>
          <div className="min-w-0">
            <p className="font-mono-tech text-[11px] font-bold uppercase tracking-widest text-[var(--text-muted)]">
              REGISTERED UNIT
            </p>
            <h1 className="font-display text-3xl sm:text-4xl uppercase truncate text-[var(--text-primary)]">
              {teamName}
            </h1>
          </div>
        </div>

        <div className="border border-[var(--border-hairline)] bg-[var(--bg-console)] p-4 space-y-1">
          <p className="font-mono-tech text-sm font-bold text-[var(--accent-amber)]">
            Waiting for the host to open the next scenario
          </p>
          <p className="text-xs text-[var(--text-muted)]">
            Keep this screen open. Scenarios deploy automatically when the host starts.
          </p>
        </div>

        <div className="border-t border-[var(--border-hairline)] pt-4 flex items-center justify-between">
          <Stat label="UNITS ONLINE" value={teamsJoined} accent="amber" />
          <div className="text-right font-mono-tech text-xs text-[var(--text-muted)]">
            <p>15 SCENARIOS</p>
            <p>ONE LOCK PER UNIT</p>
          </div>
        </div>
      </div>
    </Panel>
  );
}
