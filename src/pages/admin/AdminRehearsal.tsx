import { useState } from 'react';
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
  const [msg, setMsg] = useState<string | null>(null);
  const [busy, setBusy] = useState(false);

  const run = async (fn: () => Promise<{ ok?: boolean; error?: string; created?: number; simulated?: number; deleted_teams?: number }>) => {
    setBusy(true);
    setMsg(null);
    try {
      const res = await fn();
      if (!res.ok) setMsg(`Error: ${res.error}`);
      else if (res.created !== undefined) setMsg(`Created ${res.created} test teams.`);
      else if (res.simulated !== undefined) setMsg(`Simulated ${res.simulated} test answers.`);
      else if (res.deleted_teams !== undefined) setMsg(`Deleted ${res.deleted_teams} test teams.`);
      await onRefresh();
    } finally {
      setBusy(false);
    }
  };

  return (
    <div className="border-4 border-black bg-white p-4 space-y-4">
      <div className="border-b-2 border-black pb-2 flex items-center justify-between">
        <span className="font-display text-2xl uppercase">REHEARSAL TOOLS</span>
        <span className="text-xs font-bold uppercase">{testTeamsCount} TEST TEAMS ACTIVE</span>
      </div>

      <p className="text-xs">
        Test teams are excluded from elimination and default exports. Use this to rehearse the full
        15-question flow solo.
      </p>

      {msg && (
        <div className="border-2 border-black bg-black text-white p-3 text-xs font-bold">{msg}</div>
      )}

      <div className="grid grid-cols-1 md:grid-cols-3 gap-3">
        <div className="border-2 border-black p-3 space-y-2">
          <p className="text-xs font-bold uppercase">1. CREATE TEST TEAMS</p>
          <input
            type="number"
            min={1}
            max={100}
            value={count}
            onChange={(e) => setCount(Number(e.target.value))}
            className="w-full border-2 border-black px-2 py-1.5 text-sm"
          />
          <button
            type="button"
            disabled={busy}
            onClick={() => void run(() => rpc.adminCreateTestTeams(count))}
            className="w-full py-2 bg-black text-white text-xs font-bold uppercase"
          >
            SPAWN TEST TEAMS
          </button>
        </div>

        <div className="border-2 border-black p-3 space-y-2">
          <p className="text-xs font-bold uppercase">2. SIMULATE ANSWERS</p>
          <input
            type="number"
            min={1}
            max={15}
            value={qNo}
            onChange={(e) => setQNo(Number(e.target.value))}
            className="w-full border-2 border-black px-2 py-1.5 text-sm"
          />
          <button
            type="button"
            disabled={busy || testTeamsCount === 0}
            onClick={() => void run(() => rpc.adminSimulateAnswers(qNo))}
            className="w-full py-2 bg-black text-white text-xs font-bold uppercase disabled:opacity-30"
          >
            SIMULATE Q{qNo}
          </button>
        </div>

        <div className="border-2 border-black p-3 space-y-2 flex flex-col justify-between">
          <p className="text-xs font-bold uppercase">3. CLEANUP</p>
          <button
            type="button"
            disabled={busy || testTeamsCount === 0}
            onClick={() => void run(() => rpc.adminDeleteTestData())}
            className="w-full py-2 border-2 border-black bg-white text-red-600 text-xs font-bold uppercase disabled:opacity-30"
          >
            DELETE TEST DATA
          </button>
        </div>
      </div>
    </div>
  );
}
