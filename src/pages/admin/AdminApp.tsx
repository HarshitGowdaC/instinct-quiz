import { useCallback, useEffect, useState } from 'react';
import { EmergencyShell } from '../../components/EmergencyShell';
import { Badge, Button, Panel, Timer, Toast } from '../../components/ui';
import { rpc } from '../../lib/rpc';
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
  const [tab, setTab] = useState<AdminTab>(initialTab);
  const [dashboard, setDashboard] = useState<AdminDashboardResponse | null>(null);
  const [schemaStatus, setSchemaStatus] = useState<SchemaStatusResponse | null>(null);
  const [realtimeOk, setRealtimeOk] = useState(isMockMode);

  useEffect(() => {
    document.title = 'THE INSTINCT // ADMIN COMMAND';
  }, []);

  const checkAuth = useCallback(async () => {
    try {
      const schema = await rpc.getSchemaStatus().catch(() => null);
      if (schema) setSchemaStatus(schema);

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
        setRole(legacy.is_admin ? 'admin' : null);
      }
    } catch {
      setRole(null);
    }
  }, []);

  const fetchDashboard = useCallback(async () => {
    if (role !== 'admin' && role !== 'volunteer') return;
    try {
      const res =
        role === 'volunteer' ? await rpc.staffGetDashboard() : await rpc.adminGetDashboard();
      if (res.ok) setDashboard(res);
    } catch {
      // ignore transient error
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

  const handleSignOut = async () => {
    if (import.meta.env.DEV && isMockMode) {
      const { mockRpc } = await import('../../lib/mockBackend');
      mockRpc.admin_sign_out();
    } else if (supabase) {
      await supabase.auth.signOut();
    }
    setRole(null);
    setDashboard(null);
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

  const activeCount = dashboard
    ? dashboard.teams.filter((t) => t.status === 'active' && !t.is_test).length
    : 0;
  const onlineCount = dashboard
    ? dashboard.teams.filter((t) => t.status === 'active' && !t.is_test && t.online).length
    : 0;
  const checkedInCount = dashboard
    ? dashboard.teams.filter((t) => t.status === 'active' && !t.is_test && t.checked_in).length
    : 0;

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
        dashboard.not_locked_teams?.length === 0 &&
        onlineCount >= 1
    ),
    onAdvanced: () => void fetchDashboard(),
  });

  const effectiveSchema = dashboard?.schema_status ?? schemaStatus;
  const dbOutdated = effectiveSchema && !effectiveSchema.up_to_date;

  return (
    <EmergencyShell
      wide
      rightBadge={
        role === 'admin' || role === 'volunteer' ? (
          <div className="flex items-center gap-2">
            <Badge tone={role === 'admin' ? 'amber' : 'neutral'}>{role}</Badge>
            <Button
              type="button"
              variant="secondary"
              onClick={() => void handleSignOut()}
              className="min-h-[34px] py-1 px-2.5 text-[11px]"
            >
              SIGN OUT
            </Button>
          </div>
        ) : undefined
      }
    >
      {dbOutdated && (
        <div className="mb-4 border-2 border-[var(--accent-red)] bg-[var(--accent-red)]/15 p-4 space-y-1">
          <p className="font-mono-tech text-xs font-bold uppercase text-[var(--accent-red)]">
            Database is out of date. Run supabase/consolidated/run_all.sql
          </p>
          <p className="font-mono-tech text-xs text-[var(--text-primary)]">
            Current v{effectiveSchema.version} / Required v{effectiveSchema.required_version}
            {effectiveSchema.missing_rpcs.length > 0 &&
              ` · Missing RPCs: ${effectiveSchema.missing_rpcs.join(', ')}`}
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
        <AdminLogin onSuccess={() => void checkAuth()} />
      ) : !dashboard ? (
        <Panel label="HOST COMMAND">
          <p className="py-6 text-center font-mono-tech text-xs uppercase text-[var(--text-muted)]">
            LOADING DASHBOARD...
          </p>
        </Panel>
      ) : (
        <div className="space-y-4">
          {dashboard.announcement && (
            <Toast tone="amber" message={`ACTIVE ANNOUNCEMENT: ${dashboard.announcement}`} />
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
                    size="compact"
                  />
                ) : dashboard.phase === 'open' ? (
                  <Timer
                    endsAt={dashboard.config.question_ends_at}
                    durationS={dashboard.config.question_duration_s}
                    paused={Boolean(dashboard.config.paused)}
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

          <nav className="no-print flex flex-wrap gap-2 border-b border-[var(--border-hairline)] pb-3">
            {tabs.map((t) => (
              <Button
                key={t.id}
                type="button"
                variant={tab === t.id ? 'primary' : 'secondary'}
                onClick={() => setTab(t.id)}
              >
                {t.label}
              </Button>
            ))}
          </nav>

          {tab === 'dashboard' && role === 'admin' && (
            <AdminDashboard data={dashboard} onRefresh={fetchDashboard} />
          )}
          {tab === 'teams' && (
            <AdminTeams
              role={role}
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
              currentQuestionNo={dashboard.config.current_question_no}
              testTeamsCount={dashboard.teams.filter((t) => t.is_test).length}
              onRefresh={fetchDashboard}
            />
          )}
          {tab === 'staff' && role === 'admin' && <AdminStaff />}
        </div>
      )}
    </EmergencyShell>
  );
}
