import { lazy, Suspense } from 'react';
import { BrowserRouter, Navigate, Route, Routes } from 'react-router-dom';
import { EmergencyShell } from './components/EmergencyShell';
import { isSupabaseConfigured } from './lib/supabase';
import { TeamApp } from './pages/team/TeamApp';

const AdminApp = lazy(() => import('./pages/admin/AdminApp'));
const ProjectorScreen = lazy(() => import('./pages/screen/ProjectorScreen'));

function NotConfiguredScreen() {
  return (
    <EmergencyShell>
      <div className="border-4 border-black bg-white p-6 space-y-4">
        <p className="text-xs font-bold uppercase tracking-widest">CONFIGURATION REQUIRED</p>
        <h1 className="font-display text-3xl uppercase">Supabase is not configured</h1>
        <p className="text-sm leading-relaxed">
          Set <code>VITE_SUPABASE_URL</code> and <code>VITE_SUPABASE_ANON_KEY</code> in your{' '}
          <code>.env</code> file (see <code>.env.example</code>) and restart the server.
        </p>
      </div>
    </EmergencyShell>
  );
}

export function App() {
  if (!isSupabaseConfigured) {
    return <NotConfiguredScreen />;
  }

  return (
    <BrowserRouter>
      <Suspense
        fallback={
          <div className="min-h-dvh flex items-center justify-center bg-white text-black font-mono text-xs font-bold uppercase">
            LOADING...
          </div>
        }
      >
        <Routes>
          <Route path="/" element={<TeamApp />} />
          <Route path="/admin" element={<AdminApp />} />
          <Route path="/screen" element={<ProjectorScreen />} />
          <Route path="*" element={<Navigate to="/" replace />} />
        </Routes>
      </Suspense>
    </BrowserRouter>
  );
}

export default App;
