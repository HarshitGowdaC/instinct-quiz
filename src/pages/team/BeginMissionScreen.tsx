import { useState } from 'react';
import { Badge, Button, Panel, Toast } from '../../components/ui';
import { formatRpcException, formatTeamError } from '../../lib/errors';
import { rpc } from '../../lib/rpc';

interface BeginMissionScreenProps {
  token: string;
  teamName: string;
  durationS?: number;
  basePoints: number;
  speedBonusMax: number;
  scoringMode: 'speed' | 'flat';
  paused: boolean;
  onStarted: () => void;
  onSessionReplaced: () => void;
}

export function BeginMissionScreen({
  token,
  teamName,
  durationS = 60,
  basePoints,
  speedBonusMax,
  scoringMode,
  paused,
  onStarted,
  onSessionReplaced,
}: BeginMissionScreenProps) {
  const [loading, setLoading] = useState(false);
  const [error, setError] = useState<string | null>(null);

  const handleBegin = async () => {
    setLoading(true);
    setError(null);
    try {
      const res = await rpc.teamBeginMission(token);
      if (res.ok) {
        onStarted();
      } else if (res.error === 'SESSION_REPLACED') {
        onSessionReplaced();
      } else {
        const f = formatTeamError(res.error, false);
        setError(f.detail ? `${f.message} (Details: ${f.detail})` : f.message);
      }
    } catch (err) {
      const f = formatRpcException(err, 'Unable to start mission.');
      setError(f.detail ? `${f.message} (Details: ${f.detail})` : f.message);
    } finally {
      setLoading(false);
    }
  };

  return (
    <Panel label="MISSION BRIEFING" rightSlot={<Badge tone="amber">{teamName}</Badge>}>
      <div className="space-y-5 py-2">
        <h1 className="font-display text-4xl uppercase text-[var(--text-primary)]">
          READY FOR DEPLOYMENT
        </h1>

        <div className="border border-[var(--border-hairline)] bg-[var(--bg-console)] p-4 space-y-2 text-sm">
          <p className="font-mono-tech text-xs font-bold uppercase text-[var(--accent-amber)]">
            SCORING PROTOCOL
          </p>
          {scoringMode === 'speed' ? (
            <p className="text-[var(--text-primary)] leading-relaxed">
              Correct answers earn {basePoints} to {basePoints + speedBonusMax} points. The faster
              you lock a correct answer, the more points you get. Wrong or unanswered is 0.
            </p>
          ) : (
            <p className="text-[var(--text-primary)] leading-relaxed">
              Correct answers earn {basePoints} points. Wrong or unanswered is 0.
            </p>
          )}
          <p className="text-xs text-[var(--text-muted)]">
            15 scenarios · {durationS} seconds per scenario · Questions are served one at a time in
            your unit&apos;s order.
          </p>
        </div>

        {paused && <Toast tone="amber" message="Round is paused by the host. Stand by." />}
        {error && <Toast tone="red" message={error} />}

        <Button
          type="button"
          fullWidth
          disabled={loading || paused}
          onClick={() => void handleBegin()}
          className="min-h-[56px] text-base"
        >
          {loading ? 'STARTING...' : 'BEGIN MISSION'}
        </Button>
      </div>
    </Panel>
  );
}
