import { StrictMode } from 'react';
import { createRoot } from 'react-dom/client';
import './index.css';
import App from './App';
import { rpc } from './lib/rpc';

window.addEventListener('unhandledrejection', (event) => {
  event.preventDefault();
  const reason = event.reason instanceof Error ? event.reason.message : 'Unexpected async error';
  console.error('Unhandled rejection:', reason);
  const route = typeof window !== 'undefined' ? window.location.pathname : '/';
  void rpc.reportClientError(route, reason).catch(() => undefined);
});

createRoot(document.getElementById('root')!).render(
  <StrictMode>
    <App />
  </StrictMode>
);
