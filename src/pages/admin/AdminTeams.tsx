import { useState, type ChangeEvent, type FormEvent } from 'react';
import { Badge, Button, ConfirmDialog, Panel, Table, Toast } from '../../components/ui';
import { parseTeamsCsv } from '../../lib/csv';
import { formatRpcException } from '../../lib/errors';
import { rpc } from '../../lib/rpc';
import { sharedServerClock } from '../../lib/time';
import type { AdminTeamRow, FlowMode } from '../../lib/types';

interface AdminTeamsProps {
  role?: 'admin' | 'volunteer';
  flowMode?: FlowMode;
  teams: AdminTeamRow[];
  notLockedTeams: string[];
  currentQuestionNo: number;
  onRefresh: () => Promise<void>;
}

export function AdminTeams({
  role = 'admin',
  flowMode = 'self_paced',
  teams,
  notLockedTeams,
  currentQuestionNo,
  onRefresh,
}: AdminTeamsProps) {
  const isAdmin = role === 'admin';
  const [name, setName] = useState('');
  const [members, setMembers] = useState('');
  const [search, setSearch] = useState('');
  const [csvPreview, setCsvPreview] = useState<Array<{
    team_name: string;
    members: string;
    college?: string;
    phone?: string;
  }> | null>(null);
  const [editingTeam, setEditingTeam] = useState<AdminTeamRow | null>(null);
  const [editName, setEditName] = useState('');
  const [editMembers, setEditMembers] = useState('');
  const [editCollege, setEditCollege] = useState('');
  const [editPhone, setEditPhone] = useState('');
  const [confirmState, setConfirmState] = useState<{
    title: string;
    message: string;
    confirmLabel?: string;
    requireText?: string;
    danger?: boolean;
    successText: string;
    action: () => Promise<{ ok?: boolean; error?: string; team_code?: string }>;
  } | null>(null);
  const [msg, setMsg] = useState<{ tone: 'green' | 'red'; text: string } | null>(null);
  const [busy, setBusy] = useState(false);

  const notLockedSet = new Set(notLockedTeams);
  const activeTeams = teams.filter((t) => t.status === 'active' && !t.is_test);
  const checkedInCount = activeTeams.filter((t) => t.checked_in).length;
  const filtered = teams.filter(
    (t) =>
      t.team_name.toLowerCase().includes(search.toLowerCase()) ||
      t.team_code.toLowerCase().includes(search.toLowerCase()) ||
      (t.members ?? '').toLowerCase().includes(search.toLowerCase())
  );

  const handleCreate = async (e: FormEvent) => {
    e.preventDefault();
    if (!name.trim()) return;
    setBusy(true);
    setMsg(null);
    try {
      const res = await rpc.adminCreateTeam(name, members);
      if (res.ok) {
        setMsg({ tone: 'green', text: `Created team "${name.trim()}" (${res.team_code})` });
        setName('');
        setMembers('');
        await onRefresh();
      } else {
        setMsg({ tone: 'red', text: `Error: ${res.error}` });
      }
    } catch (err) {
      const f = formatRpcException(err, 'Failed to create team.');
      setMsg({ tone: 'red', text: f.detail ? `${f.message} (Details: ${f.detail})` : f.message });
    } finally {
      setBusy(false);
    }
  };

  const handleCsvSelect = async (e: ChangeEvent<HTMLInputElement>) => {
    const file = e.target.files?.[0];
    if (!file) return;
    setMsg(null);
    try {
      const text = await file.text();
      const parsed = parseTeamsCsv(text);
      if (parsed.errors.length > 0) {
        setMsg({ tone: 'red', text: `CSV errors: ${parsed.errors.slice(0, 3).join('; ')}` });
        setCsvPreview(null);
        return;
      }
      setCsvPreview(parsed.rows);
    } catch (err) {
      setMsg({ tone: 'red', text: err instanceof Error ? err.message : 'Failed to parse CSV' });
      setCsvPreview(null);
    } finally {
      e.target.value = '';
    }
  };

  const handleCsvConfirmImport = async () => {
    if (!csvPreview || csvPreview.length === 0) return;
    setBusy(true);
    setMsg(null);
    try {
      const res = await rpc.adminImportTeams(csvPreview);
      if (res.ok) {
        setMsg({ tone: 'green', text: `Imported ${res.created} teams.` });
        setCsvPreview(null);
        await onRefresh();
      } else {
        setMsg({ tone: 'red', text: `Import failed: ${res.error}` });
      }
    } catch (err) {
      const f = formatRpcException(err, 'Failed to import CSV.');
      setMsg({ tone: 'red', text: f.detail ? `${f.message} (Details: ${f.detail})` : f.message });
    } finally {
      setBusy(false);
    }
  };

  const runTeamAction = async (
    fn: () => Promise<{ ok?: boolean; error?: string; team_code?: string }>,
    successMsg?: string
  ) => {
    setBusy(true);
    setMsg(null);
    try {
      const res = await fn();
      if (!res.ok) setMsg({ tone: 'red', text: `Error: ${res.error}` });
      else if (res.team_code) setMsg({ tone: 'green', text: `New code: ${res.team_code}` });
      else if (successMsg) setMsg({ tone: 'green', text: successMsg });
      await onRefresh();
    } catch (err) {
      const f = formatRpcException(err, 'Action failed.');
      setMsg({ tone: 'red', text: f.detail ? `${f.message} (Details: ${f.detail})` : f.message });
    } finally {
      setBusy(false);
    }
  };

  const handleEditSave = async (e: FormEvent) => {
    e.preventDefault();
    if (!editingTeam || !editName.trim()) return;
    setBusy(true);
    setMsg(null);
    try {
      const res = await rpc.adminUpdateTeam(
        editingTeam.id,
        editName.trim(),
        editMembers.trim() || undefined,
        editCollege.trim() || undefined,
        editPhone.trim() || undefined
      );
      if (res.ok) {
        setMsg({ tone: 'green', text: `Updated team "${editName.trim()}".` });
        setEditingTeam(null);
        await onRefresh();
      } else {
        setMsg({ tone: 'red', text: `Update failed: ${res.error}` });
      }
    } catch (err) {
      const f = formatRpcException(err, 'Failed to update team.');
      setMsg({ tone: 'red', text: f.detail ? `${f.message} (Details: ${f.detail})` : f.message });
    } finally {
      setBusy(false);
    }
  };

  const tableHeaders = isAdmin
    ? ['RANK', 'TEAM', 'CODE', 'CHECK-IN', 'PROGRESS', 'Q-TIME', 'ONLINE', 'FOCUS', 'PTS', 'ACTIONS']
    : ['TEAM', 'CODE', 'CHECK-IN', 'PROGRESS', 'ONLINE', 'ACTIONS'];

  return (
    <div className="space-y-4">
      {msg && <Toast tone={msg.tone} message={msg.text} />}

      {isAdmin && editingTeam && (
        <Panel
          label={`EDIT TEAM // ${editingTeam.team_code}`}
          rightSlot={
            <Button size="sm" variant="secondary" onClick={() => setEditingTeam(null)}>
              CANCEL
            </Button>
          }
        >
          <form onSubmit={handleEditSave} className="grid grid-cols-1 sm:grid-cols-4 gap-3">
            <input
              type="text"
              required
              maxLength={80}
              value={editName}
              onChange={(e) => setEditName(e.target.value)}
              placeholder="Team Name"
              className="border border-[var(--border-hairline)] bg-[var(--bg-console)] px-3 py-2 text-xs"
            />
            <input
              type="text"
              value={editMembers}
              onChange={(e) => setEditMembers(e.target.value)}
              placeholder="Members"
              className="border border-[var(--border-hairline)] bg-[var(--bg-console)] px-3 py-2 text-xs"
            />
            <input
              type="text"
              value={editCollege}
              onChange={(e) => setEditCollege(e.target.value)}
              placeholder="College (optional)"
              className="border border-[var(--border-hairline)] bg-[var(--bg-console)] px-3 py-2 text-xs"
            />
            <div className="flex gap-2">
              <input
                type="text"
                value={editPhone}
                onChange={(e) => setEditPhone(e.target.value)}
                placeholder="Phone (optional)"
                className="flex-1 border border-[var(--border-hairline)] bg-[var(--bg-console)] px-3 py-2 text-xs"
              />
              <Button type="submit" size="sm" disabled={busy}>
                SAVE
              </Button>
            </div>
          </form>
        </Panel>
      )}

      {isAdmin && (
        <div className="grid grid-cols-1 md:grid-cols-2 gap-4">
          <Panel label="ADD SINGLE TEAM">
            <form onSubmit={handleCreate} className="space-y-3">
              <input
                type="text"
                required
                maxLength={80}
                value={name}
                onChange={(e) => setName(e.target.value)}
                placeholder="Team Name"
                className="w-full border border-[var(--border-hairline)] bg-[var(--bg-console)] px-3 py-2.5 text-sm"
              />
              <input
                type="text"
                value={members}
                onChange={(e) => setMembers(e.target.value)}
                placeholder="Members (optional)"
                className="w-full border border-[var(--border-hairline)] bg-[var(--bg-console)] px-3 py-2.5 text-sm"
              />
              <Button type="submit" fullWidth disabled={busy}>
                CREATE TEAM
              </Button>
            </form>
          </Panel>

          <Panel label="IMPORT TEAMS CSV">
            <div className="space-y-3">
              <p className="font-mono-tech text-xs text-[var(--text-muted)]">
                Header: <code>team_name,member1,member2,member3,college,phone</code> or{' '}
                <code>team_name,members</code> (max 1 MB).
              </p>
              <input
                type="file"
                accept=".csv,text/csv"
                disabled={busy}
                onChange={(e) => void handleCsvSelect(e)}
                className="block w-full text-xs font-mono-tech file:mr-3 file:py-2.5 file:px-3 file:border file:border-[var(--accent-amber)] file:bg-[var(--accent-amber)] file:text-[var(--bg-console)] file:font-bold file:uppercase"
              />
              {csvPreview && (
                <div className="border border-[var(--border-hairline)] bg-[var(--bg-console)] p-3 space-y-2">
                  <div className="flex items-center justify-between">
                    <span className="font-mono-tech text-xs font-bold text-[var(--accent-amber)]">
                      PREVIEW: {csvPreview.length} TEAMS READY
                    </span>
                    <div className="flex gap-2">
                      <Button
                        size="sm"
                        variant="primary"
                        disabled={busy}
                        onClick={() => void handleCsvConfirmImport()}
                      >
                        CONFIRM IMPORT
                      </Button>
                      <Button
                        size="sm"
                        variant="secondary"
                        disabled={busy}
                        onClick={() => setCsvPreview(null)}
                      >
                        CANCEL
                      </Button>
                    </div>
                  </div>
                  <div className="max-h-36 overflow-y-auto text-xs font-mono-tech space-y-1">
                    {csvPreview.slice(0, 15).map((r, i) => (
                      <div
                        key={i}
                        className="flex justify-between border-b border-[var(--border-hairline)] py-0.5"
                      >
                        <span className="font-bold text-[var(--text-primary)]">{r.team_name}</span>
                        <span className="text-[var(--text-muted)] truncate max-w-[220px]">
                          {r.members || '—'}
                        </span>
                      </div>
                    ))}
                    {csvPreview.length > 15 && (
                      <p className="text-[var(--text-muted)]">
                        ...and {csvPreview.length - 15} more
                      </p>
                    )}
                  </div>
                </div>
              )}
            </div>
          </Panel>
        </div>
      )}

      <Panel
        label={`TEAMS ROSTER (${filtered.length}) // CHECKED IN ${checkedInCount} / ${activeTeams.length}`}
        rightSlot={
          <input
            type="search"
            value={search}
            onChange={(e) => setSearch(e.target.value)}
            placeholder="Search name, code, members..."
            className="border border-[var(--border-hairline)] bg-[var(--bg-console)] px-2.5 py-1 text-xs font-mono-tech"
          />
        }
      >
        <Table headers={tableHeaders}>
          {filtered.length === 0 ? (
            <tr>
              <td
                colSpan={tableHeaders.length}
                className="px-4 py-6 text-center font-mono-tech text-xs text-[var(--text-muted)]"
              >
                No matching teams found.
              </td>
            </tr>
          ) : (
            filtered.map((t) => {
              const remS = t.question_ends_at
                ? Math.max(0, Math.ceil(sharedServerClock.getRemainingMs(t.question_ends_at) / 1000))
                : null;
              const progLabel =
                flowMode === 'self_paced'
                  ? t.progress_status === 'finished'
                    ? 'FINISHED'
                    : t.progress_status === 'timed_out'
                    ? 'TIMED OUT'
                    : t.progress_status === 'in_progress'
                    ? `Q ${t.current_index ?? 1} / 15`
                    : 'NOT STARTED'
                  : currentQuestionNo > 0 && t.status === 'active' && !t.is_test
                  ? notLockedSet.has(t.team_name)
                    ? `Q${currentQuestionNo} PENDING`
                    : `Q${currentQuestionNo} LOCKED`
                  : 'STANDBY';
              return (
                <tr key={t.id} className={t.status === 'removed' ? 'opacity-45' : ''}>
                  {isAdmin && (
                    <td className="px-3 py-2.5 font-bold text-[var(--accent-amber)]">
                      {t.rank ?? '-'}
                    </td>
                  )}
                  <td className="px-3 py-2.5">
                    <div className="font-bold">
                      {t.team_name}{' '}
                      {t.is_test && <Badge tone="neutral">TEST</Badge>}
                      {t.stuck && <Badge tone="red">STUCK</Badge>}
                    </div>
                    {t.members && (
                      <div className="text-[11px] text-[var(--text-muted)] font-mono-tech">
                        {t.members}
                      </div>
                    )}
                  </td>
                  <td className="px-3 py-2.5 font-bold tracking-widest">{t.team_code}</td>
                  <td className="px-3 py-2.5">
                    <button
                      type="button"
                      disabled={busy}
                      onClick={() =>
                        void runTeamAction(
                          () => rpc.staffCheckInTeam(t.id, !t.checked_in),
                          `${t.team_name} check-in updated.`
                        )
                      }
                      className={`px-2 py-1 border text-[10px] font-bold uppercase ${
                        t.checked_in
                          ? 'border-[var(--accent-green)] bg-[var(--accent-green)]/15 text-[var(--accent-green)]'
                          : 'border-[var(--border-hairline)] text-[var(--text-muted)] hover:border-[var(--accent-amber)]'
                      }`}
                    >
                      {t.checked_in ? 'CHECKED IN' : 'CHECK IN'}
                    </button>
                  </td>
                  <td className="px-3 py-2.5">
                    <Badge
                      tone={
                        progLabel === 'FINISHED' || progLabel.includes('LOCKED')
                          ? 'green'
                          : progLabel === 'NOT STARTED' || progLabel === 'STANDBY'
                          ? 'neutral'
                          : 'amber'
                      }
                    >
                      {progLabel}
                    </Badge>
                  </td>
                  {isAdmin && (
                    <td className="px-3 py-2.5 tabular-nums text-[var(--text-muted)]">
                      {t.progress_status === 'in_progress' && remS !== null ? `${remS}s` : '—'}
                    </td>
                  )}
                  <td className="px-3 py-2.5">
                    <span className="inline-flex items-center gap-1.5">
                      <span
                        className={`w-2 h-2 rounded-full ${
                          t.status === 'removed'
                            ? 'bg-[var(--accent-red)]'
                            : t.online
                            ? 'bg-[var(--accent-green)]'
                            : 'bg-[var(--text-muted)]'
                        }`}
                      />
                      {t.status === 'removed' ? 'REMOVED' : t.online ? 'ONLINE' : 'OFFLINE'}
                    </span>
                  </td>
                  {isAdmin && (
                    <td className="px-3 py-2.5 font-mono-tech text-xs">
                      {t.tab_leaves > 0
                        ? `left page ${t.tab_leaves}x (${t.focus_loss_seconds ?? 0}s)`
                        : '0'}
                    </td>
                  )}
                  {isAdmin && <td className="px-3 py-2.5 font-bold tabular-nums">{t.points}</td>}
                  <td className="px-3 py-2.5">
                    <div className="flex flex-wrap gap-1">
                      {isAdmin && t.progress_status === 'in_progress' && (
                        <button
                          type="button"
                          disabled={busy}
                          onClick={() => {
                            const reason = window.prompt(
                              `Reason for +30s extension for ${t.team_name}:`,
                              'Device reconnect'
                            );
                            if (reason && reason.trim()) {
                              void runTeamAction(
                                () => rpc.adminExtendTeam(t.id, 30, reason.trim()),
                                `Extended ${t.team_name} by 30s.`
                              );
                            }
                          }}
                          className="px-2 py-1 border border-[var(--accent-amber)] text-[var(--accent-amber)] text-[10px] font-bold uppercase"
                        >
                          +30s
                        </button>
                      )}
                      <button
                        type="button"
                        disabled={busy}
                        onClick={() =>
                          void runTeamAction(
                            () => rpc.staffReleaseSession(t.id),
                            `Session released for ${t.team_name}.`
                          )
                        }
                        className="px-2 py-1 border border-[var(--border-hairline)] bg-[var(--bg-elevated)] text-[10px] font-bold uppercase hover:border-[var(--accent-amber)]"
                      >
                        RELEASE SESSION
                      </button>
                      {isAdmin && (
                        <button
                          type="button"
                          disabled={busy}
                          onClick={() => {
                            setEditingTeam(t);
                            setEditName(t.team_name);
                            setEditMembers(t.members ?? '');
                            setEditCollege(t.college ?? '');
                            setEditPhone(t.phone ?? '');
                          }}
                          className="px-2 py-1 border border-[var(--border-hairline)] bg-[var(--bg-elevated)] text-[10px] font-bold uppercase hover:border-[var(--accent-amber)]"
                        >
                          EDIT
                        </button>
                      )}
                      {isAdmin && (
                        <button
                          type="button"
                          disabled={busy}
                          onClick={() =>
                            setConfirmState({
                              title: `REGENERATE CODE FOR ${t.team_name}?`,
                              message:
                                'Old team code and any active session on their phone will stop working immediately.',
                              confirmLabel: 'REGENERATE',
                              successText: `Generated new code for ${t.team_name}.`,
                              action: () => rpc.adminRegenerateCode(t.id),
                            })
                          }
                          className="px-2 py-1 border border-[var(--border-hairline)] bg-[var(--bg-elevated)] text-[10px] font-bold uppercase hover:border-[var(--accent-amber)]"
                        >
                          NEW CODE
                        </button>
                      )}
                      {isAdmin &&
                        (t.status === 'active' ? (
                          <button
                            type="button"
                            disabled={busy}
                            onClick={() =>
                              setConfirmState({
                                title: `DISABLE TEAM ${t.team_name}?`,
                                message:
                                  'Logs out the device and excludes the team from scoring/ranking. Data is preserved and can be restored later.',
                                confirmLabel: 'DISABLE TEAM',
                                danger: true,
                                successText: `Disabled ${t.team_name}.`,
                                action: () => rpc.adminRemoveTeam(t.id),
                              })
                            }
                            className="px-2 py-1 border border-[var(--accent-red)] text-[var(--accent-red)] text-[10px] font-bold uppercase"
                          >
                            REMOVE
                          </button>
                        ) : (
                          <button
                            type="button"
                            disabled={busy}
                            onClick={() =>
                              void runTeamAction(
                                () => rpc.adminRestoreTeam(t.id),
                                `Restored ${t.team_name}.`
                              )
                            }
                            className="px-2 py-1 border border-[var(--accent-green)] text-[var(--accent-green)] text-[10px] font-bold uppercase"
                          >
                            RESTORE
                          </button>
                        ))}
                    </div>
                  </td>
                </tr>
              );
            })
          )}
        </Table>
      </Panel>

      <ConfirmDialog
        open={Boolean(confirmState)}
        title={confirmState?.title || ''}
        message={confirmState?.message || ''}
        confirmLabel={confirmState?.confirmLabel}
        requireText={confirmState?.requireText}
        danger={confirmState?.danger}
        onCancel={() => setConfirmState(null)}
        onConfirm={async () => {
          if (!confirmState) return;
          const res = await confirmState.action();
          if (!res.ok) {
            throw new Error(res.error || 'Action failed');
          }
          setMsg({
            tone: 'green',
            text: res.team_code ? `New code: ${res.team_code}` : confirmState.successText,
          });
          setConfirmState(null);
          await onRefresh();
        }}
      />
    </div>
  );
}
