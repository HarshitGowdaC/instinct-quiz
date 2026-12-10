import { useEffect, useState } from 'react';
import { Badge, Button, Panel, Toast } from '../../components/ui';
import { formatRpcException } from '../../lib/errors';
import { rpc } from '../../lib/rpc';

interface AdminRehearsalProps {
  eventStatus: 'lobby' | 'question_open' | 'finished';
  currentQuestionNo: number;
  testTeamsCount: number;
  autoRehearsalRunning: boolean;
  onStartAutoRehearsal: () => void;
  onStopAutoRehearsal: () => void;
  onRefresh: () => Promise<void>;
}

export function AdminRehearsal({
  eventStatus,
  currentQuestionNo,
  testTeamsCount,
  autoRehearsalRunning,
  onStartAutoRehearsal,
  onStopAutoRehearsal,
  onRefresh,
}: AdminRehearsalProps) {
  const [count, setCount] = useState(20);
  const [qNo, setQNo] = useState(Math.max(1, currentQuestionNo));
  const [msg, setMsg] = useState<{ tone: 'green' | 'red' | 'amber'; text: string } | null>(null);
  const [busy, setBusy] = useState(false);

  useEffect(() => {
    if (currentQuestionNo >= 1 && currentQuestionNo <= 15) {
      setQNo(currentQuestionNo);
    }
  }, [currentQuestionNo]);

  const run = async (
    fn: () => Promise<{
      ok?: boolean;
      error?: string;
      created?: number;
      simulated?: number;
      deleted_teams?: number;
    }>
  ) => {
    setBusy(true);
    setMsg(null);
    try {
      const res = await fn();
      if (!res.ok) setMsg({ tone: 'red', text: `Error: ${res.error}` });
      else if (res.created !== undefined)
        setMsg({ tone: 'green', text: `Created ${res.created} test teams.` });
      else if (res.simulated !== undefined)
        setMsg({ tone: 'green', text: `Simulated ${res.simulated} test answers.` });
      else if (res.deleted_teams !== undefined)
        setMsg({ tone: 'green', text: `Deleted ${res.deleted_teams} test teams.` });
      await onRefresh();
    } catch (err) {
      const f = formatRpcException(err, 'Rehearsal action failed.');
      setMsg({ tone: 'red', text: f.detail ? `${f.message} (Details: ${f.detail})` : f.message });
    } finally {
      setBusy(false);
    }
  };

  const isLobby = eventStatus === 'lobby';

  const handleStart3xRehearsal = async () => {
    if (!isLobby) {
      setMsg({ tone: 'red', text: 'Reset event to LOBBY first before starting a rehearsal.' });
      return;
    }
    setBusy(true);
    setMsg(null);
    try {
      if (testTeamsCount === 0) {
        const cr = await rpc.adminCreateTestTeams(15);
        if (!cr.ok) {
          setMsg({ tone: 'red', text: `Failed to spawn test teams: ${cr.error}` });
          return;
        }
      }
      const modeRes = await rpc.adminUpdateScoringAndMode({ flow_mode: 'synced' });
      if (!modeRes.ok) {
        setMsg({ tone: 'red', text: `Could not switch to synced mode: ${modeRes.error}` });
        return;
      }
      await rpc.adminSetOption({ duration_s: 15 });
      await rpc.adminUpdateFlowSettings({
        auto_advance: true,
        reveal_seconds: 3,
        gap_seconds: 2,
        min_open_seconds: 5,
        early_close_when_all_locked: true,
      });
      const start = await rpc.adminStartRound();
      if (!start.ok) {
        setMsg({ tone: 'red', text: `Could not start 3x rehearsal: ${start.error}` });
        return;
      }
      onStartAutoRehearsal();
      setMsg({
        tone: 'amber',
        text: '3x Synced Auto Rehearsal running (15s open / 3s reveal / 2s gap). Watch CONTROL or /screen.',
      });
      await onRefresh();
    } catch (err) {
      const f = formatRpcException(err, '3x rehearsal failed.');
      setMsg({ tone: 'red', text: f.detail ? `${f.message} (Details: ${f.detail})` : f.message });
    } finally {
      setBusy(false);
    }
  };

  const handleStartSelfPacedRehearsal = async () => {
    if (!isLobby) {
      setMsg({ tone: 'red', text: 'Reset event to LOBBY first before starting a rehearsal.' });
      return;
    }
    setBusy(true);
    setMsg(null);
    try {
      if (testTeamsCount === 0) {
        const cr = await rpc.adminCreateTestTeams(20);
        if (!cr.ok) {
          setMsg({ tone: 'red', text: `Failed to spawn test teams: ${cr.error}` });
          return;
        }
      }
      const modeRes = await rpc.adminUpdateScoringAndMode({
        flow_mode: 'self_paced',
        scoring_mode: 'speed',
        base_points: 500,
        speed_bonus_max: 500,
        round_window_minutes: 10,
        transition_ms: 500,
      });
      if (!modeRes.ok) {
        setMsg({ tone: 'red', text: `Mode config rejected: ${modeRes.error}` });
        return;
      }
      await rpc.adminSetOption({ duration_s: 15 });
      const start = await rpc.adminStartRound();
      if (!start.ok) {
        setMsg({ tone: 'red', text: `Could not start rehearsal: ${start.error}` });
        return;
      }
      for (let q = 1; q <= 15; q++) {
        await rpc.adminSimulateAnswers(q);
      }
      setMsg({
        tone: 'green',
        text: 'Self-paced rehearsal started and simulated test team progress across Q1–Q15!',
      });
      await onRefresh();
    } catch (err) {
      const f = formatRpcException(err, 'Self-paced rehearsal failed.');
      setMsg({ tone: 'red', text: f.detail ? `${f.message} (Details: ${f.detail})` : f.message });
    } finally {
      setBusy(false);
    }
  };

  return (
    <Panel
      label="REHEARSAL TOOLS"
      rightSlot={<Badge tone="amber">{testTeamsCount} TEST TEAMS</Badge>}
    >
      <div className="space-y-4">
        <p className="text-xs text-[var(--text-muted)]">
          Test teams are excluded from elimination and default exports. Use this to rehearse the
          full 15-question flow solo.
        </p>

        {msg && <Toast tone={msg.tone} message={msg.text} />}

        <div className="border border-[var(--accent-amber)] bg-[var(--accent-amber)]/10 p-3 flex flex-wrap items-center justify-between gap-3">
          <div>
            <p className="font-mono-tech text-xs font-bold uppercase text-[var(--accent-amber)]">
              FULL AUTO REHEARSAL AT 3X SPEED
            </p>
            <p className="text-xs text-[var(--text-muted)]">
              Spawns test teams, sets 15s/3s/2s timings, starts Q1, and simulates answers for Q1–Q15.
              {!isLobby ? ' (Reset event to LOBBY first to enable.)' : ''}
            </p>
          </div>
          <div className="flex flex-wrap gap-2">
            <Button
              type="button"
              disabled={busy || autoRehearsalRunning || !isLobby}
              onClick={() => void handleStartSelfPacedRehearsal()}
            >
              RUN FULL SELF-PACED REHEARSAL
            </Button>
            <Button
              type="button"
              variant="secondary"
              disabled={busy || autoRehearsalRunning || !isLobby}
              onClick={() => void handleStart3xRehearsal()}
            >
              {autoRehearsalRunning ? 'REHEARSAL RUNNING...' : 'RUN SYNCED 3X REHEARSAL'}
            </Button>
          </div>
        </div>

        <div className="grid grid-cols-1 md:grid-cols-3 gap-3">
          <div className="border border-[var(--border-hairline)] bg-[var(--bg-console)] p-3 space-y-2.5">
            <p className="font-mono-tech text-xs font-bold uppercase">1. CREATE TEST TEAMS</p>
            <input
              type="number"
              min={1}
              max={100}
              value={count}
              onChange={(e) => setCount(Number(e.target.value))}
              className="w-full border border-[var(--border-hairline)] bg-[var(--bg-panel)] px-2.5 py-2 text-sm"
            />
            <Button
              type="button"
              fullWidth
              disabled={busy}
              onClick={() => void run(() => rpc.adminCreateTestTeams(count))}
            >
              SPAWN TEST TEAMS
            </Button>
          </div>

          <div className="border border-[var(--border-hairline)] bg-[var(--bg-console)] p-3 space-y-2.5">
            <p className="font-mono-tech text-xs font-bold uppercase">2. SIMULATE ANSWERS</p>
            <input
              type="number"
              min={1}
              max={15}
              value={qNo}
              onChange={(e) => setQNo(Number(e.target.value))}
              className="w-full border border-[var(--border-hairline)] bg-[var(--bg-panel)] px-2.5 py-2 text-sm"
            />
            <Button
              type="button"
              fullWidth
              disabled={busy || testTeamsCount === 0}
              onClick={() => void run(() => rpc.adminSimulateAnswers(qNo))}
            >
              SIMULATE Q{qNo}
            </Button>
          </div>

          <div className="border border-[var(--border-hairline)] bg-[var(--bg-console)] p-3 space-y-2.5 flex flex-col justify-between">
            <p className="font-mono-tech text-xs font-bold uppercase">3. CLEANUP</p>
            <Button
              type="button"
              fullWidth
              variant="danger"
              disabled={busy || testTeamsCount === 0}
              onClick={() => {
                onStopAutoRehearsal();
                void run(() => rpc.adminDeleteTestData());
              }}
            >
              DELETE TEST DATA
            </Button>
          </div>
        </div>
      </div>
    </Panel>
  );
}
