import { useState } from 'react';
import { Badge, Button, ConfirmDialog, Panel, Stat, Table, Toast } from '../../components/ui';
import { buildCsv, downloadCsv } from '../../lib/csv';
import { rpc } from '../../lib/rpc';
import type { AdminDashboardResponse, OptionLetter } from '../../lib/types';
import { AdminIntegrityPanel } from './AdminIntegrityPanel';

interface AdminDashboardProps {
  data: AdminDashboardResponse;
  onRefresh: () => Promise<void>;
}

export function AdminDashboard({ data, onRefresh }: AdminDashboardProps) {
  const [busy, setBusy] = useState(false);
  const [msg, setMsg] = useState<{ tone: 'amber' | 'green' | 'red'; text: string } | null>(null);
  const [includeTestExport, setIncludeTestExport] = useState(false);
  const [durationInput, setDurationInput] = useState<number>(data.config.question_duration_s);
  const [elimInput, setElimInput] = useState<number>(data.config.eliminate_count);
  const [revealInput, setRevealInput] = useState<number>(data.config.reveal_seconds ?? 8);
  const [gapInput, setGapInput] = useState<number>(data.config.gap_seconds ?? 4);
  const [minOpenInput, setMinOpenInput] = useState<number>(data.config.min_open_seconds ?? 10);
  const [basePtsInput, setBasePtsInput] = useState<number>(data.config.base_points ?? 500);
  const [bonusMaxInput, setBonusMaxInput] = useState<number>(data.config.speed_bonus_max ?? 500);
  const [windowMinInput, setWindowMinInput] = useState<number>(
    data.config.round_window_minutes ?? 20
  );
  const [showTiebreakForm, setShowTiebreakForm] = useState(false);
  const [tbBody, setTbBody] = useState('');
  const [tbA, setTbA] = useState('');
  const [tbB, setTbB] = useState('');
  const [tbC, setTbC] = useState('');
  const [tbD, setTbD] = useState('');
  const [tbKey, setTbKey] = useState<OptionLetter>('A');
  const [confirmState, setConfirmState] = useState<{
    title: string;
    message: string;
    confirmLabel?: string;
    submittingLabel?: string;
    successMessage?: string;
    requireText?: string;
    danger?: boolean;
    action: () => Promise<{ ok?: boolean; error?: string; warning?: string | null }>;
  } | null>(null);

  const { config, phase, current_question, not_locked_teams, teams, boundary_tie } = data;
  const activeTeams = teams.filter((t) => t.status === 'active' && !t.is_test);
  const onlineTeams = activeTeams.filter((t) => t.online);
  const lockedCount =
    config.current_question_no > 0 ? Math.max(0, activeTeams.length - not_locked_teams.length) : 0;

  const isSelfPaced = (config.flow_mode ?? 'self_paced') === 'self_paced';
  const finishedCount = activeTeams.filter(
    (t) => t.progress_status === 'finished' || t.progress_status === 'timed_out'
  ).length;
  const isLobbyStart =
    (config.flow_phase ?? phase) === 'lobby' && config.status === 'lobby';
  const isRunningRound = isSelfPaced
    ? config.status === 'question_open'
    : config.flow_phase === 'open' || config.flow_phase === 'reveal' || config.flow_phase === 'gap';
  const canOpenManualNext =
    !isSelfPaced && !config.auto_advance && phase === 'closed' && config.current_question_no < 15;
  const nextQNo = config.current_question_no + 1;
  const canExtendOrEnd = isSelfPaced ? config.status === 'question_open' : phase === 'open';
  const canFinish = !isSelfPaced && phase === 'closed' && config.current_question_no === 15;
  const canReveal = phase === 'finished' && !config.final_revealed;
  const canOpenResults = isSelfPaced && phase === 'finished' && !config.results_open;

  const mapAdminError = (code?: string): string => {
    switch (code) {
      case 'UNAUTHORIZED':
        return 'Not signed in as admin.';
      case 'CONFIRM_REQUIRED':
        return 'Confirmation text did not match.';
      case 'Q15_NOT_CLOSED':
        return 'Question 15 must be closed before finishing the quiz.';
      case 'NOT_OPEN':
        return 'No question is currently open.';
      case 'NOT_FINISHED':
        return 'Finish the quiz before revealing eliminations.';
      default:
        return code ? `Action failed: ${code}` : 'Network error, try again.';
    }
  };

  const runAction = async (
    fn: () => Promise<{ ok?: boolean; error?: string; warning?: string | null }>,
    successText = 'Command executed.'
  ) => {
    setBusy(true);
    setMsg(null);
    try {
      const res = await fn();
      if (!res.ok) {
        setMsg({ tone: 'red', text: mapAdminError(res.error) });
      } else if (res.warning) {
        setMsg({ tone: 'amber', text: `Completed with warning: ${res.warning}` });
      } else {
        setMsg({ tone: 'green', text: successText });
      }
      await onRefresh();
    } catch {
      setMsg({ tone: 'red', text: 'Network error, try again.' });
    } finally {
      setBusy(false);
    }
  };

  const runModalAction = async (
    fn: () => Promise<{ ok?: boolean; error?: string; warning?: string | null }>,
    successText = 'Command executed.'
  ) => {
    setBusy(true);
    try {
      const res = await fn();
      if (!res.ok) {
        throw new Error(mapAdminError(res.error));
      }
      setMsg({
        tone: res.warning ? 'amber' : 'green',
        text: res.warning ? `Completed with warning: ${res.warning}` : successText,
      });
      setConfirmState(null);
      await onRefresh();
    } catch (err) {
      if (err instanceof Error && err.message) {
        if (err.message.includes('schema cache')) {
          throw new Error(
            'Database function missing from PostgREST schema cache. Run 0007_self_paced_and_speed_scoring.sql and 0008_reload_schema_cache.sql in Supabase SQL Editor.'
          );
        }
        throw err;
      }
      throw new Error('Network error, try again.');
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
      'the-instinct-leaderboard.csv',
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
      'the-instinct-answers.csv',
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
      'the-instinct-event-log.csv',
      buildCsv(['id', 'at', 'actor', 'action', 'detail'], rows)
    );
  };

  const handleExportQualified = () => {
    const cutoffRank = Math.max(0, activeTeams.length - config.eliminate_count);
    const qualified = sortedLeaderboard.filter((t) =>
      t.eliminated !== null ? !t.eliminated : (t.rank ?? 999) <= cutoffRank
    );
    const rows = qualified.map((t) => [
      t.rank ?? '',
      t.team_name,
      t.members ?? '',
      t.team_code,
      t.points,
    ]);
    downloadCsv(
      'the-instinct-round2-qualified.csv',
      buildCsv(['rank', 'team_name', 'members', 'team_code', 'points'], rows)
    );
  };

  const handleBackupEverything = async () => {
    setBusy(true);
    try {
      const [lb, ans, log] = await Promise.all([
        rpc.adminExportLeaderboard(true),
        rpc.adminExportAnswers(true),
        rpc.adminExportEventLog(),
      ]);
      const payload = {
        exported_at: new Date().toISOString(),
        config,
        teams,
        leaderboard: lb.rows ?? [],
        answers: ans.rows ?? [],
        event_log: log.rows ?? [],
      };
      const blob = new Blob([JSON.stringify(payload, null, 2)], { type: 'application/json' });
      const url = URL.createObjectURL(blob);
      const a = document.createElement('a');
      a.href = url;
      a.download = `the-instinct-backup-${new Date().toISOString().replace(/[:.]/g, '-')}.json`;
      a.click();
      URL.revokeObjectURL(url);
      setMsg({ tone: 'green', text: 'Full JSON backup downloaded.' });
    } catch {
      setMsg({ tone: 'red', text: 'Failed to generate backup.' });
    } finally {
      setBusy(false);
    }
  };

  const handlePrintFinalSheet = () => {
    const win = window.open('', '_blank', 'width=900,height=700');
    if (!win) return;
    const esc = (s: unknown) =>
      String(s ?? '')
        .replace(/&/g, '&amp;')
        .replace(/</g, '&lt;')
        .replace(/>/g, '&gt;')
        .replace(/"/g, '&quot;');
    const cutoff = Math.max(0, sortedLeaderboard.length - config.eliminate_count);
    const rowsHtml = sortedLeaderboard
      .map((t, idx) => {
        const isElim = t.eliminated !== null ? t.eliminated : idx >= cutoff;
        const divider =
          idx === cutoff && cutoff > 0
            ? '<tr><td colspan="5" style="border-top:3px solid #000;background:#eee;font-weight:bold;text-align:center;padding:6px;">--- ELIMINATION CUTOFF ---</td></tr>'
            : '';
        return `${divider}<tr>
          <td style="padding:6px;border:1px solid #ccc;">#${esc(t.rank ?? idx + 1)}</td>
          <td style="padding:6px;border:1px solid #ccc;font-weight:bold;">${esc(t.team_name)}</td>
          <td style="padding:6px;border:1px solid #ccc;font-family:monospace;">${esc(t.team_code)}</td>
          <td style="padding:6px;border:1px solid #ccc;text-align:right;">${esc(t.points)}</td>
          <td style="padding:6px;border:1px solid #ccc;font-weight:bold;">${isElim ? 'ELIMINATED' : 'ADVANCE'}</td>
        </tr>`;
      })
      .join('');
    win.document.write(`<!doctype html><html><head><title>THE INSTINCT // FINAL RESULTS</title></head>
      <body style="font-family:sans-serif;padding:24px;color:#000;background:#fff;">
        <h1 style="margin:0 0 4px;">THE INSTINCT // ROUND 1 — FINAL RESULTS</h1>
        <p style="margin:0 0 16px;font-size:12px;">AWS SBG Club, DBIT | Exported: ${esc(new Date().toLocaleString())}</p>
        <table style="width:100%;border-collapse:collapse;font-size:13px;">
          <thead><tr style="background:#111;color:#fff;">
            <th style="padding:6px;text-align:left;">RANK</th>
            <th style="padding:6px;text-align:left;">TEAM</th>
            <th style="padding:6px;text-align:left;">CODE</th>
            <th style="padding:6px;text-align:right;">POINTS</th>
            <th style="padding:6px;text-align:left;">STATUS</th>
          </tr></thead>
          <tbody>${rowsHtml}</tbody>
        </table>
      </body></html>`);
    win.document.close();
    win.focus();
    win.print();
  };

  const sortedLeaderboard = [...activeTeams].sort((a, b) => {
    if (a.rank !== null && b.rank !== null) return a.rank - b.rank;
    return b.points - a.points;
  });

  return (
    <div className="space-y-4">
      {msg && <Toast tone={msg.tone} message={msg.text} />}

      {boundary_tie && (
        <Panel
          label="BOUNDARY TIE DETECTED // MANUAL OVERRIDE"
          rightSlot={<Badge tone="red">ACTION REQUIRED</Badge>}
          className="border-[var(--accent-red)]"
        >
          <div className="space-y-3">
            <p className="text-sm">
              <strong>{boundary_tie.advancing_team.team_name}</strong> (
              {boundary_tie.advancing_team.points} pts, {boundary_tie.advancing_team.total_ms} ms)
              and <strong>{boundary_tie.eliminated_team.team_name}</strong> (
              {boundary_tie.eliminated_team.points} pts, {boundary_tie.eliminated_team.total_ms} ms)
              have identical score and time at the elimination cutoff.
            </p>
            <div className="flex flex-wrap gap-2">
              <Button
                type="button"
                disabled={busy || phase !== 'finished'}
                onClick={() => {
                  const reason = window.prompt('Reason for manual tiebreak override:', 'Host decision');
                  if (!reason || !reason.trim()) return;
                  void runAction(() =>
                    rpc.adminBoundaryOverride(
                      boundary_tie.advancing_team.team_id!,
                      boundary_tie.eliminated_team.team_id!
                    )
                  );
                }}
              >
                ADVANCE {boundary_tie.advancing_team.team_name}
              </Button>
              <Button
                type="button"
                variant="secondary"
                disabled={busy || phase !== 'finished'}
                onClick={() => {
                  const reason = window.prompt('Reason for manual tiebreak override:', 'Host decision');
                  if (!reason || !reason.trim()) return;
                  void runAction(() =>
                    rpc.adminBoundaryOverride(
                      boundary_tie.eliminated_team.team_id!,
                      boundary_tie.advancing_team.team_id!
                    )
                  );
                }}
              >
                ADVANCE {boundary_tie.eliminated_team.team_name}
              </Button>
              <Button
                type="button"
                variant="secondary"
                disabled={busy}
                onClick={() => setShowTiebreakForm((v) => !v)}
              >
                {showTiebreakForm ? 'HIDE TIEBREAKER' : 'LAUNCH TIEBREAKER QUESTION'}
              </Button>
            </div>
            {showTiebreakForm && (
              <div className="border border-[var(--border-hairline)] bg-[var(--bg-console)] p-3 space-y-2 text-xs font-mono-tech">
                <p className="text-[var(--accent-amber)] font-bold">
                  VISIBLE ONLY TO TIED TEAMS ({boundary_tie.advancing_team.team_name} vs{' '}
                  {boundary_tie.eliminated_team.team_name})
                </p>
                <input
                  type="text"
                  value={tbBody}
                  onChange={(e) => setTbBody(e.target.value)}
                  placeholder="Tiebreaker scenario question..."
                  className="w-full border border-[var(--border-hairline)] bg-[var(--bg-panel)] px-2.5 py-1.5"
                />
                <div className="grid grid-cols-1 sm:grid-cols-2 gap-2">
                  <input value={tbA} onChange={(e) => setTbA(e.target.value)} placeholder="Option A" className="border border-[var(--border-hairline)] bg-[var(--bg-panel)] px-2 py-1" />
                  <input value={tbB} onChange={(e) => setTbB(e.target.value)} placeholder="Option B" className="border border-[var(--border-hairline)] bg-[var(--bg-panel)] px-2 py-1" />
                  <input value={tbC} onChange={(e) => setTbC(e.target.value)} placeholder="Option C" className="border border-[var(--border-hairline)] bg-[var(--bg-panel)] px-2 py-1" />
                  <input value={tbD} onChange={(e) => setTbD(e.target.value)} placeholder="Option D" className="border border-[var(--border-hairline)] bg-[var(--bg-panel)] px-2 py-1" />
                </div>
                <div className="flex items-center gap-2">
                  <select
                    value={tbKey}
                    onChange={(e) => setTbKey(e.target.value as OptionLetter)}
                    className="border border-[var(--border-hairline)] bg-[var(--bg-panel)] px-2 py-1"
                  >
                    <option value="A">KEY: A</option>
                    <option value="B">KEY: B</option>
                    <option value="C">KEY: C</option>
                    <option value="D">KEY: D</option>
                  </select>
                  <Button
                    type="button"
                    disabled={busy || !tbBody.trim() || !tbA.trim() || !tbB.trim() || !tbC.trim() || !tbD.trim()}
                    onClick={() =>
                      void runAction(async () => {
                        const res = await rpc.adminStartTiebreak({
                          team_ids: [
                            boundary_tie.advancing_team.team_id!,
                            boundary_tie.eliminated_team.team_id!,
                          ],
                          body: tbBody.trim(),
                          option_a: tbA.trim(),
                          option_b: tbB.trim(),
                          option_c: tbC.trim(),
                          option_d: tbD.trim(),
                          correct_option: tbKey,
                        });
                        if (res.ok) setShowTiebreakForm(false);
                        return res;
                      }, 'Tiebreaker launched to tied teams.')
                    }
                  >
                    SEND TIEBREAKER
                  </Button>
                </div>
              </div>
            )}
          </div>
        </Panel>
      )}

      <div className="grid grid-cols-1 lg:grid-cols-3 gap-4">
        <Panel
          label="FLOW CONTROL"
          rightSlot={
            <Badge tone={isSelfPaced ? 'amber' : config.auto_advance ? 'green' : 'neutral'}>
              {isSelfPaced ? 'SELF-PACED' : config.auto_advance ? 'AUTO SYNC' : 'MANUAL'}
            </Badge>
          }
        >
          <div className="space-y-2.5">
            {isLobbyStart ? (
              <Button
                type="button"
                fullWidth
                disabled={busy}
                onClick={() => void runAction(() => rpc.adminStartRound(), 'Round started!')}
                className="min-h-[52px]"
              >
                START ROUND
              </Button>
            ) : (
              <Button
                type="button"
                fullWidth
                variant={config.paused ? 'safe' : 'primary'}
                disabled={busy || !isRunningRound}
                onClick={() => void runAction(() => rpc.adminSetPause(!config.paused))}
                className="min-h-[52px]"
              >
                {config.paused ? 'RESUME FLOW' : 'PAUSE FLOW'}
              </Button>
            )}

            {canOpenManualNext && (
              <Button
                type="button"
                fullWidth
                variant="secondary"
                disabled={busy}
                onClick={() =>
                  void runAction(() => rpc.adminOpenQuestion(nextQNo, config.current_question_no))
                }
              >
                MANUAL NEXT: OPEN Q{nextQNo}
              </Button>
            )}

            <div className="grid grid-cols-2 gap-2">
              <Button
                type="button"
                variant="secondary"
                disabled={busy || !canExtendOrEnd}
                onClick={() => void runAction(() => rpc.adminExtend(15))}
              >
                +15 s (ALL)
              </Button>
              <Button
                type="button"
                variant="secondary"
                disabled={busy || !canExtendOrEnd}
                onClick={() => void runAction(() => rpc.adminExtend(30))}
              >
                +30 s (ALL)
              </Button>
            </div>
            <div className="grid grid-cols-2 gap-2">
              {isSelfPaced ? (
                <Button
                  type="button"
                  variant="danger"
                  disabled={busy || !isRunningRound}
                  className="col-span-2"
                  onClick={() =>
                    setConfirmState({
                      title: 'END ROUND NOW?',
                      message:
                        'Ends the self-paced round immediately and marks unanswered questions as 0. Type END to confirm.',
                      requireText: 'END',
                      danger: true,
                      action: () => rpc.adminEndRoundNow(),
                    })
                  }
                >
                  END ROUND NOW
                </Button>
              ) : (
                <>
                  <Button
                    type="button"
                    variant="danger"
                    disabled={busy || !canExtendOrEnd}
                    onClick={() =>
                      setConfirmState({
                        title: 'END QUESTION NOW?',
                        message:
                          'Closes the current question immediately. Type END to confirm.',
                        requireText: 'END',
                        danger: true,
                        action: () => rpc.adminEndQuestion(),
                      })
                    }
                  >
                    END NOW
                  </Button>
                  <Button
                    type="button"
                    variant="danger"
                    disabled={busy || !isRunningRound}
                    onClick={() =>
                      setConfirmState({
                        title: 'SKIP TO NEXT NOW?',
                        message:
                          'Advances immediately to the next phase/question. Use only if the auto-flow stalled.',
                        danger: true,
                        action: () => rpc.adminSkipToNext(),
                      })
                    }
                  >
                    SKIP TO NEXT
                  </Button>
                </>
              )}
            </div>
          </div>
        </Panel>

        <Panel label="LIVE TELEMETRY">
          <div className="grid grid-cols-2 gap-4">
            <Stat
              label="UNITS ONLINE"
              value={`${onlineTeams.length}/${activeTeams.length}`}
              accent="amber"
              sub={`Offline: ${activeTeams.length - onlineTeams.length}`}
            />
            {isSelfPaced ? (
              <Stat
                label="UNITS FINISHED"
                value={`${finishedCount}/${activeTeams.length}`}
                accent="green"
                sub={`${finishedCount} of ${activeTeams.length} teams finished`}
              />
            ) : (
              <Stat
                label="LOCKED IN"
                value={`${lockedCount}/${activeTeams.length}`}
                accent="green"
                sub={`Not locked: ${not_locked_teams.length}`}
              />
            )}
          </div>
          {isSelfPaced && activeTeams.length > 0 && (
            <div className="mt-3 pt-3 border-t border-[var(--border-hairline)] space-y-1">
              <div className="flex justify-between font-mono-tech text-[10px] text-[var(--text-muted)]">
                <span>OVERALL ROUND PROGRESS</span>
                <span>{Math.round((finishedCount / activeTeams.length) * 100)}%</span>
              </div>
              <div className="h-2 bg-[var(--bg-console)] border border-[var(--border-hairline)]">
                <div
                  className="h-full bg-[var(--accent-green)] transition-all duration-300"
                  style={{ width: `${Math.round((finishedCount / activeTeams.length) * 100)}%` }}
                />
              </div>
            </div>
          )}
          {!isSelfPaced && config.current_question_no > 0 && not_locked_teams.length > 0 && (
            <div className="mt-3 pt-3 border-t border-[var(--border-hairline)]">
              <p className="font-mono-tech text-[10px] uppercase text-[var(--text-muted)] mb-1.5">
                PENDING LOCKS:
              </p>
              <div className="flex flex-wrap gap-1 max-h-20 overflow-y-auto">
                {not_locked_teams.map((name) => (
                  <Badge key={name} tone="neutral">
                    {name}
                  </Badge>
                ))}
              </div>
            </div>
          )}
        </Panel>

        <Panel label="MODE & SCORING SETTINGS">
          <div className="space-y-2.5">
            <div className="grid grid-cols-2 gap-2 font-mono-tech text-xs">
              <label className="space-y-1">
                <span className="text-[10px] text-[var(--text-muted)]">FLOW MODE</span>
                <select
                  disabled={!isLobbyStart || busy}
                  value={config.flow_mode ?? 'self_paced'}
                  onChange={(e) =>
                    void runAction(() =>
                      rpc.adminUpdateScoringAndMode({
                        flow_mode: e.target.value as 'self_paced' | 'synced',
                      })
                    )
                  }
                  className="w-full border border-[var(--border-hairline)] bg-[var(--bg-console)] px-2 py-1.5 text-xs disabled:opacity-50"
                >
                  <option value="self_paced">self_paced</option>
                  <option value="synced">synced</option>
                </select>
              </label>
              <label className="space-y-1">
                <span className="text-[10px] text-[var(--text-muted)]">SCORING MODE</span>
                <select
                  disabled={!isLobbyStart || busy}
                  value={config.scoring_mode ?? 'speed'}
                  onChange={(e) =>
                    void runAction(() =>
                      rpc.adminUpdateScoringAndMode({
                        scoring_mode: e.target.value as 'speed' | 'flat',
                      })
                    )
                  }
                  className="w-full border border-[var(--border-hairline)] bg-[var(--bg-console)] px-2 py-1.5 text-xs disabled:opacity-50"
                >
                  <option value="speed">speed (500–1000)</option>
                  <option value="flat">flat (10 pts)</option>
                </select>
              </label>
            </div>
            <p className="font-mono-tech text-[10px] text-[var(--accent-amber)]">
              Speed example: 10 s = 917 pts, 40 s = 667 pts
            </p>
            <div className="grid grid-cols-3 gap-2 font-mono-tech text-[10px]">
              <label className="space-y-1">
                <span className="text-[var(--text-muted)]">BASE PTS</span>
                <input
                  type="number"
                  disabled={!isLobbyStart}
                  value={basePtsInput}
                  onChange={(e) => setBasePtsInput(Number(e.target.value))}
                  className="w-full border border-[var(--border-hairline)] bg-[var(--bg-console)] px-2 py-1 text-xs disabled:opacity-50"
                />
              </label>
              <label className="space-y-1">
                <span className="text-[var(--text-muted)]">BONUS MAX</span>
                <input
                  type="number"
                  disabled={!isLobbyStart}
                  value={bonusMaxInput}
                  onChange={(e) => setBonusMaxInput(Number(e.target.value))}
                  className="w-full border border-[var(--border-hairline)] bg-[var(--bg-console)] px-2 py-1 text-xs disabled:opacity-50"
                />
              </label>
              <label className="space-y-1">
                <span className="text-[var(--text-muted)]">WINDOW (M)</span>
                <input
                  type="number"
                  min={10}
                  max={60}
                  value={windowMinInput}
                  onChange={(e) => setWindowMinInput(Number(e.target.value))}
                  className="w-full border border-[var(--border-hairline)] bg-[var(--bg-console)] px-2 py-1 text-xs"
                />
              </label>
            </div>
            <Button
              type="button"
              fullWidth
              variant="secondary"
              disabled={busy}
              onClick={() =>
                void runAction(() =>
                  rpc.adminUpdateScoringAndMode({
                    base_points: isLobbyStart ? basePtsInput : undefined,
                    speed_bonus_max: isLobbyStart ? bonusMaxInput : undefined,
                    round_window_minutes: windowMinInput,
                  })
                )
              }
              className="min-h-[34px] py-1"
            >
              SAVE SCORING / WINDOW
            </Button>
            <label className="flex items-center justify-between font-mono-tech text-xs cursor-pointer">
              <span>SHOW LEADERBOARD DURING ROUND</span>
              <input
                type="checkbox"
                checked={Boolean(config.show_leaderboard_during_round)}
                onChange={(e) =>
                  void runAction(() =>
                    rpc.adminUpdateScoringAndMode({
                      show_leaderboard_during_round: e.target.checked,
                    })
                  )
                }
                className="w-4 h-4 accent-[var(--accent-amber)]"
              />
            </label>
            {!isSelfPaced && (
              <>
                <div className="grid grid-cols-3 gap-2 pt-1 font-mono-tech text-[10px]">
                  <label className="space-y-1">
                    <span className="text-[var(--text-muted)]">REVEAL</span>
                    <input
                      type="number"
                      min={3}
                      max={30}
                      value={revealInput}
                      onChange={(e) => setRevealInput(Number(e.target.value))}
                      className="w-full border border-[var(--border-hairline)] bg-[var(--bg-console)] px-2 py-1 text-xs"
                    />
                  </label>
                  <label className="space-y-1">
                    <span className="text-[var(--text-muted)]">GAP</span>
                    <input
                      type="number"
                      min={2}
                      max={15}
                      value={gapInput}
                      onChange={(e) => setGapInput(Number(e.target.value))}
                      className="w-full border border-[var(--border-hairline)] bg-[var(--bg-console)] px-2 py-1 text-xs"
                    />
                  </label>
                  <label className="space-y-1">
                    <span className="text-[var(--text-muted)]">MIN OPEN</span>
                    <input
                      type="number"
                      min={5}
                      max={30}
                      value={minOpenInput}
                      onChange={(e) => setMinOpenInput(Number(e.target.value))}
                      className="w-full border border-[var(--border-hairline)] bg-[var(--bg-console)] px-2 py-1 text-xs"
                    />
                  </label>
                </div>
                <Button
                  type="button"
                  fullWidth
                  variant="secondary"
                  disabled={busy}
                  onClick={() =>
                    void runAction(() =>
                      rpc.adminUpdateFlowSettings({
                        reveal_seconds: revealInput,
                        gap_seconds: gapInput,
                        min_open_seconds: minOpenInput,
                      })
                    )
                  }
                  className="min-h-[34px] py-1"
                >
                  SAVE SYNCED TIMINGS
                </Button>
              </>
            )}
            <div className="flex items-center justify-between gap-2 font-mono-tech text-xs pt-1 border-t border-[var(--border-hairline)]">
              <span>DURATION / ELIM</span>
              <div className="flex gap-1.5">
                <input
                  type="number"
                  min={10}
                  max={600}
                  value={durationInput}
                  onChange={(e) => setDurationInput(Number(e.target.value))}
                  className="w-16 border border-[var(--border-hairline)] bg-[var(--bg-console)] px-2 py-1 text-xs"
                />
                <input
                  type="number"
                  min={0}
                  max={100}
                  value={elimInput}
                  onChange={(e) => setElimInput(Number(e.target.value))}
                  className="w-14 border border-[var(--border-hairline)] bg-[var(--bg-console)] px-2 py-1 text-xs"
                />
                <Button
                  type="button"
                  variant="secondary"
                  disabled={busy}
                  onClick={() =>
                    void runAction(() =>
                      rpc.adminSetOption({ duration_s: durationInput, eliminate_count: elimInput })
                    )
                  }
                  className="min-h-[34px] py-1 px-2.5"
                >
                  SAVE
                </Button>
              </div>
            </div>
          </div>
        </Panel>
      </div>

      {current_question && (
        <Panel
          label={`HOST SCENARIO PREVIEW // Q${String(current_question.question_no).padStart(2, '0')}`}
          rightSlot={<Badge tone="green">KEY: {current_question.correct_option}</Badge>}
        >
          <p className="text-base font-semibold mb-3">{current_question.body}</p>
          <div className="grid grid-cols-1 sm:grid-cols-2 gap-2 text-xs font-mono-tech">
            {(['A', 'B', 'C', 'D'] as const).map((opt) => {
              const field = `option_${opt.toLowerCase()}` as keyof typeof current_question;
              const isKey = current_question.correct_option === opt;
              return (
                <div
                  key={opt}
                  className={`p-2.5 border ${
                    isKey
                      ? 'border-[var(--accent-green)] bg-[var(--accent-green)]/12 text-[var(--accent-green)] font-bold'
                      : 'border-[var(--border-hairline)] bg-[var(--bg-console)] text-[var(--text-muted)]'
                  }`}
                >
                  {opt}. {String(current_question[field])}
                </div>
              );
            })}
          </div>
        </Panel>
      )}

      <div className="grid grid-cols-1 lg:grid-cols-2 gap-4">
        <Panel
          label="LEADERBOARD"
          rightSlot={
            <label className="flex items-center gap-1.5 font-mono-tech text-[11px] text-[var(--text-muted)]">
              <input
                type="checkbox"
                checked={includeTestExport}
                onChange={(e) => setIncludeTestExport(e.target.checked)}
                className="accent-[var(--accent-amber)]"
              />
              INCLUDE TEST
            </label>
          }
        >
          <div className="space-y-3">
            <Table headers={['RANK', 'TEAM', 'PTS', 'STATUS']} maxHeightClass="max-h-64">
              {sortedLeaderboard.map((t) => (
                <tr key={t.id}>
                  <td className="px-3 py-2 font-bold text-[var(--accent-amber)]">
                    #{t.rank ?? '-'}
                  </td>
                  <td className="px-3 py-2 font-bold">{t.team_name}</td>
                  <td className="px-3 py-2 tabular-nums">{t.points}</td>
                  <td className="px-3 py-2">
                    <Badge tone={t.online ? 'green' : 'neutral'}>
                      {t.online ? 'ONLINE' : 'OFFLINE'}
                    </Badge>
                  </td>
                </tr>
              ))}
            </Table>
            <div className="grid grid-cols-2 sm:grid-cols-3 gap-2">
              <Button type="button" variant="secondary" onClick={() => void handleExportLeaderboard()}>
                CSV: BOARD
              </Button>
              <Button type="button" variant="secondary" onClick={() => void handleExportAnswers()}>
                CSV: ANSWERS
              </Button>
              <Button type="button" variant="secondary" onClick={() => void handleExportLog()}>
                CSV: LOG
              </Button>
              <Button type="button" variant="secondary" onClick={() => handleExportQualified()}>
                CSV: QUALIFIED
              </Button>
              <Button type="button" variant="secondary" onClick={() => void handleBackupEverything()}>
                JSON: BACKUP
              </Button>
              <Button type="button" variant="secondary" onClick={() => handlePrintFinalSheet()}>
                PRINT: RESULTS
              </Button>
              <Button
                type="button"
                variant="secondary"
                disabled={busy}
                onClick={() =>
                  void runAction(() => rpc.adminCreateSnapshot('Host manual snapshot'), 'Snapshot saved.')
                }
              >
                SNAPSHOT NOW
              </Button>
            </div>
          </div>
        </Panel>

        <Panel label="DANGER ZONE" className="border-[var(--accent-red)]/60">
          <div className="space-y-2.5">
            {isSelfPaced && (
              <Button
                type="button"
                fullWidth
                variant="safe"
                disabled={busy || !canOpenResults}
                onClick={() =>
                  void runAction(() => rpc.adminOpenResults(), 'Results opened to teams.')
                }
              >
                OPEN RESULTS TO TEAMS
              </Button>
            )}
            <Button
              type="button"
              fullWidth
              variant="danger"
              disabled={busy || !canFinish}
              onClick={() =>
                setConfirmState({
                  title: 'FINISH QUIZ?',
                  message: `Finalizes scores and marks bottom ${config.eliminate_count} active teams as eliminated. Type END to confirm.`,
                  requireText: 'END',
                  danger: true,
                  action: () => rpc.adminFinish(),
                })
              }
            >
              FINISH QUIZ (LOCK FINAL RANKS)
            </Button>
            <Button
              type="button"
              fullWidth
              variant="primary"
              disabled={busy || !canReveal}
              onClick={() =>
                setConfirmState({
                  title: 'REVEAL ELIMINATIONS?',
                  message:
                    'All teams and the projector screen will immediately see who advances and who is eliminated.',
                  action: () => rpc.adminRevealFinal(),
                })
              }
            >
              REVEAL ELIMINATIONS
            </Button>
            <Button
              type="button"
              fullWidth
              variant="danger"
              disabled={busy}
              onClick={() => {
                const isLive = config.status !== 'lobby' || config.final_revealed;
                const reqWord = isLive ? 'RESET LIVE EVENT' : 'RESET';
                setConfirmState({
                  title: 'RESET EVENT DATA',
                  message: isLive
                    ? 'LIVE EVENT PROTECTION: Pause or finish the event first. Deletes ALL answers, scores, and round logs, and resets teams to LOBBY. Type RESET LIVE EVENT to confirm.'
                    : 'Deletes ALL answers, scores, and round logs, and resets all teams back to LOBBY. Teams and questions are kept. Type RESET to confirm.',
                  confirmLabel: 'RESET EVENT',
                  submittingLabel: 'RESETTING...',
                  successMessage: 'Event reset to LOBBY',
                  requireText: reqWord,
                  danger: true,
                  action: () => rpc.adminResetEvent(reqWord),
                });
              }}
            >
              RESET EVENT ({config.status !== 'lobby' || config.final_revealed ? 'LIVE GUARD' : 'REHEARSAL'})
            </Button>
            <Button
              type="button"
              fullWidth
              variant="danger"
              disabled={busy}
              onClick={() =>
                setConfirmState({
                  title: 'PURGE ALL EVENT DATA (POST-EVENT)',
                  message:
                    'Permanently deletes ALL answers, progress, snapshots, adjustments, announcements, client errors, and non-staff logs. Type PURGE to confirm.',
                  confirmLabel: 'PURGE DATA',
                  submittingLabel: 'PURGING...',
                  successMessage: 'Event data purged.',
                  requireText: 'PURGE',
                  danger: true,
                  action: () => rpc.adminPurgeEventData('PURGE'),
                })
              }
            >
              PURGE EVENT DATA
            </Button>
          </div>
        </Panel>
      </div>

      <AdminIntegrityPanel
        teams={teams}
        announcement={data.announcement}
        practiceActive={Boolean(config.practice_active)}
        recentLog={data.recent_log ?? []}
        busy={busy}
        onRunAction={runAction}
      />

      <ConfirmDialog
        open={Boolean(confirmState)}
        title={confirmState?.title || ''}
        message={confirmState?.message || ''}
        confirmLabel={confirmState?.confirmLabel}
        submittingLabel={confirmState?.submittingLabel}
        requireText={confirmState?.requireText}
        danger={confirmState?.danger}
        onCancel={() => setConfirmState(null)}
        onConfirm={async () => {
          if (confirmState) {
            await runModalAction(confirmState.action, confirmState.successMessage);
          }
        }}
      />
    </div>
  );
}
