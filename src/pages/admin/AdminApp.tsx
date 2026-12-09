import { useCallback, useEffect, useState } from 'react';
import { EmergencyShell } from '../../components/EmergencyShell';
import { Badge, Button, Panel, Timer } from '../../components/ui';
import { rpc } from '../../lib/rpc';
import { isMockMode, supabase } from '../../lib/supabase';
import { useAutoAdvanceDriver } from '../../lib/useAutoAdvanceDriver';
import type { AdminDashboardResponse } from '../../lib/types';
import { AdminDashboard } from './AdminDashboard';
import { AdminHealthCheck } from './AdminHealthCheck';
import { AdminLogin } from './AdminLogin';
import { AdminPrintCodes } from './AdminPrintCodes';
import { AdminQuestions } from './AdminQuestions';
import { AdminRehearsal } from './AdminRehearsal';
import { AdminTeams } from './AdminTeams';

type AdminTab = 'dashboard' | 'teams' | 'questions' | 'print' | 'health' | 'rehearsal';

export default function AdminApp() {
  const [authorized, setAuthorized] = useState<boolean | null>(null);
  const [tab, setTab] = useState<AdminTab>('dashboard');
  const [dashboard, setDashboard] = useState<AdminDashboardResponse | null>(null);
  const [realtimeOk, setRealtimeOk] = useState(isMockMode);

  useEffect(() => {
    document.title = 'THE INSTINCT // ADMIN COMMAND';
  }, []);

  const checkAuth = useCallback(async () => {
    try {
      if (import.meta.env.DEV && isMockMode) {
        const { mockRpc } = await import('../../lib/mockBackend');
        setAuthorized(mockRpc.admin_is_signed_in());
        return;
      }
      if (!supabase) {
        setAuthorized(false);
        return;
      }
      const { data } = await supabase.auth.getSession();
      if (!data.session) {
        setAuthorized(false);
        return;
      }
      const status = await rpc.adminCheckStatus();
      setAuthorized(Boolean(status.is_admin));
    } catch {
      setAuthorized(false);
    }
  }, []);

  const fetchDashboard = useCallback(async () => {
    if (!authorized) return;
    try {
      const res = await rpc.adminGetDashboard();
      if (res.ok) setDashboard(res);
    } catch {
      // ignore transient error
    }
  }, [authorized]);

  useEffect(() => {
    void checkAuth();
  }, [checkAuth]);

  useEffect(() => {
    if (!authorized) return;
    void fetchDashboard();
    const id = window.setInterval(() => void fetchDashboard(), 3000);
    return () => window.clearInterval(id);
  }, [authorized, fetchDashboard]);

  useEffect(() => {
    if (!authorized || isMockMode || !supabase) return;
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
  }, [authorized, fetchDashboard]);

  const handleSignOut = async () => {
    if (import.meta.env.DEV && isMockMode) {
      const { mockRpc } = await import('../../lib/mockBackend');
      mockRpc.admin_sign_out();
    } else if (supabase) {
      await supabase.auth.signOut();
    }
    setAuthorized(false);
    setDashboard(null);
  };

  const tabs: { id: AdminTab; label: string }[] = [
    { id: 'dashboard', label: 'CONTROL' },
    { id: 'teams', label: 'TEAMS' },
    { id: 'questions', label: 'QUESTIONS' },
    { id: 'print', label: 'PRINT CODES' },
    { id: 'health', label: 'HEALTH CHECK' },
    { id: 'rehearsal', label: 'REHEARSAL' },
  ];

  const activeCount = dashboard
    ? dashboard.teams.filter((t) => t.status === 'active' && !t.is_test).length
    : 0;
  const onlineCount = dashboard
    ? dashboard.teams.filter((t) => t.status === 'active' && !t.is_test && t.online).length
    : 0;

  useAutoAdvanceDriver({
    enabled: Boolean(
      authorized && dashboard?.config.flow_mode !== 'self_paced' && dashboard?.config.auto_advance
    ),
    paused: Boolean(dashboard?.config.paused),
    flowPhase: dashboard?.config.flow_phase,
    questionNo: dashboard?.config.current_question_no ?? 0,
    questionEndsAt: dashboard?.config.question_ends_at,
    phaseEndsAt: dashboard?.config.phase_ends_at,
    allActiveLocked: Boolean(
      dashboard &&
        dashboard.config.current_question_no > 0 &&
        dashboard.not_locked_teams.length === 0 &&
        onlineCount >= 1
    ),
    onAdvanced: () => void fetchDashboard(),
  });

  return (
    <EmergencyShell
      wide
      rightBadge={
        authorized ? (
          <Button
            type="button"
            variant="secondary"
            onClick={() => void handleSignOut()}
            className="min-h-[34px] py-1 px-2.5 text-[11px]"
          >
            SIGN OUT
          </Button>
        ) : undefined
      }
    >
      {authorized === null ? (
        <Panel label="AUTHORIZATION">
          <p className="py-6 text-center font-mono-tech text-xs uppercase text-[var(--text-muted)]">
            CHECKING ADMIN AUTHORIZATION...
          </p>
        </Panel>
      ) : !authorized ? (
        <AdminLogin onSuccess={() => void checkAuth()} />
      ) : !dashboard ? (
        <Panel label="HOST COMMAND">
          <p className="py-6 text-center font-mono-tech text-xs uppercase text-[var(--text-muted)]">
            LOADING HOST DASHBOARD...
          </p>
        </Panel>
      ) : (
        <div className="space-y-4">
          {/* Persistent Admin Status Header */}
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
                <span className="font-display text-2xl uppercase">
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
                UNITS ONLINE
              </p>
              <p className="font-display text-3xl tabular-nums text-[var(--accent-amber)]">
                {onlineCount} / {activeCount}
              </p>
            </div>
          </div>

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

          {tab === 'dashboard' && <AdminDashboard data={dashboard} onRefresh={fetchDashboard} />}
          {tab === 'teams' && (
            <AdminTeams
              teams={dashboard.teams}
              notLockedTeams={dashboard.not_locked_teams}
              currentQuestionNo={dashboard.config.current_question_no}
              onRefresh={fetchDashboard}
            />
          )}
          {tab === 'questions' && (
            <AdminQuestions
              quizStarted={
                dashboard.config.status !== 'lobby' || dashboard.config.current_question_no > 0
              }
              questionsCount={dashboard.health.questions_count}
              onRefresh={fetchDashboard}
            />
          )}
          {tab === 'print' && <AdminPrintCodes teams={dashboard.teams} />}
          {tab === 'health' && (
            <AdminHealthCheck health={dashboard.health} realtimeConnected={realtimeOk} />
          )}
          {tab === 'rehearsal' && (
            <AdminRehearsal
              currentQuestionNo={dashboard.config.current_question_no}
              testTeamsCount={dashboard.teams.filter((t) => t.is_test).length}
              onRefresh={fetchDashboard}
            />
          )}
        </div>
      )}
    </EmergencyShell>
  );
}
