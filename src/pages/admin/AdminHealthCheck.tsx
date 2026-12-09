import { Badge, Panel } from '../../components/ui';

interface AdminHealthCheckProps {
  health: {
    questions_count: number;
    keys_count: number;
    active_teams_count: number;
    eliminate_count: number;
    admin_count: number;
  };
  realtimeConnected: boolean;
}

export function AdminHealthCheck({ health, realtimeConnected }: AdminHealthCheckProps) {
  const checks = [
    {
      label: '15 Questions Loaded',
      ok: health.questions_count === 15,
      detail: `${health.questions_count} / 15`,
    },
    {
      label: 'All Questions Have Keys',
      ok: health.keys_count === 15,
      detail: `${health.keys_count} / 15`,
    },
    {
      label: `Active Teams >= eliminate_count + 1 (${health.eliminate_count + 1})`,
      ok: health.active_teams_count >= health.eliminate_count + 1,
      detail: `${health.active_teams_count} active`,
    },
    {
      label: 'At Least One Admin Exists',
      ok: health.admin_count >= 1,
      detail: `${health.admin_count} admin(s)`,
    },
    {
      label: 'Realtime Connection',
      ok: realtimeConnected,
      detail: realtimeConnected ? 'CONNECTED' : 'DISCONNECTED',
    },
  ];

  return (
    <Panel label="PRE-EVENT HEALTH CHECK">
      <div className="divide-y divide-[var(--border-hairline)]">
        {checks.map((c) => (
          <div key={c.label} className="py-3 flex items-center justify-between gap-2 text-sm">
            <div>
              <p className="font-bold">{c.label}</p>
              <p className="font-mono-tech text-xs text-[var(--text-muted)]">{c.detail}</p>
            </div>
            <Badge tone={c.ok ? 'green' : 'red'}>{c.ok ? 'PASS' : 'FAIL'}</Badge>
          </div>
        ))}
      </div>
    </Panel>
  );
}
