import { useCallback, useEffect, useRef, useState } from 'react';
import { EmergencyShell } from '../../components/EmergencyShell';
import { Badge, Button, Panel, Timer, Toast } from '../../components/ui';
import { formatRpcException } from '../../lib/errors';
import { REQUIRED_SCHEMA_VERSION, rpc } from '../../lib/rpc';
import { isMockMode, supabase } from '../../lib/supabase';
import { useAutoAdvanceDriver } from '../../lib/useAutoAdvanceDriver';
import type { AdminDashboardResponse, SchemaStatusResponse } from '../../lib/types';
import { AdminDashboard } from './AdminDashboard';
import { AdminHealthCheck } from './AdminHealthCheck';
import { AdminLogin } from './AdminLogin';
import { AdminPrintCodes } from './AdminPrintCodes';
import { AdminQuestions } from './AdminQuestions';
import { AdminRehearsal } from './AdminRehearsal';
import { AdminStaff } from './AdminStaff';
import { AdminTeams } from './AdminTeams';

type AdminTab =
  | 'dashboard'
  | 'teams'
  | 'questions'
  | 'print'
  | 'health'
  | 'rehearsal'
  | 'staff';

interface AdminAppProps {
  initialTab?: AdminTab;
}

export default function AdminApp({ initialTab = 'dashboard' }: AdminAppProps) {
  const [role, setRole] = useState<'admin' | 'volunteer' | null | 'checking'>('checking');
  const [authError, setAuthError] = useState<string | null>(null);
  const [tab, setTab] = useState<AdminTab>(initialTab);
  const [dashboard, setDashboard] = useState<AdminDashboardResponse | null>(null);
  const [dashError, setDashError] = useState<string | null>(null);
  const [schemaStatus, setSchemaStatus] = useState<SchemaStatusResponse | null>(null);
  const [schemaError, setSchemaError] = useState<string | null>(null);
  const [realtimeOk, setRealtimeOk] = useState(isMockMode);
  const [autoRehearsalRunning, setAutoRehearsalRunning] = useState(false);
  const simulatedRef = useRef<Set<number>>(new Set());

  useEffect(() => {
    document.title = 'Instinct · WayOut Host Dashboard';
  }, []);

  const checkAuth = useCallback(async () => {
    setAuthError(null);
    try {
      try {
        const schema = await rpc.getSchemaStatus();
        setSchemaStatus(schema);
        setSchemaError(null);
      } catch (err) {
        const f = formatRpcException(err, 'Unable to check database schema version.');
        setSchemaError(f.detail ? `${f.message} (${f.detail})` : f.message);
      }

      if (import.meta.env.DEV && isMockMode) {
        const { mockRpc } = await import('../../lib/mockBackend');
        setRole(mockRpc.admin_is_signed_in() ? 'admin' : null);
        return;
      }
      if (!supabase) {
        setRole(null);
        return;
      }
      const { data } = await supabase.auth.getSession();
      if (!data.session) {
        setRole(null);
        return;
      }
      const st = await rpc.staffCheckStatus().catch(() => null);
      if (st && (st.role === 'admin' || st.role === 'volunteer')) {
        setRole(st.role);
        if (st.role === 'volunteer') setTab('teams');
      } else {
        const legacy = await rpc.adminCheckStatus();
        if (legacy.is_admin) {
          setRole('admin');
        } else {
          setAuthError(
            'Signed in, but this account is not listed in staff_users / admin_users.'
          );
          await supabase.auth.signOut().catch(() => undefined);
          setRole(null);
        }
      }
    } catch (err) {
      const f = formatRpcException(err, 'Authorization check failed.');
      setAuthError(f.detail ? `${f.message} (Details: ${f.detail})` : f.message);
      setRole(null);
    }
  }, []);

  const fetchDashboard = useCallback(async () => {
    if (role !== 'admin' && role !== 'volunteer') return;
    try {
      const res =
        role === 'volunteer' ? await rpc.staffGetDashboard() : await rpc.adminGetDashboard();
      if (res.ok) {
        setDashboard(res);
        setDashError(null);
      } else {
        setDashError(
          res.error === 'UNAUTHORIZED'
            ? 'Session expired or not authorized. Please sign in again.'
            : `Dashboard error: ${res.error || 'UNKNOWN'}`
        );
      }
    } catch (err) {
      const f = formatRpcException(err, 'Failed to refresh admin dashboard.');
      setDashError(f.detail ? `${f.message} (Details: ${f.detail})` : f.message);
    }
  }, [role]);

  useEffect(() => {
    void checkAuth();
  }, [checkAuth]);

  useEffect(() => {
    if (role !== 'admin' && role !== 'volunteer') return;
    void fetchDashboard();
    const id = window.setInterval(() => void fetchDashboard(), 3000);
    return () => window.clearInterval(id);
  }, [fetchDashboard, role]);

  useEffect(() => {
    if ((role !== 'admin' && role !== 'volunteer') || isMockMode || !supabase) return;
    const ch = supabase
      .channel('admin-realtime-check')
      .on('postgres_changes', { event: '*', schema: 'public', table: 'config' }, () => {
        void fetchDashboard();
      })
      .subscribe((status) => {
        setRealtimeOk(status === 'SUBSCRIBED');
      });

    return () => {
      void supabase?.removeChannel(ch);
    };
  }, [fetchDashboard, role]);

  // Persistent 3x Synced Auto Rehearsal driver so switching tabs does not cancel simulation
  useEffect(() => {
    if (!autoRehearsalRunning || role !== 'admin') return;
    const id = window.setInterval(async () => {
      try {
        const dash = await rpc.adminGetDashboard();
        if (!dash.ok) return;
        const q = dash.config.current_question_no;
        if (dash.phase === 'open' && q >= 1 && !simulatedRef.current.has(q)) {
          simulatedRef.current.add(q);
          await rpc.adminSimulateAnswers(q);
          await fetchDashboard();
        }
        if (dash.phase === 'finished') {
          setAutoRehearsalRunning(false);
        }
      } catch {
        // retry on next tick
      }
    }, 1500);
    return () => window.clearInterval(id);
  }, [autoRehearsalRunning, fetchDashboard, role]);

  const handleSignOut = async () => {
    setAutoRehearsalRunning(false);
    if (import.meta.env.DEV && isMockMode) {
      const { mockRpc } = await import('../../lib/mockBackend');
      mockRpc.admin_sign_out();
    } else if (supabase) {
      await supabase.auth.signOut();
    }
    setRole(null);
    setDashboard(null);
    setDashError(null);
  };

  const allTabs: { id: AdminTab; label: string }[] = [
    { id: 'dashboard', label: 'CONTROL' },
    { id: 'teams', label: 'TEAMS' },
    { id: 'questions', label: 'QUESTIONS' },
    { id: 'print', label: 'PRINT CODES' },
    { id: 'health', label: 'HEALTH CHECK' },
    { id: 'rehearsal', label: 'REHEARSAL' },
    { id: 'staff', label: 'STAFF' },
  ];

  const tabs = role === 'volunteer' ? allTabs.filter((t) => t.id === 'teams') : allTabs;

  const activeNonTest = dashboard
    ? dashboard.teams.filter((t) => t.status === 'active' && !t.is_test)
    : [];
  const onlineTeamsList = activeNonTest.filter((t) => t.online);
  const notLockedSet = new Set(dashboard?.not_locked_teams ?? []);
  const activeCount = activeNonTest.length;
  const onlineCount = onlineTeamsList.length;
  const checkedInCount = activeNonTest.filter((t) => t.checked_in).length;

  useAutoAdvanceDriver({
    enabled: Boolean(
      role === 'admin' &&
        dashboard?.config?.flow_mode !== 'self_paced' &&
        dashboard?.config?.auto_advance
    ),
    paused: Boolean(dashboard?.config?.paused),
    flowPhase: dashboard?.config?.flow_phase,
    questionNo: dashboard?.config?.current_question_no ?? 0,
    questionEndsAt: dashboard?.config?.question_ends_at,
    phaseEndsAt: dashboard?.config?.phase_ends_at,
    allActiveLocked: Boolean(
      dashboard &&
        dashboard.config?.current_question_no > 0 &&
        onlineTeamsList.length >= 1 &&
        onlineTeamsList.every((t) => !notLockedSet.has(t.team_name))
    ),
    onAdvanced: () => void fetchDashboard(),
  });

  const effectiveSchema = dashboard?.schema_status ?? schemaStatus;
  const dbOutdated =
    (effectiveSchema &&
      (!effectiveSchema.up_to_date || effectiveSchema.version < REQUIRED_SCHEMA_VERSION)) ||
    Boolean(schemaError && !effectiveSchema);

  return (
    <EmergencyShell
      wide
      rightBadge={
        role === 'admin' || role === 'volunteer' ? (
          <div className="flex items-center gap-2">
            <Badge tone={role === 'admin' ? 'amber' : 'neutral'}>{role}</Badge>
            <Button
              type="button"
              size="sm"
              variant="secondary"
              onClick={() => void handleSignOut()}
            >
              SIGN OUT
            </Button>
          </div>
        ) : undefined
      }
    >
      {dbOutdated && (
        <div className="no-print mb-4 border-2 border-[var(--accent-red)] bg-[var(--accent-red)]/15 p-4 space-y-1">
          <p className="font-mono-tech text-xs font-bold uppercase text-[var(--accent-red)]">
            Database is out of date. Run supabase/consolidated/run_all.sql
          </p>
          <p className="font-mono-tech text-xs text-[var(--text-primary)]">
            {effectiveSchema
              ? `Current v${effectiveSchema.version} / Required v${Math.max(
                  effectiveSchema.required_version,
                  REQUIRED_SCHEMA_VERSION
                )}${
                  effectiveSchema.missing_rpcs.length > 0
                    ? ` · Missing RPCs: ${effectiveSchema.missing_rpcs.join(', ')}`
                    : ''
                }`
              : schemaError?.startsWith('Database is out of date')
              ? schemaError.replace(/^Database is out of date\. Run supabase\/consolidated\/run_all\.sql\s*/i, 'Details: ') || 'Schema status RPC missing in Supabase.'
              : schemaError}
          </p>
        </div>
      )}

      {role === 'checking' ? (
        <Panel label="AUTHORIZATION">
          <p className="py-6 text-center font-mono-tech text-xs uppercase text-[var(--text-muted)]">
            CHECKING STAFF AUTHORIZATION...
          </p>
        </Panel>
      ) : role === null ? (
        <AdminLogin onSuccess={() => void checkAuth()} authError={authError} />
      ) : !dashboard ? (
        dashError ? (
          <Panel label="DASHBOARD LOAD ERROR">
            <div className="space-y-4 py-4">
              <Toast tone="red" message={dashError} />
              <div className="flex gap-2">
                <Button type="button" onClick={() => void fetchDashboard()}>
                  RETRY
                </Button>
                <Button type="button" variant="secondary" onClick={() => void handleSignOut()}>
                  SIGN OUT
                </Button>
              </div>
            </div>
          </Panel>
        ) : (
          <Panel label="HOST COMMAND">
            <p className="py-6 text-center font-mono-tech text-xs uppercase text-[var(--text-muted)]">
              LOADING DASHBOARD...
            </p>
          </Panel>
        )
      ) : (
        <div className="space-y-4">
          <h1 className="text-3xl font-bold tracking-tight sm:text-4xl">Instinct host dashboard</h1>
          {dashError && <Toast tone="red" message={dashError} />}
          {dashboard.announcement && (
            <div className="no-print">
              <Toast tone="amber" message={`ACTIVE ANNOUNCEMENT: ${dashboard.announcement}`} />
            </div>
          )}

          {role === 'admin' && dashboard.config && (
            <div className="no-print border border-[var(--border-hairline)] bg-[var(--bg-panel)] p-4 grid grid-cols-1 md:grid-cols-4 gap-4 items-center">
              <div>
                <p className="font-mono-tech text-[10px] uppercase tracking-widest text-[var(--text-muted)]">
                  EVENT PHASE
                </p>
                <div className="mt-1 flex items-center gap-2">
                  <Badge
                    tone={
                      dashboard.config.paused
                        ? 'red'
                        : dashboard.phase === 'open'
                        ? 'amber'
                        : dashboard.phase === 'closed'
                        ? 'green'
                        : 'neutral'
                    }
                  >
                    {dashboard.config.paused
                      ? 'PAUSED'
                      : (dashboard.config.flow_phase ?? dashboard.phase).toUpperCase()}
                  </Badge>
                  <span className="font-display text-xl uppercase">
                    {dashboard.config.flow_mode === 'self_paced'
                      ? dashboard.phase === 'lobby'
                        ? 'LOBBY (SELF-PACED)'
                        : dashboard.phase === 'finished'
                        ? 'FINISHED'
                        : 'SELF-PACED LIVE'
                      : dashboard.config.current_question_no > 0
                      ? `Q${String(dashboard.config.current_question_no).padStart(2, '0')} / 15`
                      : 'LOBBY'}
                  </span>
                </div>
              </div>

              <div className="md:col-span-2">
                {dashboard.config.flow_mode === 'self_paced' && dashboard.phase === 'open' ? (
                  <Timer
                    endsAt={dashboard.config.round_ends_at}
                    durationS={(dashboard.config.round_window_minutes ?? 20) * 60}
                    paused={Boolean(dashboard.config.paused)}
                    pausedRemainingMs={dashboard.config.paused_remaining_ms}
                    size="compact"
                  />
                ) : dashboard.phase === 'open' ? (
                  <Timer
                    endsAt={dashboard.config.question_ends_at}
                    durationS={dashboard.config.question_duration_s}
                    paused={Boolean(dashboard.config.paused)}
                    pausedRemainingMs={dashboard.config.paused_remaining_ms}
                    size="compact"
                  />
                ) : dashboard.config.flow_phase === 'reveal' ||
                  dashboard.config.flow_phase === 'gap' ? (
                  <Timer
                    endsAt={dashboard.config.phase_ends_at}
                    durationS={
                      dashboard.config.flow_phase === 'reveal'
                        ? dashboard.config.reveal_seconds ?? 8
                        : dashboard.config.gap_seconds ?? 4
                    }
                    paused={Boolean(dashboard.config.paused)}
                    pausedRemainingMs={dashboard.config.paused_remaining_ms}
                    size="compact"
                  />
                ) : (
                  <p className="font-mono-tech text-xs text-[var(--text-muted)] uppercase">
                    TIMER STANDBY ({dashboard.config.question_duration_s}s DEFAULT)
                  </p>
                )}
              </div>

              <div className="md:text-right">
                <p className="font-mono-tech text-[10px] uppercase tracking-widest text-[var(--text-muted)]">
                  ONLINE · CHECKED IN
                </p>
                <p className="font-display text-3xl tabular-nums text-[var(--accent-amber)]">
                  {onlineCount}/{activeCount} · {checkedInCount}/{activeCount}
                </p>
              </div>
            </div>
          )}

          <div className="instinct-admin-layout">
            <nav aria-label="Host dashboard" className="no-print flex flex-wrap gap-2 rounded-xl border border-[var(--border-hairline)] bg-[var(--bg-panel)] p-3 lg:sticky lg:top-4 lg:flex-col">
              {tabs.map((t) => (
                <Button
                  key={t.id}
                  type="button"
                  variant={tab === t.id ? 'primary' : 'secondary'}
                  aria-current={tab === t.id ? 'page' : undefined}
                  className="lg:text-left"
                  onClick={() => setTab(t.id)}
                >
                  {t.label}
                </Button>
              ))}
            </nav>

            <div className="min-w-0">
              {tab === 'dashboard' && role === 'admin' && (
                <AdminDashboard data={dashboard} onRefresh={fetchDashboard} />
              )}
              {tab === 'teams' && (
                <AdminTeams
                  role={role}
                  flowMode={dashboard.config?.flow_mode ?? 'self_paced'}
                  teams={dashboard.teams}
                  notLockedTeams={dashboard.not_locked_teams ?? []}
                  currentQuestionNo={dashboard.config?.current_question_no ?? 0}
                  onRefresh={fetchDashboard}
                />
              )}
              {tab === 'questions' && role === 'admin' && (
                <AdminQuestions
                  quizStarted={
                    dashboard.config.status !== 'lobby' || dashboard.config.current_question_no > 0
                  }
                  questionsCount={dashboard.health.questions_count}
                  onRefresh={fetchDashboard}
                />
              )}
              {tab === 'print' && role === 'admin' && <AdminPrintCodes teams={dashboard.teams} />}
              {tab === 'health' && role === 'admin' && (
                <AdminHealthCheck
                  health={dashboard.health}
                  realtimeConnected={realtimeOk}
                  schemaStatus={effectiveSchema ?? undefined}
                  clientErrors={dashboard.client_errors}
                />
              )}
              {tab === 'rehearsal' && role === 'admin' && (
                <AdminRehearsal
                  eventStatus={dashboard.config.status}
                  currentQuestionNo={dashboard.config.current_question_no}
                  testTeamsCount={dashboard.teams.filter((t) => t.is_test).length}
                  autoRehearsalRunning={autoRehearsalRunning}
                  onStartAutoRehearsal={() => {
                    simulatedRef.current.clear();
                    setAutoRehearsalRunning(true);
                  }}
                  onStopAutoRehearsal={() => setAutoRehearsalRunning(false)}
                  onRefresh={fetchDashboard}
                />
              )}
              {tab === 'staff' && role === 'admin' && <AdminStaff />}
            </div>
          </div>
        </div>
      )}
    </EmergencyShell>
  );
}
