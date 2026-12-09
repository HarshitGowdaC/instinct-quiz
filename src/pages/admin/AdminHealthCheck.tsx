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
      detail: realtimeConnected ? 'CONNECTED' : 'DISCONNECTED / MOCK',
    },
  ];

  return (
    <div className="border-4 border-black bg-white p-4 space-y-3">
      <p className="font-display text-2xl uppercase border-b-2 border-black pb-2">
        PRE-EVENT HEALTH CHECK
      </p>
      <div className="divide-y-2 divide-black">
        {checks.map((c) => (
          <div key={c.label} className="py-3 flex items-center justify-between gap-2 text-sm">
            <div>
              <p className="font-bold">{c.label}</p>
              <p className="text-xs opacity-75">{c.detail}</p>
            </div>
            <span
              className={`px-3 py-1 text-xs font-bold uppercase border-2 border-black ${
                c.ok ? 'bg-emerald-600 text-white' : 'bg-red-600 text-white'
              }`}
            >
              {c.ok ? 'PASS' : 'FAIL'}
            </span>
          </div>
        ))}
      </div>
    </div>
  );
}
