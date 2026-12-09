import { useState, type ChangeEvent, type FormEvent } from 'react';
import { parseTeamsCsv } from '../../lib/csv';
import { rpc } from '../../lib/rpc';
import type { AdminTeamRow } from '../../lib/types';

interface AdminTeamsProps {
  teams: AdminTeamRow[];
  onRefresh: () => Promise<void>;
}

export function AdminTeams({ teams, onRefresh }: AdminTeamsProps) {
  const [name, setName] = useState('');
  const [members, setMembers] = useState('');
  const [msg, setMsg] = useState<string | null>(null);
  const [busy, setBusy] = useState(false);

  const handleCreate = async (e: FormEvent) => {
    e.preventDefault();
    if (!name.trim()) return;
    setBusy(true);
    setMsg(null);
    try {
      const res = await rpc.adminCreateTeam(name, members);
      if (res.ok) {
        setMsg(`Created team "${name.trim()}" with code ${res.team_code}`);
        setName('');
        setMembers('');
        await onRefresh();
      } else {
        setMsg(`Error: ${res.error}`);
      }
    } finally {
      setBusy(false);
    }
  };

  const handleCsvUpload = async (e: ChangeEvent<HTMLInputElement>) => {
    const file = e.target.files?.[0];
    if (!file) return;
    setMsg(null);
    try {
      const text = await file.text();
      const parsed = parseTeamsCsv(text);
      if (parsed.errors.length > 0) {
        setMsg(`CSV errors: ${parsed.errors.slice(0, 3).join('; ')}`);
        return;
      }
      setBusy(true);
      const res = await rpc.adminImportTeams(parsed.rows);
      if (res.ok) {
        setMsg(`Imported ${res.created} teams.`);
        await onRefresh();
      } else {
        setMsg(`Import failed: ${res.error}`);
      }
    } catch (err) {
      setMsg(err instanceof Error ? err.message : 'Failed to parse CSV');
    } finally {
      setBusy(false);
      e.target.value = '';
    }
  };

  const runTeamAction = async (fn: () => Promise<{ ok?: boolean; error?: string; team_code?: string }>) => {
    setBusy(true);
    setMsg(null);
    try {
      const res = await fn();
      if (!res.ok) setMsg(`Error: ${res.error}`);
      else if (res.team_code) setMsg(`New code generated: ${res.team_code}`);
      await onRefresh();
    } finally {
      setBusy(false);
    }
  };

  return (
    <div className="space-y-5">
      {msg && (
        <div className="border-2 border-black bg-black text-white p-3 text-xs font-bold">{msg}</div>
      )}

      <div className="grid grid-cols-1 md:grid-cols-2 gap-4">
        <form onSubmit={handleCreate} className="border-4 border-black bg-white p-4 space-y-3">
          <p className="text-xs font-bold uppercase tracking-wider">ADD SINGLE TEAM</p>
          <input
            type="text"
            required
            maxLength={80}
            value={name}
            onChange={(e) => setName(e.target.value)}
            placeholder="Team Name"
            className="w-full border-2 border-black px-3 py-2 text-sm"
          />
          <input
            type="text"
            value={members}
            onChange={(e) => setMembers(e.target.value)}
            placeholder="Members (optional)"
            className="w-full border-2 border-black px-3 py-2 text-sm"
          />
          <button
            type="submit"
            disabled={busy}
            className="w-full py-2.5 bg-black text-white text-xs font-bold uppercase"
          >
            CREATE TEAM
          </button>
        </form>

        <div className="border-4 border-black bg-white p-4 space-y-3">
          <p className="text-xs font-bold uppercase tracking-wider">IMPORT TEAMS CSV</p>
          <p className="text-xs">
            Required header: <code>team_name,members</code> (max 1 MB).
          </p>
          <input
            type="file"
            accept=".csv,text/csv"
            disabled={busy}
            onChange={(e) => void handleCsvUpload(e)}
            className="block w-full text-xs file:mr-3 file:py-2 file:px-3 file:border-2 file:border-black file:bg-black file:text-white file:font-bold file:uppercase"
          />
        </div>
      </div>

      <div className="border-4 border-black bg-white overflow-x-auto">
        <table className="w-full text-left border-collapse text-xs">
          <thead>
            <tr className="bg-black text-white uppercase">
              <th className="p-2.5">RANK</th>
              <th className="p-2.5">TEAM</th>
              <th className="p-2.5">CODE</th>
              <th className="p-2.5">STATUS</th>
              <th className="p-2.5">LEAVES</th>
              <th className="p-2.5">PTS</th>
              <th className="p-2.5">ACTIONS</th>
            </tr>
          </thead>
          <tbody className="divide-y-2 divide-black">
            {teams.map((t) => (
              <tr key={t.id} className={t.status === 'removed' ? 'opacity-50 bg-neutral-100' : ''}>
                <td className="p-2.5 font-bold">{t.rank ?? '-'}</td>
                <td className="p-2.5 font-bold">
                  {t.team_name}
                  {t.is_test && (
                    <span className="ml-1.5 border border-black px-1 text-[10px]">TEST</span>
                  )}
                </td>
                <td className="p-2.5 font-mono font-bold tracking-widest">{t.team_code}</td>
                <td className="p-2.5 font-bold">
                  {t.status === 'removed' ? 'REMOVED' : t.online ? 'ONLINE' : 'OFFLINE'}
                </td>
                <td className="p-2.5">{t.tab_leaves}</td>
                <td className="p-2.5 font-bold">{t.points}</td>
                <td className="p-2.5">
                  <div className="flex flex-wrap gap-1">
                    <button
                      type="button"
                      disabled={busy}
                      onClick={() => void runTeamAction(() => rpc.adminResetDeviceLock(t.id))}
                      className="px-2 py-1 border border-black bg-white font-bold uppercase hover:bg-neutral-100"
                    >
                      RESET LOCK
                    </button>
                    <button
                      type="button"
                      disabled={busy}
                      onClick={() => void runTeamAction(() => rpc.adminRegenerateCode(t.id))}
                      className="px-2 py-1 border border-black bg-white font-bold uppercase hover:bg-neutral-100"
                    >
                      NEW CODE
                    </button>
                    {t.status === 'active' ? (
                      <button
                        type="button"
                        disabled={busy}
                        onClick={() => void runTeamAction(() => rpc.adminRemoveTeam(t.id))}
                        className="px-2 py-1 border border-black bg-black text-white font-bold uppercase"
                      >
                        REMOVE
                      </button>
                    ) : (
                      <button
                        type="button"
                        disabled={busy}
                        onClick={() => void runTeamAction(() => rpc.adminRestoreTeam(t.id))}
                        className="px-2 py-1 border border-black bg-white font-bold uppercase"
                      >
                        RESTORE
                      </button>
                    )}
                  </div>
                </td>
              </tr>
            ))}
          </tbody>
        </table>
      </div>
    </div>
  );
}
