import { useEffect, useRef, useState } from 'react';
import { Badge, Button, Panel, Toast } from '../../components/ui';
import { rpc } from '../../lib/rpc';

interface AdminRehearsalProps {
  currentQuestionNo: number;
  testTeamsCount: number;
  onRefresh: () => Promise<void>;
}

export function AdminRehearsal({
  currentQuestionNo,
  testTeamsCount,
  onRefresh,
}: AdminRehearsalProps) {
  const [count, setCount] = useState(20);
  const [qNo, setQNo] = useState(Math.max(1, currentQuestionNo));
  const [msg, setMsg] = useState<{ tone: 'green' | 'red' | 'amber'; text: string } | null>(null);
  const [busy, setBusy] = useState(false);
  const [autoRunning, setAutoRunning] = useState(false);
  const simulatedRef = useRef<Set<number>>(new Set());

  useEffect(() => {
    if (!autoRunning) return;
    const id = window.setInterval(async () => {
      try {
        const dash = await rpc.adminGetDashboard();
        if (!dash.ok) return;
        const q = dash.config.current_question_no;
        if (dash.phase === 'open' && q >= 1 && !simulatedRef.current.has(q)) {
          simulatedRef.current.add(q);
          await rpc.adminSimulateAnswers(q);
          await onRefresh();
        }
        if (dash.phase === 'finished') {
          setAutoRunning(false);
          setMsg({ tone: 'green', text: '3x Auto Rehearsal completed all 15 questions!' });
        }
      } catch {
        // ignore transient error
      }
    }, 1500);
    return () => window.clearInterval(id);
  }, [autoRunning, onRefresh]);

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
    } finally {
      setBusy(false);
    }
  };

  const handleStart3xRehearsal = async () => {
    setBusy(true);
    setMsg(null);
    simulatedRef.current.clear();
    try {
      if (testTeamsCount === 0) {
        await rpc.adminCreateTestTeams(15);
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
      setAutoRunning(true);
      setMsg({
        tone: 'amber',
        text: '3x Auto Rehearsal running (15s open / 3s reveal / 2s gap). Watch CONTROL or /screen.',
      });
      await onRefresh();
    } finally {
      setBusy(false);
    }
  };

  const handleStartSelfPacedRehearsal = async () => {
    setBusy(true);
    setMsg(null);
    try {
      if (testTeamsCount === 0) {
        await rpc.adminCreateTestTeams(20);
      }
      await rpc.adminUpdateScoringAndMode({
        flow_mode: 'self_paced',
        scoring_mode: 'speed',
        base_points: 500,
        speed_bonus_max: 500,
        round_window_minutes: 10,
        transition_ms: 500,
      });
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
        text: 'Self-paced rehearsal started and simulated test team answers across Q1–Q15!',
      });
      await onRefresh();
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
            </p>
          </div>
          <div className="flex flex-wrap gap-2">
            <Button
              type="button"
              disabled={busy || autoRunning}
              onClick={() => void handleStartSelfPacedRehearsal()}
            >
              RUN FULL SELF-PACED REHEARSAL
            </Button>
            <Button
              type="button"
              variant="secondary"
              disabled={busy || autoRunning}
              onClick={() => void handleStart3xRehearsal()}
            >
              {autoRunning ? 'REHEARSAL RUNNING...' : 'RUN SYNCED 3X REHEARSAL'}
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
                setAutoRunning(false);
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
