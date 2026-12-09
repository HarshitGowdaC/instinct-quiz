import { Button, Panel } from '../../components/ui';
import { mapTeamError } from '../../lib/errors';

interface TakenOverScreenProps {
  onTakeOverAgain: () => void;
}

export function TakenOverScreen({ onTakeOverAgain }: TakenOverScreenProps) {
  return (
    <Panel label="SESSION TERMINATED">
      <div className="space-y-4 py-2 text-center">
        <h1 className="font-display text-3xl uppercase text-[var(--accent-amber)]">
          {mapTeamError('SESSION_REPLACED')}
        </h1>
        <p className="text-sm text-[var(--text-muted)]">
          Only one device can play per team code at a time. If this was a mistake, you can take
          over again.
        </p>
        <Button type="button" fullWidth onClick={onTakeOverAgain} className="min-h-[52px]">
          TAKE OVER AGAIN
        </Button>
      </div>
    </Panel>
  );
}
