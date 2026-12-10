import { useCallback, useEffect, useState, type FormEvent } from 'react';
import { Badge, Button, Panel, Table, Toast } from '../../components/ui';
import { formatRpcException } from '../../lib/errors';
import { rpc } from '../../lib/rpc';
import type { StaffUserRow } from '../../lib/types';

const UUID_REGEX = /^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$/i;

export function AdminStaff() {
  const [rows, setRows] = useState<StaffUserRow[]>([]);
  const [loading, setLoading] = useState(true);
  const [loadErr, setLoadErr] = useState<string | null>(null);
  const [userId, setUserId] = useState('');
  const [email, setEmail] = useState('');
  const [role, setRole] = useState<'volunteer' | 'admin'>('volunteer');
  const [msg, setMsg] = useState<{ tone: 'green' | 'red'; text: string } | null>(null);
  const [busy, setBusy] = useState(false);

  const loadStaff = useCallback(async () => {
    setLoading(true);
    setLoadErr(null);
    try {
      const res = await rpc.adminListStaff();
      if (res.ok && res.rows) {
        setRows(res.rows);
      } else {
        setLoadErr(`Failed to load staff (${res.error || 'UNKNOWN_ERROR'})`);
      }
    } catch (err) {
      const f = formatRpcException(err, 'Failed to load staff.');
      setLoadErr(f.detail ? `${f.message} (Details: ${f.detail})` : f.message);
    } finally {
      setLoading(false);
    }
  }, []);

  useEffect(() => {
    void loadStaff();
  }, [loadStaff]);

  const handleAdd = async (e: FormEvent) => {
    e.preventDefault();
    const uid = userId.trim();
    if (!UUID_REGEX.test(uid)) {
      setMsg({ tone: 'red', text: 'Enter a valid Supabase Auth User UUID (8-4-4-4-12 hex).' });
      return;
    }
    setBusy(true);
    setMsg(null);
    try {
      const res = await rpc.adminUpsertStaff(uid, email.trim(), role, true);
      if (res.ok) {
        setMsg({ tone: 'green', text: `Saved ${role} access.` });
        setUserId('');
        setEmail('');
        await loadStaff();
      } else {
        setMsg({ tone: 'red', text: `Failed: ${res.error}` });
      }
    } catch (err) {
      const f = formatRpcException(err, 'Failed to save staff.');
      setMsg({ tone: 'red', text: f.detail ? `${f.message} (Details: ${f.detail})` : f.message });
    } finally {
      setBusy(false);
    }
  };

  const toggleActive = async (row: StaffUserRow) => {
    setBusy(true);
    setMsg(null);
    try {
      const res = await rpc.adminUpsertStaff(row.user_id, row.email ?? '', row.role, !row.active);
      if (!res.ok) {
        setMsg({
          tone: 'red',
          text:
            res.error === 'CANNOT_DEMOTE_SELF'
              ? 'You cannot deactivate your own admin account.'
              : `Update failed: ${res.error}`,
        });
      } else {
        setMsg({
          tone: 'green',
          text: `${row.email || row.user_id} marked ${row.active ? 'INACTIVE' : 'ACTIVE'}.`,
        });
      }
      await loadStaff();
    } catch (err) {
      const f = formatRpcException(err, 'Failed to update staff status.');
      setMsg({ tone: 'red', text: f.detail ? `${f.message} (Details: ${f.detail})` : f.message });
    } finally {
      setBusy(false);
    }
  };

  return (
    <div className="space-y-4">
      {msg && <Toast tone={msg.tone} message={msg.text} />}

      <Panel label="ADD / UPDATE STAFF (ADMIN OR VOLUNTEER)">
        <form onSubmit={handleAdd} className="grid grid-cols-1 md:grid-cols-4 gap-3 items-end">
          <div>
            <label className="block font-mono-tech text-[10px] uppercase text-[var(--text-muted)] mb-1">
              AUTH USER UUID
            </label>
            <input
              type="text"
              required
              value={userId}
              onChange={(e) => setUserId(e.target.value)}
              placeholder="00000000-0000-0000-0000-000000000000"
              className="w-full border border-[var(--border-hairline)] bg-[var(--bg-console)] px-3 py-2 text-xs font-mono-tech"
            />
          </div>
          <div>
            <label className="block font-mono-tech text-[10px] uppercase text-[var(--text-muted)] mb-1">
              EMAIL (LABEL)
            </label>
            <input
              type="email"
              value={email}
              onChange={(e) => setEmail(e.target.value)}
              placeholder="volunteer@dbit.in"
              className="w-full border border-[var(--border-hairline)] bg-[var(--bg-console)] px-3 py-2 text-xs font-mono-tech"
            />
          </div>
          <div>
            <label className="block font-mono-tech text-[10px] uppercase text-[var(--text-muted)] mb-1">
              ROLE
            </label>
            <select
              value={role}
              onChange={(e) => setRole(e.target.value as 'volunteer' | 'admin')}
              className="w-full border border-[var(--border-hairline)] bg-[var(--bg-console)] px-3 py-2 text-xs font-mono-tech"
            >
              <option value="volunteer">volunteer</option>
              <option value="admin">admin</option>
            </select>
          </div>
          <Button type="submit" disabled={busy}>
            SAVE STAFF
          </Button>
        </form>
      </Panel>

      <Panel label={`STAFF ROSTER (${rows.length})`}>
        {loading && rows.length === 0 ? (
          <p className="font-mono-tech text-xs text-[var(--text-muted)] py-4">LOADING STAFF...</p>
        ) : loadErr ? (
          <div className="space-y-3">
            <Toast tone="red" message={loadErr} />
            <Button type="button" onClick={() => void loadStaff()}>
              RETRY
            </Button>
          </div>
        ) : rows.length === 0 ? (
          <p className="font-mono-tech text-xs text-[var(--text-muted)]">
            No staff users listed yet. Create users in Supabase Auth and paste their UUID above.
          </p>
        ) : (
          <Table headers={['EMAIL', 'USER ID', 'ROLE', 'STATUS', 'ACTION']}>
            {rows.map((r) => (
              <tr key={r.user_id}>
                <td className="px-3 py-2.5 font-bold">{r.email || '—'}</td>
                <td className="px-3 py-2.5 text-[var(--text-muted)]">{r.user_id}</td>
                <td className="px-3 py-2.5">
                  <Badge tone={r.role === 'admin' ? 'amber' : 'neutral'}>{r.role}</Badge>
                </td>
                <td className="px-3 py-2.5">
                  <Badge tone={r.active ? 'green' : 'red'}>
                    {r.active ? 'ACTIVE' : 'INACTIVE'}
                  </Badge>
                </td>
                <td className="px-3 py-2.5">
                  <Button
                    type="button"
                    size="sm"
                    variant={r.active ? 'danger' : 'safe'}
                    disabled={busy}
                    onClick={() => void toggleActive(r)}
                  >
                    {r.active ? 'DEACTIVATE' : 'REACTIVATE'}
                  </Button>
                </td>
              </tr>
            ))}
          </Table>
        )}
      </Panel>
    </div>
  );
}
