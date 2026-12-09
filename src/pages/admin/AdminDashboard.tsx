import { useState } from 'react';
import { ConfirmDialog } from '../../components/ConfirmDialog';
import { CountdownTimer } from '../../components/CountdownTimer';
import { buildCsv, downloadCsv } from '../../lib/csv';
import { rpc } from '../../lib/rpc';
import type { AdminDashboardResponse } from '../../lib/types';

interface AdminDashboardProps {
  data: AdminDashboardResponse;
  onRefresh: () => Promise<void>;
}

export function AdminDashboard({ data, onRefresh }: AdminDashboardProps) {
  const [busy, setBusy] = useState(false);
  const [msg, setMsg] = useState<string | null>(null);
  const [includeTestExport, setIncludeTestExport] = useState(false);
  const [durationInput, setDurationInput] = useState<number>(data.config.question_duration_s);
  const [elimInput, setElimInput] = useState<number>(data.config.eliminate_count);
  const [confirmState, setConfirmState] = useState<{
    title: string;
    message: string;
    action: () => Promise<{ ok?: boolean; error?: string; warning?: string | null }>;
  } | null>(null);
  const [resetPromptOpen, setResetPromptOpen] = useState(false);
  const [resetText, setResetText] = useState('');

  const { config, phase, current_question, not_locked_teams, teams, boundary_tie } = data;
  const activeTeams = teams.filter((t) => t.status === 'active' && !t.is_test);
  const onlineTeams = activeTeams.filter((t) => t.online);
  const lockedCount =
    config.current_question_no > 0 ? Math.max(0, activeTeams.length - not_locked_teams.length) : 0;

  const canOpenNext =
    (phase === 'lobby' && config.current_question_no === 0) ||
    (phase === 'closed' && config.current_question_no < 15);
  const nextQNo = config.current_question_no + 1;
  const canExtendOrEnd = phase === 'open';
  const canFinish = phase === 'closed' && config.current_question_no === 15;
  const canReveal = phase === 'finished' && !config.final_revealed;

  const runAction = async (fn: () => Promise<{ ok?: boolean; error?: string; warning?: string | null }>) => {
    setBusy(true);
    setMsg(null);
    try {
      const res = await fn();
      if (!res.ok) {
        setMsg(`Action blocked: ${res.error || 'UNKNOWN_ERROR'}`);
      } else if (res.warning) {
        setMsg(`Completed with warning: ${res.warning}`);
      }
      await onRefresh();
    } catch (e) {
      setMsg(e instanceof Error ? e.message : 'Action failed');
    } finally {
      setBusy(false);
    }
  };

  const handleExportLeaderboard = async () => {
    const res = await rpc.adminExportLeaderboard(includeTestExport);
    if (!res.ok || !res.rows) return;
    const rows = (res.rows as Array<Record<string, unknown>>).map((r) => [
      r.rank,
      r.team_name,
      r.points,
      r.total_ms,
      r.eliminated ?? '',
    ]);
    downloadCsv(
      `the-instinct-leaderboard.csv`,
      buildCsv(['rank', 'team_name', 'points', 'total_ms', 'eliminated'], rows)
    );
  };

  const handleExportAnswers = async () => {
    const res = await rpc.adminExportAnswers(includeTestExport);
    if (!res.ok || !res.rows) return;
    const rows = (res.rows as Array<Record<string, unknown>>).map((r) => [
      r.team_name,
      r.team_code,
      r.question_no,
      r.selected_option,
      r.is_correct,
      r.points,
      r.response_ms,
      r.submitted_at,
    ]);
    downloadCsv(
      `the-instinct-answers.csv`,
      buildCsv(
        [
          'team_name',
          'team_code',
          'question_no',
          'selected_option',
          'is_correct',
          'points',
          'response_ms',
          'submitted_at',
        ],
        rows
      )
    );
  };

  const handleExportLog = async () => {
    const res = await rpc.adminExportEventLog();
    if (!res.ok || !res.rows) return;
    const rows = (res.rows as Array<Record<string, unknown>>).map((r) => [
      r.id,
      r.at,
      r.actor,
      r.action,
      JSON.stringify(r.detail ?? {}),
    ]);
    downloadCsv(
      `the-instinct-event-log.csv`,
      buildCsv(['id', 'at', 'actor', 'action', 'detail'], rows)
    );
  };

  return (
    <div className="space-y-5">
      {msg && (
        <div className="border-2 border-black bg-black text-white p-3 text-xs font-bold uppercase">
          {msg}
        </div>
      )}

      {boundary_tie && (
        <div className="border-4 border-red-600 bg-white p-4 space-y-3">
          <p className="text-xs font-bold uppercase text-red-600">
            BOUNDARY TIE DETECTED — MANUAL OVERRIDE REQUIRED
          </p>
          <p className="text-sm font-bold">
            {boundary_tie.advancing_team.team_name} ({boundary_tie.advancing_team.points} pts,{' '}
            {boundary_tie.advancing_team.total_ms} ms) and{' '}
            {boundary_tie.eliminated_team.team_name} ({boundary_tie.eliminated_team.points} pts,{' '}
            {boundary_tie.eliminated_team.total_ms} ms) have identical score and time at the
            elimination cutoff.
          </p>
          <div className="flex flex-wrap gap-2">
            <button
              type="button"
              disabled={busy || phase !== 'finished'}
              onClick={() =>
                void runAction(() =>
                  rpc.adminBoundaryOverride(
                    boundary_tie.advancing_team.team_id!,
                    boundary_tie.eliminated_team.team_id!
                  )
                )
              }
              className="px-3 py-2 border-2 border-black bg-black text-white text-xs font-bold uppercase disabled:opacity-40"
            >
              ADVANCE {boundary_tie.advancing_team.team_name}
            </button>
            <button
              type="button"
              disabled={busy || phase !== 'finished'}
              onClick={() =>
                void runAction(() =>
                  rpc.adminBoundaryOverride(
                    boundary_tie.eliminated_team.team_id!,
                    boundary_tie.advancing_team.team_id!
                  )
                )
              }
              className="px-3 py-2 border-2 border-black bg-white text-black text-xs font-bold uppercase disabled:opacity-40"
            >
              ADVANCE {boundary_tie.eliminated_team.team_name}
            </button>
          </div>
        </div>
      )}

      <div className="grid grid-cols-1 lg:grid-cols-3 gap-4">
        <div className="border-4 border-black bg-white p-4 space-y-3">
          <p className="text-xs font-bold uppercase tracking-wider">CURRENT STATE</p>
          <div className="font-display text-4xl uppercase">
            {phase === 'lobby'
              ? 'LOBBY'
              : phase === 'finished'
              ? config.final_revealed
                ? 'FINAL REVEALED'
                : 'FINISHED (HIDDEN)'
              : `Q${config.current_question_no} // ${phase.toUpperCase()}`}
          </div>
          {phase === 'open' && (
            <CountdownTimer
              endsAt={config.question_ends_at}
              durationS={config.question_duration_s}
            />
          )}
        </div>

        <div className="border-4 border-black bg-white p-4 space-y-2">
          <p className="text-xs font-bold uppercase tracking-wider">LIVE TELEMETRY</p>
          <div className="grid grid-cols-2 gap-3 pt-1">
            <div>
              <p className="text-[11px] font-bold uppercase">ONLINE TEAMS</p>
              <p className="font-display text-3xl">
                {onlineTeams.length} / {activeTeams.length}
              </p>
            </div>
            <div>
              <p className="text-[11px] font-bold uppercase">ANSWERED</p>
              <p className="font-display text-3xl">
                {lockedCount} / {activeTeams.length}
              </p>
            </div>
          </div>
          <p className="text-xs">
            Offline active teams: {activeTeams.length - onlineTeams.length}
          </p>
        </div>

        <div className="border-4 border-black bg-white p-4 space-y-2">
          <p className="text-xs font-bold uppercase tracking-wider">PRIMARY CONTROLS</p>
          <div className="grid grid-cols-2 gap-2">
            <button
              type="button"
              disabled={busy || !canOpenNext}
              onClick={() =>
                void runAction(() => rpc.adminOpenQuestion(nextQNo, config.current_question_no))
              }
              className="col-span-2 py-3 bg-black text-white font-display text-xl uppercase tracking-wider border-2 border-black disabled:opacity-30"
            >
              {config.current_question_no === 0
                ? 'OPEN QUESTION 1'
                : `NEXT: OPEN Q${nextQNo}`}
            </button>
            <button
              type="button"
              disabled={busy || !canExtendOrEnd}
              onClick={() => void runAction(() => rpc.adminExtend(15))}
              className="py-2.5 bg-white text-black font-bold text-xs uppercase border-2 border-black disabled:opacity-30"
            >
              +15 s
            </button>
            <button
              type="button"
              disabled={busy || !canExtendOrEnd}
              onClick={() => void runAction(() => rpc.adminExtend(30))}
              className="py-2.5 bg-white text-black font-bold text-xs uppercase border-2 border-black disabled:opacity-30"
            >
              +30 s
            </button>
            <button
              type="button"
              disabled={busy || !canExtendOrEnd}
              onClick={() =>
                setConfirmState({
                  title: 'END QUESTION NOW?',
                  message:
                    'This closes the current question immediately. Teams that have not locked will score 0.',
                  action: () => rpc.adminEndQuestion(),
                })
              }
              className="col-span-2 py-2.5 bg-white text-black font-bold text-xs uppercase border-2 border-black disabled:opacity-30"
            >
              END NOW
            </button>
            <button
              type="button"
              disabled={busy || !canFinish}
              onClick={() =>
                setConfirmState({
                  title: 'FINISH QUIZ?',
                  message: `This finalizes scores and marks the bottom ${config.eliminate_count} active teams as eliminated.`,
                  action: () => rpc.adminFinish(),
                })
              }
              className="py-2.5 bg-black text-white font-bold text-xs uppercase border-2 border-black disabled:opacity-30"
            >
              FINISH QUIZ
            </button>
            <button
              type="button"
              disabled={busy || !canReveal}
              onClick={() =>
                setConfirmState({
                  title: 'REVEAL ELIMINATIONS?',
                  message:
                    'All teams and the projector screen will immediately see who advances and who is eliminated.',
                  action: () => rpc.adminRevealFinal(),
                })
              }
              className="py-2.5 bg-black text-white font-bold text-xs uppercase border-2 border-black disabled:opacity-30"
            >
              REVEAL ELIMINATIONS
            </button>
          </div>
        </div>
      </div>

      {current_question && (
        <div className="border-4 border-black bg-white p-4 space-y-2">
          <div className="flex items-center justify-between border-b-2 border-black pb-2">
            <span className="font-display text-2xl uppercase">
              QUESTION {current_question.question_no} (HOST VIEW)
            </span>
            <span className="bg-black text-white px-2.5 py-1 text-xs font-bold uppercase">
              KEY: {current_question.correct_option}
            </span>
          </div>
          <p className="text-sm font-bold">{current_question.body}</p>
          <div className="grid grid-cols-1 sm:grid-cols-2 gap-2 text-xs">
            {(['A', 'B', 'C', 'D'] as const).map((opt) => {
              const field = `option_${opt.toLowerCase()}` as keyof typeof current_question;
              const isKey = current_question.correct_option === opt;
              return (
                <div
                  key={opt}
                  className={`p-2 border-2 border-black ${
                    isKey ? 'bg-black text-white font-bold' : 'bg-white'
                  }`}
                >
                  {opt}. {String(current_question[field])}
                </div>
              );
            })}
          </div>
        </div>
      )}

      {config.current_question_no > 0 && (
        <div className="border-4 border-black bg-white p-4">
          <p className="text-xs font-bold uppercase tracking-wider mb-2">
            NOT YET LOCKED FOR Q{config.current_question_no} ({not_locked_teams.length})
          </p>
          {not_locked_teams.length === 0 ? (
            <p className="text-xs font-bold">ALL ACTIVE TEAMS HAVE LOCKED.</p>
          ) : (
            <div className="flex flex-wrap gap-1.5">
              {not_locked_teams.map((name) => (
                <span key={name} className="border border-black px-2 py-0.5 text-xs font-bold">
                  {name}
                </span>
              ))}
            </div>
          )}
        </div>
      )}

      <div className="grid grid-cols-1 md:grid-cols-2 gap-4">
        <div className="border-4 border-black bg-white p-4 space-y-3">
          <p className="text-xs font-bold uppercase tracking-wider">LIVE OPTIONS</p>
          <label className="flex items-center justify-between text-xs font-bold border-b border-black pb-2">
            <span>SHOW LEADERBOARD TO TEAMS</span>
            <input
              type="checkbox"
              checked={config.show_leaderboard_to_teams}
              onChange={(e) =>
                void runAction(() => rpc.adminSetOption({ show_leaderboard: e.target.checked }))
              }
              className="w-4 h-4 accent-black"
            />
          </label>
          <label className="flex items-center justify-between text-xs font-bold border-b border-black pb-2">
            <span>AUTO-LOCK SELECTED ON TIMEOUT</span>
            <input
              type="checkbox"
              checked={config.auto_lock_on_timeout}
              onChange={(e) =>
                void runAction(() => rpc.adminSetOption({ auto_lock: e.target.checked }))
              }
              className="w-4 h-4 accent-black"
            />
          </label>
          <div className="flex items-center justify-between gap-2 text-xs font-bold">
            <span>NEXT QUESTION DURATION (SEC)</span>
            <div className="flex gap-1">
              <input
                type="number"
                min={10}
                max={600}
                value={durationInput}
                onChange={(e) => setDurationInput(Number(e.target.value))}
                className="w-20 border-2 border-black px-2 py-1 text-xs"
              />
              <button
                type="button"
                disabled={busy}
                onClick={() =>
                  void runAction(() => rpc.adminSetOption({ duration_s: durationInput }))
                }
                className="px-2.5 py-1 bg-black text-white text-xs font-bold uppercase"
              >
                SAVE
              </button>
            </div>
          </div>
          <div className="flex items-center justify-between gap-2 text-xs font-bold">
            <span>ELIMINATE BOTTOM N TEAMS</span>
            <div className="flex gap-1">
              <input
                type="number"
                min={0}
                max={100}
                value={elimInput}
                onChange={(e) => setElimInput(Number(e.target.value))}
                className="w-20 border-2 border-black px-2 py-1 text-xs"
              />
              <button
                type="button"
                disabled={busy}
                onClick={() =>
                  void runAction(() => rpc.adminSetOption({ eliminate_count: elimInput }))
                }
                className="px-2.5 py-1 bg-black text-white text-xs font-bold uppercase"
              >
                SAVE
              </button>
            </div>
          </div>
        </div>

        <div className="border-4 border-black bg-white p-4 space-y-3">
          <p className="text-xs font-bold uppercase tracking-wider">EXPORTS & RECOVERY</p>
          <label className="flex items-center gap-2 text-xs font-bold">
            <input
              type="checkbox"
              checked={includeTestExport}
              onChange={(e) => setIncludeTestExport(e.target.checked)}
              className="w-4 h-4 accent-black"
            />
            INCLUDE TEST TEAMS IN EXPORTS
          </label>
          <div className="grid grid-cols-1 sm:grid-cols-3 gap-2">
            <button
              type="button"
              onClick={() => void handleExportLeaderboard()}
              className="py-2 px-3 border-2 border-black bg-white text-xs font-bold uppercase hover:bg-neutral-100"
            >
              LEADERBOARD CSV
            </button>
            <button
              type="button"
              onClick={() => void handleExportAnswers()}
              className="py-2 px-3 border-2 border-black bg-white text-xs font-bold uppercase hover:bg-neutral-100"
            >
              ANSWERS CSV
            </button>
            <button
              type="button"
              onClick={() => void handleExportLog()}
              className="py-2 px-3 border-2 border-black bg-white text-xs font-bold uppercase hover:bg-neutral-100"
            >
              EVENT LOG CSV
            </button>
          </div>
          <div className="border-t-2 border-black pt-3">
            <button
              type="button"
              onClick={() => {
                setResetText('');
                setResetPromptOpen(true);
              }}
              className="w-full py-2.5 border-2 border-black bg-white text-red-600 font-bold text-xs uppercase hover:bg-neutral-100"
            >
              RESET EVENT (REHEARSAL / CLEAR ANSWERS)
            </button>
          </div>
        </div>
      </div>

      <ConfirmDialog
        open={Boolean(confirmState)}
        title={confirmState?.title || ''}
        message={confirmState?.message || ''}
        onCancel={() => setConfirmState(null)}
        onConfirm={() => {
          const act = confirmState?.action;
          setConfirmState(null);
          if (act) void runAction(act);
        }}
      />

      {resetPromptOpen && (
        <div className="fixed inset-0 z-50 bg-black/70 flex items-center justify-center p-4">
          <div className="w-full max-w-md bg-white border-4 border-black p-5 space-y-4">
            <h2 className="font-display text-2xl uppercase">RESET EVENT DATA</h2>
            <p className="text-xs">
              This deletes ALL answers and resets the quiz to LOBBY. Teams and questions are kept.
              Type <strong>RESET</strong> to confirm.
            </p>
            <input
              type="text"
              value={resetText}
              onChange={(e) => setResetText(e.target.value)}
              placeholder="Type RESET"
              className="w-full border-2 border-black px-3 py-2 text-sm font-bold uppercase"
            />
            <div className="flex justify-end gap-2">
              <button
                type="button"
                onClick={() => setResetPromptOpen(false)}
                className="px-4 py-2 border-2 border-black text-xs font-bold uppercase"
              >
                CANCEL
              </button>
              <button
                type="button"
                disabled={resetText.trim() !== 'RESET'}
                onClick={() => {
                  setResetPromptOpen(false);
                  void runAction(() => rpc.adminResetEvent('RESET'));
                }}
                className="px-4 py-2 border-2 border-black bg-black text-white text-xs font-bold uppercase disabled:opacity-30"
              >
                CONFIRM RESET
              </button>
            </div>
          </div>
        </div>
      )}
    </div>
  );
}
