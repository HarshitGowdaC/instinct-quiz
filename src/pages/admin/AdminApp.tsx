import { useCallback, useEffect, useState } from 'react';
import { EmergencyShell } from '../../components/EmergencyShell';
import { mockRpc } from '../../lib/mockBackend';
import { rpc } from '../../lib/rpc';
import { isMockMode, supabase } from '../../lib/supabase';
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

  const checkAuth = useCallback(async () => {
    try {
      if (isMockMode) {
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
    if (isMockMode) {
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

  return (
    <EmergencyShell
      wide
      rightBadge={
        authorized ? (
          <button
            type="button"
            onClick={() => void handleSignOut()}
            className="text-[11px] font-bold uppercase border border-white px-2 py-0.5 hover:bg-white hover:text-black"
          >
            SIGN OUT
          </button>
        ) : undefined
      }
    >
      {authorized === null ? (
        <div className="border-4 border-black bg-white p-6 text-center text-xs font-bold uppercase">
          CHECKING ADMIN AUTHORIZATION...
        </div>
      ) : !authorized ? (
        <AdminLogin onSuccess={() => void checkAuth()} />
      ) : !dashboard ? (
        <div className="border-4 border-black bg-white p-6 text-center text-xs font-bold uppercase">
          LOADING HOST DASHBOARD...
        </div>
      ) : (
        <div className="space-y-4">
          <nav className="no-print flex flex-wrap gap-2 border-b-4 border-black pb-3">
            {tabs.map((t) => (
              <button
                key={t.id}
                type="button"
                onClick={() => setTab(t.id)}
                className={`px-3.5 py-2 border-2 border-black text-xs font-bold uppercase ${
                  tab === t.id ? 'bg-black text-white' : 'bg-white text-black hover:bg-neutral-100'
                }`}
              >
                {t.label}
              </button>
            ))}
          </nav>

          {tab === 'dashboard' && <AdminDashboard data={dashboard} onRefresh={fetchDashboard} />}
          {tab === 'teams' && <AdminTeams teams={dashboard.teams} onRefresh={fetchDashboard} />}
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
