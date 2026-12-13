import { Badge, Panel } from '../../components/ui';
import { REQUIRED_SCHEMA_VERSION } from '../../lib/rpc';
import type { ClientErrorRow, SchemaStatusResponse } from '../../lib/types';

interface AdminHealthCheckProps {
  health: {
    questions_count: number;
    keys_count: number;
    active_teams_count: number;
    eliminate_count: number;
    admin_count: number;
  };
  realtimeConnected: boolean;
  schemaStatus?: SchemaStatusResponse;
  clientErrors?: ClientErrorRow[];
}

export function AdminHealthCheck({
  health,
  realtimeConnected,
  schemaStatus,
  clientErrors = [],
}: AdminHealthCheckProps) {
  const reqVer = Math.max(schemaStatus?.required_version ?? 0, REQUIRED_SCHEMA_VERSION);
  const dbOk = schemaStatus
    ? schemaStatus.up_to_date && schemaStatus.version >= REQUIRED_SCHEMA_VERSION
    : false;

  const checks = [
    {
      label: `Database Schema Version (v${reqVer} + RPCs)`,
      ok: dbOk,
      detail: schemaStatus
        ? `v${schemaStatus.version} / v${reqVer}${
            schemaStatus.missing_rpcs.length > 0
              ? ` · Missing: ${schemaStatus.missing_rpcs.join(', ')}`
              : ''
          }`
        : 'Unable to read schema_version',
    },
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
      detail: realtimeConnected ? 'CONNECTED' : 'DISCONNECTED (polling active)',
    },
  ];

  return (
    <div className="space-y-4">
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

      <Panel label={`CLIENT ERRORS (${clientErrors.length})`}>
        {clientErrors.length === 0 ? (
          <p className="font-mono-tech text-xs text-[var(--text-muted)]">
            No client errors reported.
          </p>
        ) : (
          <div className="divide-y divide-[var(--border-hairline)] max-h-64 overflow-y-auto font-mono-tech text-xs">
            {clientErrors.map((err) => (
              <div key={err.id} className="py-2 space-y-0.5">
                <div className="flex justify-between text-[var(--text-muted)]">
                  <span>{err.route}</span>
                  <span>{new Date(err.at).toLocaleTimeString()}</span>
                </div>
                <p className="text-[var(--accent-red)] font-bold">{err.message}</p>
                {err.detail && (
                  <p className="text-[11px] text-[var(--text-muted)] break-all">{err.detail}</p>
                )}
              </div>
            ))}
          </div>
        )}
      </Panel>
    </div>
  );
}
