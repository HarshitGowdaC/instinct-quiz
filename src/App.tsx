import { lazy, Suspense } from 'react';
import { BrowserRouter, Navigate, Route, Routes } from 'react-router-dom';
import { EmergencyShell } from './components/EmergencyShell';
import { ErrorBoundary } from './components/ErrorBoundary';
import { isSupabaseConfigured } from './lib/supabase';
import { TeamApp } from './pages/team/TeamApp';

const AdminApp = lazy(() => import('./pages/admin/AdminApp'));
const ProjectorScreen = lazy(() => import('./pages/screen/ProjectorScreen'));
const UiShowcase = import.meta.env.DEV ? lazy(() => import('./pages/dev/UiShowcase')) : null;

function NotConfiguredScreen() {
  return (
    <EmergencyShell>
      <div className="border border-[#2A3138] bg-[#14181C] p-6 space-y-4">
        <p className="text-xs font-mono uppercase tracking-widest text-[#FFB000]">
          CONFIGURATION REQUIRED
        </p>
        <h1 className="font-display text-3xl uppercase">Supabase is not configured</h1>
        <p className="text-sm leading-relaxed text-[#8B96A0]">
          Set <code>VITE_SUPABASE_URL</code> and <code>VITE_SUPABASE_ANON_KEY</code> in your{' '}
          <code>.env</code> file (see <code>.env.example</code>) and restart the server.
        </p>
      </div>
    </EmergencyShell>
  );
}

export function App() {
  if (!isSupabaseConfigured) {
    return (
      <ErrorBoundary>
        <NotConfiguredScreen />
      </ErrorBoundary>
    );
  }

  return (
    <BrowserRouter>
      <Suspense
        fallback={
          <div className="min-h-dvh flex items-center justify-center bg-[#0B0D0F] text-[#E8ECEF] font-mono text-xs font-bold uppercase">
            LOADING...
          </div>
        }
      >
        <Routes>
          <Route
            path="/"
            element={
              <ErrorBoundary>
                <TeamApp />
              </ErrorBoundary>
            }
          />
          <Route
            path="/admin"
            element={
              <ErrorBoundary>
                <AdminApp />
              </ErrorBoundary>
            }
          />
          <Route
            path="/admin/staff"
            element={
              <ErrorBoundary>
                <AdminApp initialTab="staff" />
              </ErrorBoundary>
            }
          />
          <Route
            path="/screen"
            element={
              <ErrorBoundary>
                <ProjectorScreen />
              </ErrorBoundary>
            }
          />
          {import.meta.env.DEV && UiShowcase && (
            <Route
              path="/dev/ui"
              element={
                <ErrorBoundary>
                  <UiShowcase />
                </ErrorBoundary>
              }
            />
          )}
          <Route path="*" element={<Navigate to="/" replace />} />
        </Routes>
      </Suspense>
    </BrowserRouter>
  );
}

export default App;
