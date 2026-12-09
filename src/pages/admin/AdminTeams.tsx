import { useState, type ChangeEvent, type FormEvent } from 'react';
import { Badge, Button, Panel, Table, Toast } from '../../components/ui';
import { parseTeamsCsv } from '../../lib/csv';
import { rpc } from '../../lib/rpc';
import { sharedServerClock } from '../../lib/time';
import type { AdminTeamRow } from '../../lib/types';

interface AdminTeamsProps {
  role?: 'admin' | 'volunteer';
  teams: AdminTeamRow[];
  notLockedTeams: string[];
  currentQuestionNo: number;
  onRefresh: () => Promise<void>;
}

export function AdminTeams({
  role = 'admin',
  teams,
  notLockedTeams,
  currentQuestionNo,
  onRefresh,
}: AdminTeamsProps) {
  const isAdmin = role === 'admin';
  const [name, setName] = useState('');
  const [members, setMembers] = useState('');
  const [search, setSearch] = useState('');
  const [csvPreview, setCsvPreview] = useState<Array<{ team_name: string; members: string; college?: string; phone?: string }> | null>(null);
  const [msg, setMsg] = useState<{ tone: 'green' | 'red'; text: string } | null>(null);
  const [busy, setBusy] = useState(false);

  const notLockedSet = new Set(notLockedTeams);
  const activeTeams = teams.filter((t) => t.status === 'active');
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
      setMsg({ tone: 'red', text: err instanceof Error ? err.message : 'Failed to import CSV' });
    } finally {
      setBusy(false);
    }
  };

  const runTeamAction = async (
    fn: () => Promise<{ ok?: boolean; error?: string; team_code?: string }>
  ) => {
    setBusy(true);
    setMsg(null);
    try {
      const res = await fn();
      if (!res.ok) setMsg({ tone: 'red', text: `Error: ${res.error}` });
      else if (res.team_code) setMsg({ tone: 'green', text: `New code: ${res.team_code}` });
      await onRefresh();
    } finally {
      setBusy(false);
    }
  };

  return (
    <div className="space-y-4">
      {msg && <Toast tone={msg.tone} message={msg.text} />}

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
                Header: <code>team_name,member1,member2,member3,college,phone</code> or <code>team_name,members</code> (max 1 MB).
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
                      <Button className="!px-2.5 !py-1.5 !text-xs" variant="primary" disabled={busy} onClick={() => void handleCsvConfirmImport()}>
                        CONFIRM IMPORT
                      </Button>
                      <Button className="!px-2.5 !py-1.5 !text-xs" variant="secondary" disabled={busy} onClick={() => setCsvPreview(null)}>
                        CANCEL
                      </Button>
                    </div>
                  </div>
                  <div className="max-h-36 overflow-y-auto text-xs font-mono-tech space-y-1">
                    {csvPreview.slice(0, 15).map((r, i) => (
                      <div key={i} className="flex justify-between border-b border-[var(--border-hairline)] py-0.5">
                        <span className="font-bold text-[var(--text-primary)]">{r.team_name}</span>
                        <span className="text-[var(--text-muted)] truncate max-w-[220px]">{r.members || '—'}</span>
                      </div>
                    ))}
                    {csvPreview.length > 15 && (
                      <p className="text-[var(--text-muted)]">...and {csvPreview.length - 15} more</p>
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
        <Table headers={['RANK', 'TEAM', 'CODE', 'CHECK-IN', 'PROGRESS', 'Q-TIME', 'ONLINE', 'FOCUS', 'PTS', 'ACTIONS']}>
          {filtered.map((t) => {
            const remS = t.question_ends_at
              ? Math.ceil(sharedServerClock.getRemainingMs(t.question_ends_at) / 1000)
              : null;
            const progLabel =
              t.progress_status === 'finished'
                ? 'FINISHED'
                : t.progress_status === 'timed_out'
                ? 'TIMED OUT'
                : t.progress_status === 'in_progress'
                ? `Q ${t.current_index ?? 1} / 15`
                : currentQuestionNo > 0 && !notLockedSet.has(t.team_name)
                ? 'LOCKED'
                : 'NOT STARTED';
            return (
              <tr key={t.id} className={t.status === 'removed' ? 'opacity-45' : ''}>
                <td className="px-3 py-2.5 font-bold text-[var(--accent-amber)]">
                  {t.rank ?? '-'}
                </td>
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
                    onClick={() => void runTeamAction(() => rpc.staffCheckInTeam(t.id, !t.checked_in))}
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
                      progLabel === 'FINISHED'
                        ? 'green'
                        : progLabel === 'NOT STARTED'
                        ? 'neutral'
                        : 'amber'
                    }
                  >
                    {progLabel}
                  </Badge>
                </td>
                <td className="px-3 py-2.5 tabular-nums text-[var(--text-muted)]">
                  {t.progress_status === 'in_progress' && remS !== null ? `${remS}s` : '—'}
                </td>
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
                <td className="px-3 py-2.5 font-mono-tech text-xs">
                  {t.tab_leaves > 0
                    ? `left page ${t.tab_leaves}x (${t.focus_loss_seconds ?? 0}s)`
                    : '0'}
                </td>
                <td className="px-3 py-2.5 font-bold tabular-nums">{t.points}</td>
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
                            void runTeamAction(() => rpc.adminExtendTeam(t.id, 30, reason.trim()));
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
                      onClick={() => void runTeamAction(() => rpc.staffReleaseSession(t.id))}
                      className="px-2 py-1 border border-[var(--border-hairline)] bg-[var(--bg-elevated)] text-[10px] font-bold uppercase hover:border-[var(--accent-amber)]"
                    >
                      RELEASE SESSION
                    </button>
                    {isAdmin && (
                      <button
                        type="button"
                        disabled={busy}
                        onClick={() => void runTeamAction(() => rpc.adminRegenerateCode(t.id))}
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
                          onClick={() => void runTeamAction(() => rpc.adminRemoveTeam(t.id))}
                          className="px-2 py-1 border border-[var(--accent-red)] text-[var(--accent-red)] text-[10px] font-bold uppercase"
                        >
                          REMOVE
                        </button>
                      ) : (
                        <button
                          type="button"
                          disabled={busy}
                          onClick={() => void runTeamAction(() => rpc.adminRestoreTeam(t.id))}
                          className="px-2 py-1 border border-[var(--accent-green)] text-[var(--accent-green)] text-[10px] font-bold uppercase"
                        >
                          RESTORE
                        </button>
                      ))}
                  </div>
                </td>
              </tr>
            );
          })}
        </Table>
      </Panel>
    </div>
  );
}
