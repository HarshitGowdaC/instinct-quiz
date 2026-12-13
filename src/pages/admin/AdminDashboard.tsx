import { useEffect, useState } from 'react';
import { Badge, Button, ConfirmDialog, Panel, Stat, Table, Toast } from '../../components/ui';
import { buildCsv, downloadCsv } from '../../lib/csv';
import { formatRpcException } from '../../lib/errors';
import { rpc } from '../../lib/rpc';
import { calculateSpeedPoints } from '../../lib/scoring';
import type { AdminDashboardResponse, OptionLetter, TiebreakRow } from '../../lib/types';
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
  const [qualificationTarget, setQualificationTarget] = useState('30');
  const [extensionInput, setExtensionInput] = useState('15');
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
  const [tiebreakRows, setTiebreakRows] = useState<TiebreakRow[]>([]);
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

  // Keep editable inputs synced when config resets or updates on server
  useEffect(() => {
    setDurationInput(config.question_duration_s);
    setElimInput(config.eliminate_count);
    setRevealInput(config.reveal_seconds ?? 8);
    setGapInput(config.gap_seconds ?? 4);
    setMinOpenInput(config.min_open_seconds ?? 10);
    setBasePtsInput(config.base_points ?? 500);
    setBonusMaxInput(config.speed_bonus_max ?? 500);
    setWindowMinInput(config.round_window_minutes ?? 20);
  }, [
    config.question_duration_s,
    config.eliminate_count,
    config.reveal_seconds,
    config.gap_seconds,
    config.min_open_seconds,
    config.base_points,
    config.speed_bonus_max,
    config.round_window_minutes,
  ]);

  useEffect(() => {
    if (!config.tiebreak_active) {
      setTiebreakRows([]);
      return;
    }
    void rpc
      .adminGetTiebreakStatus()
      .then((res) => {
        if (res.ok && res.rows) setTiebreakRows(res.rows);
      })
      .catch(() => undefined);
  }, [config.tiebreak_active, data.server_now]);

  const activeTeams = teams.filter((t) => t.status === 'active' && !t.is_test);
  const eligibleCount = activeTeams.length;
  const target = Number(qualificationTarget);
  const extensionSeconds = Number(extensionInput);
  const validExtension = Number.isInteger(extensionSeconds) && extensionSeconds >= 1 && extensionSeconds <= 600;
  const validTarget = Number.isInteger(target) && target > 0 && target <= eligibleCount;
  const savedQualifiers = config.eliminate_count < eligibleCount
    ? eligibleCount - config.eliminate_count
    : eligibleCount;
  const onlineTeams = activeTeams.filter((t) => t.online);
  const lockedCount =
    config.current_question_no > 0 ? Math.max(0, activeTeams.length - not_locked_teams.length) : 0;

  const isSelfPaced = (config.flow_mode ?? 'self_paced') === 'self_paced';
  const finishedCount = activeTeams.filter(
    (t) => t.progress_status === 'finished' || t.progress_status === 'timed_out'
  ).length;
  const isLobbyStart = (config.flow_phase ?? phase) === 'lobby' && config.status === 'lobby';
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
      case 'PAUSE_OR_FINISH_REQUIRED':
        return 'Pause or finish the live event before resetting.';
      case 'ALREADY_STARTED':
        return 'Round has already started.';
      case 'ALREADY_REVEALED':
        return 'Eliminations have already been revealed.';
      case 'INVALID_DURATION':
        return 'Question duration must be between 10 and 600 seconds.';
      case 'ROUND_ALREADY_STARTED':
        return 'Round has already started; setting is locked.';
      case 'ROUND_NOT_ACTIVE':
        return 'No active round is currently running.';
      case 'Q15_NOT_CLOSED':
        return 'Question 15 must be closed before finishing the quiz.';
      case 'NOT_OPEN':
        return 'No question is currently open.';
      case 'NOT_FINISHED':
        return 'Finish the quiz before revealing eliminations.';
      case 'QUESTION_MISSING':
        return 'Questions are not loaded. Import 15 questions first.';
      case 'REASON_REQUIRED':
        return 'A reason is required for this audit action.';
      case 'SYNCED_ONLY':
        return 'Skip to next applies to synced mode only.';
      case 'RATE_LIMITED':
        return 'Rate limit hit. Wait a few seconds and try again.';
      default:
        return code ? `Action failed: ${code}` : 'Unexpected empty server response.';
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
    } catch (err) {
      const f = formatRpcException(err, 'Command failed.');
      setMsg({ tone: 'red', text: f.detail ? `${f.message} (Details: ${f.detail})` : f.message });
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
      const f = formatRpcException(err, 'Action failed.');
      throw new Error(f.detail ? `${f.message} (${f.detail})` : f.message);
    } finally {
      setBusy(false);
    }
  };

  const handleExportLeaderboard = async () => {
    setBusy(true);
    setMsg(null);
    try {
      const res = await rpc.adminExportLeaderboard(includeTestExport);
      if (!res.ok || !res.rows) {
        setMsg({ tone: 'red', text: mapAdminError(res.error) });
        return;
      }
      const rows = (res.rows as Array<Record<string, unknown>>).map((r) => [
        r.rank,
        r.team_name,
        r.points,
        r.total_ms,
        r.eliminated ?? '',
      ]);
      downloadCsv(
        'wayout-leaderboard.csv',
        buildCsv(['rank', 'team_name', 'points', 'total_ms', 'eliminated'], rows)
      );
      setMsg({ tone: 'green', text: 'Leaderboard CSV downloaded.' });
    } catch (err) {
      const f = formatRpcException(err, 'Export failed.');
      setMsg({ tone: 'red', text: f.detail ? `${f.message} (${f.detail})` : f.message });
    } finally {
      setBusy(false);
    }
  };

  const handleExportAnswers = async () => {
    setBusy(true);
    setMsg(null);
    try {
      const res = await rpc.adminExportAnswers(includeTestExport);
      if (!res.ok || !res.rows) {
        setMsg({ tone: 'red', text: mapAdminError(res.error) });
        return;
      }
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
        'wayout-answers.csv',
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
      setMsg({ tone: 'green', text: 'Answers CSV downloaded.' });
    } catch (err) {
      const f = formatRpcException(err, 'Export failed.');
      setMsg({ tone: 'red', text: f.detail ? `${f.message} (${f.detail})` : f.message });
    } finally {
      setBusy(false);
    }
  };

  const handleExportLog = async () => {
    setBusy(true);
    setMsg(null);
    try {
      const res = await rpc.adminExportEventLog();
      if (!res.ok || !res.rows) {
        setMsg({ tone: 'red', text: mapAdminError(res.error) });
        return;
      }
      const rows = (res.rows as Array<Record<string, unknown>>).map((r) => [
        r.id,
        r.at,
        r.actor,
        r.action,
        JSON.stringify(r.detail ?? {}),
      ]);
      downloadCsv(
        'wayout-event-log.csv',
        buildCsv(['id', 'at', 'actor', 'action', 'detail'], rows)
      );
      setMsg({ tone: 'green', text: 'Event log CSV downloaded.' });
    } catch (err) {
      const f = formatRpcException(err, 'Export failed.');
      setMsg({ tone: 'red', text: f.detail ? `${f.message} (${f.detail})` : f.message });
    } finally {
      setBusy(false);
    }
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
      'wayout-round2-qualified.csv',
      buildCsv(['rank', 'team_name', 'members', 'team_code', 'points'], rows)
    );
    setMsg({ tone: 'green', text: `Downloaded ${qualified.length} qualified teams.` });
  };

  const handleBackupEverything = async () => {
    setBusy(true);
    setMsg(null);
    try {
      const [lb, ans, log] = await Promise.all([
        rpc.adminExportLeaderboard(true),
        rpc.adminExportAnswers(true),
        rpc.adminExportEventLog(),
      ]);
      if (!lb.ok || !ans.ok || !log.ok) {
        setMsg({
          tone: 'red',
          text: mapAdminError(lb.error || ans.error || log.error),
        });
        return;
      }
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
      a.download = `wayout-backup-${new Date().toISOString().replace(/[:.]/g, '-')}.json`;
      a.click();
      URL.revokeObjectURL(url);
      setMsg({ tone: 'green', text: 'Full JSON backup downloaded.' });
    } catch (err) {
      const f = formatRpcException(err, 'Failed to generate backup.');
      setMsg({ tone: 'red', text: f.detail ? `${f.message} (${f.detail})` : f.message });
    } finally {
      setBusy(false);
    }
  };

  const handlePrintFinalSheet = () => {
    const win = window.open('', '_blank', 'width=900,height=700');
    if (!win) {
      setMsg({ tone: 'red', text: 'Pop-up blocked. Allow pop-ups to print final results sheet.' });
      return;
    }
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
    win.document.write(`<!doctype html><html><head><title>Instinct · WayOut · FINAL RESULTS</title></head>
      <body style="font-family:sans-serif;padding:24px;color:#000;background:#fff;">
        <h1 style="margin:0 0 4px;">Instinct · WayOut · ROUND 1 — FINAL RESULTS</h1>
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

  const ex10 = calculateSpeedPoints({
    isCorrect: true,
    responseMs: 10_000,
    durationMs: durationInput * 1000,
    scoringMode: config.scoring_mode ?? 'speed',
    basePoints: basePtsInput,
    speedBonusMax: bonusMaxInput,
  });
  const ex40 = calculateSpeedPoints({
    isCorrect: true,
    responseMs: 40_000,
    durationMs: durationInput * 1000,
    scoringMode: config.scoring_mode ?? 'speed',
    basePoints: basePtsInput,
    speedBonusMax: bonusMaxInput,
  });

  return (
    <div className="space-y-4">
      {msg && <Toast tone={msg.tone} message={msg.text} />}

      <Panel label="Round 1 qualification" className="wayout-qualification">
        <div className="grid gap-5 md:grid-cols-[1fr_auto] md:items-end">
          <div>
            <h2 className="font-display text-3xl uppercase">Build the shortlist</h2>
            <p className="mt-2 text-sm text-[var(--text-muted)]">
              WayOut plans for 40 teams and 30 qualifiers. Only active, non-test teams count.
            </p>
            <div className="mt-4 flex flex-wrap gap-x-6 gap-y-2 text-sm" aria-live="polite">
              <span><strong>{eligibleCount}</strong> eligible</span>
              <span><strong>{savedQualifiers}</strong> advance with current settings</span>
              <span><strong>{eligibleCount - savedQualifiers}</strong> eliminated</span>
            </div>
          </div>
          <form
            className="flex flex-wrap items-end gap-2"
            onSubmit={(event) => {
              event.preventDefault();
              if (!validTarget || busy || config.final_revealed) return;
              void runAction(
                () => rpc.adminSetOption({ eliminate_count: eligibleCount - target }),
                `Cutoff saved for ${target} qualifiers from ${eligibleCount} eligible teams.`
              );
            }}
          >
            <label className="grid gap-1 text-xs font-semibold">
              Target qualifiers
              <input
                type="number"
                min={1}
                max={Math.max(1, eligibleCount)}
                value={qualificationTarget}
                onChange={(event) => setQualificationTarget(event.target.value)}
                disabled={busy || config.final_revealed}
                className="h-9 w-32 rounded-md border border-[var(--border-hairline)] bg-[var(--bg-console)] px-3"
              />
            </label>
            <Button type="submit" disabled={busy || config.final_revealed || !validTarget}>
              Apply cutoff
            </Button>
          </form>
        </div>
        <p className="mt-3 text-xs text-[var(--text-muted)]">
          {config.final_revealed
            ? 'The cutoff is locked after the final reveal.'
            : 'The cutoff saves an elimination count. Reapply it if the eligible roster changes before the final reveal.'}
        </p>
      </Panel>

      {config.tiebreak_active && (
        <Panel
          label="TIEBREAKER Q16 ACTIVE // LIVE RESPONSES"
          rightSlot={
            <Button
              type="button"
              size="sm"
              variant="secondary"
              disabled={busy}
              onClick={() => void runAction(() => rpc.adminCloseTiebreak(), 'Tiebreaker closed.')}
            >
              CLOSE TIEBREAKER
            </Button>
          }
          className="border-[var(--accent-amber)]"
        >
          {tiebreakRows.length === 0 ? (
            <p className="font-mono-tech text-xs text-[var(--text-muted)]">
              Waiting for tied teams to lock tiebreaker Q16...
            </p>
          ) : (
            <div className="space-y-1.5 font-mono-tech text-xs">
              {tiebreakRows.map((row) => (
                <div
                  key={row.team_id}
                  className="flex items-center justify-between border border-[var(--border-hairline)] bg-[var(--bg-console)] px-3 py-2"
                >
                  <span className="font-bold">{row.team_name}</span>
                  <div className="flex items-center gap-2">
                    {row.selected_option ? (
                      <>
                        <Badge tone={row.is_correct ? 'green' : 'red'}>
                          {row.selected_option} · {row.is_correct ? 'CORRECT' : 'WRONG'}
                        </Badge>
                        <span className="text-[11px] text-[var(--text-muted)]">
                          {row.submitted_at ? new Date(row.submitted_at).toLocaleTimeString() : ''}
                        </span>
                      </>
                    ) : (
                      <Badge tone="neutral">PENDING</Badge>
                    )}
                  </div>
                </div>
              ))}
            </div>
          )}
        </Panel>
      )}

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
                  void runAction(
                    () =>
                      rpc.adminBoundaryOverride(
                        boundary_tie.advancing_team.team_id!,
                        boundary_tie.eliminated_team.team_id!,
                        reason.trim()
                      ),
                    `Advanced ${boundary_tie.advancing_team.team_name}.`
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
                  void runAction(
                    () =>
                      rpc.adminBoundaryOverride(
                        boundary_tie.eliminated_team.team_id!,
                        boundary_tie.advancing_team.team_id!,
                        reason.trim()
                      ),
                    `Advanced ${boundary_tie.eliminated_team.team_name}.`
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
                  <input
                    value={tbA}
                    onChange={(e) => setTbA(e.target.value)}
                    placeholder="Option A"
                    className="border border-[var(--border-hairline)] bg-[var(--bg-panel)] px-2 py-1"
                  />
                  <input
                    value={tbB}
                    onChange={(e) => setTbB(e.target.value)}
                    placeholder="Option B"
                    className="border border-[var(--border-hairline)] bg-[var(--bg-panel)] px-2 py-1"
                  />
                  <input
                    value={tbC}
                    onChange={(e) => setTbC(e.target.value)}
                    placeholder="Option C"
                    className="border border-[var(--border-hairline)] bg-[var(--bg-panel)] px-2 py-1"
                  />
                  <input
                    value={tbD}
                    onChange={(e) => setTbD(e.target.value)}
                    placeholder="Option D"
                    className="border border-[var(--border-hairline)] bg-[var(--bg-panel)] px-2 py-1"
                  />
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
                    disabled={
                      busy ||
                      !tbBody.trim() ||
                      !tbA.trim() ||
                      !tbB.trim() ||
                      !tbC.trim() ||
                      !tbD.trim()
                    }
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
                        if (res.ok) {
                          setShowTiebreakForm(false);
                          setTbBody('');
                          setTbA('');
                          setTbB('');
                          setTbC('');
                          setTbD('');
                          setTbKey('A');
                        }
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
                onClick={() =>
                  void runAction(
                    () => rpc.adminSetPause(!config.paused),
                    config.paused ? 'Round resumed.' : 'Round paused.'
                  )
                }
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
                  void runAction(
                    () => rpc.adminOpenQuestion(nextQNo, config.current_question_no),
                    `Opened Q${nextQNo}.`
                  )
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
                onClick={() => void runAction(() => rpc.adminExtend(15), 'Added +15s.')}
              >
                +15 s (ALL)
              </Button>
              <Button
                type="button"
                variant="secondary"
                disabled={busy || !canExtendOrEnd}
                onClick={() => void runAction(() => rpc.adminExtend(30), 'Added +30s.')}
              >
                +30 s (ALL)
              </Button>
            </div>
            <form
              className="flex flex-wrap items-end gap-2"
              onSubmit={(event) => {
                event.preventDefault();
                if (!canExtendOrEnd || busy || !validExtension) return;
                void runAction(
                  () => rpc.adminExtend(extensionSeconds),
                  `Added ${extensionSeconds} seconds for all teams.`
                );
              }}
            >
              <label className="grid gap-1 text-xs">
                Custom extension (seconds)
                <input
                  type="number"
                  min={1}
                  max={600}
                  required
                  value={extensionInput}
                  onChange={(event) => setExtensionInput(event.target.value)}
                  disabled={busy || !canExtendOrEnd}
                  className="h-9 rounded-md border border-[var(--border-hairline)] bg-[var(--bg-console)] px-2"
                />
              </label>
              <Button type="submit" variant="secondary" disabled={busy || !canExtendOrEnd || !validExtension}>
                Add time to all
              </Button>
            </form>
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
                      confirmLabel: 'END ROUND',
                      submittingLabel: 'ENDING...',
                      successMessage: 'Round ended.',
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
                        confirmLabel: 'END QUESTION',
                        submittingLabel: 'CLOSING...',
                        successMessage: 'Question closed.',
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
                          'Advances immediately to the next phase/question. Type SKIP to confirm.',
                        confirmLabel: 'SKIP NOW',
                        submittingLabel: 'SKIPPING...',
                        successMessage: 'Skipped to next phase.',
                        requireText: 'SKIP',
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
                  <option value="speed">
                    speed ({basePtsInput}–{basePtsInput + bonusMaxInput})
                  </option>
                  <option value="flat">flat ({basePtsInput} pts)</option>
                </select>
              </label>
            </div>
            <p className="font-mono-tech text-[10px] text-[var(--accent-amber)]">
              Preview ({durationInput}s limit): 10s = {ex10} pts · 40s = {ex40} pts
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
              size="sm"
              fullWidth
              variant="secondary"
              disabled={busy}
              onClick={() =>
                void runAction(
                  () =>
                    rpc.adminUpdateScoringAndMode({
                      base_points: isLobbyStart ? basePtsInput : undefined,
                      speed_bonus_max: isLobbyStart ? bonusMaxInput : undefined,
                      round_window_minutes: windowMinInput,
                    }),
                  'Scoring & window saved.'
                )
              }
            >
              SAVE SCORING / WINDOW
            </Button>

            {isSelfPaced ? (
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
            ) : (
              <>
                <label className="flex items-center justify-between font-mono-tech text-xs cursor-pointer">
                  <span>SHOW LEADERBOARD TO TEAMS</span>
                  <input
                    type="checkbox"
                    checked={Boolean(config.show_leaderboard_to_teams)}
                    onChange={(e) =>
                      void runAction(() =>
                        rpc.adminSetOption({ show_leaderboard: e.target.checked })
                      )
                    }
                    className="w-4 h-4 accent-[var(--accent-amber)]"
                  />
                </label>
                <div className="grid grid-cols-2 gap-2 font-mono-tech text-[11px]">
                  <label className="flex items-center justify-between cursor-pointer">
                    <span>AUTO-ADVANCE</span>
                    <input
                      type="checkbox"
                      checked={Boolean(config.auto_advance)}
                      onChange={(e) =>
                        void runAction(() =>
                          rpc.adminUpdateFlowSettings({ auto_advance: e.target.checked })
                        )
                      }
                      className="w-4 h-4 accent-[var(--accent-amber)]"
                    />
                  </label>
                  <label className="flex items-center justify-between cursor-pointer">
                    <span>EARLY CLOSE</span>
                    <input
                      type="checkbox"
                      checked={Boolean(config.early_close_when_all_locked)}
                      onChange={(e) =>
                        void runAction(() =>
                          rpc.adminUpdateFlowSettings({
                            early_close_when_all_locked: e.target.checked,
                          })
                        )
                      }
                      className="w-4 h-4 accent-[var(--accent-amber)]"
                    />
                  </label>
                </div>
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
                  size="sm"
                  fullWidth
                  variant="secondary"
                  disabled={busy}
                  onClick={() =>
                    void runAction(
                      () =>
                        rpc.adminUpdateFlowSettings({
                          reveal_seconds: revealInput,
                          gap_seconds: gapInput,
                          min_open_seconds: minOpenInput,
                        }),
                      'Synced timings updated.'
                    )
                  }
                >
                  SAVE SYNCED TIMINGS
                </Button>
              </>
            )}

            <div className="flex items-center justify-between gap-2 font-mono-tech text-xs pt-1 border-t border-[var(--border-hairline)]">
              <span title={!isLobbyStart ? 'Duration is locked after round start to preserve speed scoring fairness.' : undefined}>
                DURATION (s) / ELIM
              </span>
              <div className="flex gap-1.5">
                <input
                  type="number"
                  min={10}
                  max={600}
                  disabled={!isLobbyStart || busy}
                  title={!isLobbyStart ? 'Duration locked after round starts' : 'Question duration in seconds (10-600)'}
                  value={durationInput}
                  onChange={(e) => setDurationInput(Number(e.target.value))}
                  className="w-16 border border-[var(--border-hairline)] bg-[var(--bg-console)] px-2 py-1 text-xs disabled:opacity-50"
                />
                <input
                  type="number"
                  min={0}
                  max={100}
                  disabled={config.final_revealed || busy}
                  value={elimInput}
                  onChange={(e) => setElimInput(Number(e.target.value))}
                  className="w-14 border border-[var(--border-hairline)] bg-[var(--bg-console)] px-2 py-1 text-xs disabled:opacity-50"
                />
                <Button
                  type="button"
                  size="sm"
                  variant="secondary"
                  disabled={busy || config.final_revealed}
                  onClick={() =>
                    void runAction(
                      () =>
                        rpc.adminSetOption({
                          duration_s: isLobbyStart ? durationInput : undefined,
                          eliminate_count: elimInput,
                        }),
                      'Duration & eliminate count saved.'
                    )
                  }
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
              {sortedLeaderboard.length === 0 ? (
                <tr>
                  <td
                    colSpan={4}
                    className="px-4 py-6 text-center font-mono-tech text-xs text-[var(--text-muted)]"
                  >
                    No active non-test teams registered yet.
                  </td>
                </tr>
              ) : (
                sortedLeaderboard.map((t) => (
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
                ))
              )}
            </Table>
            <div className="grid grid-cols-2 sm:grid-cols-3 gap-2">
              <Button
                type="button"
                variant="secondary"
                disabled={busy}
                onClick={() => void handleExportLeaderboard()}
              >
                CSV: BOARD
              </Button>
              <Button
                type="button"
                variant="secondary"
                disabled={busy}
                onClick={() => void handleExportAnswers()}
              >
                CSV: ANSWERS
              </Button>
              <Button
                type="button"
                variant="secondary"
                disabled={busy}
                onClick={() => void handleExportLog()}
              >
                CSV: LOG
              </Button>
              <Button
                type="button"
                variant="secondary"
                disabled={busy}
                onClick={() => handleExportQualified()}
              >
                CSV: QUALIFIED
              </Button>
              <Button
                type="button"
                variant="secondary"
                disabled={busy}
                onClick={() => void handleBackupEverything()}
              >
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
                  confirmLabel: 'FINISH QUIZ',
                  submittingLabel: 'FINALIZING...',
                  successMessage: 'Quiz finished and ranks locked.',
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
                    'All teams and the projector screen will immediately see who advances and who is eliminated. Type REVEAL to confirm.',
                  confirmLabel: 'REVEAL ELIMINATIONS',
                  submittingLabel: 'REVEALING...',
                  successMessage: 'Eliminations revealed to teams & projector.',
                  requireText: 'REVEAL',
                  danger: true,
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
                    'Permanently deletes ALL answers, progress, snapshots, adjustments, announcements, client errors, teams, and logs. Type PURGE to confirm.',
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
