import { useState, type FormEvent } from 'react';
import { Button, Panel, Toast } from '../../components/ui';
import { formatRpcException } from '../../lib/errors';
import { isMockMode, supabase } from '../../lib/supabase';

interface AdminLoginProps {
  onSuccess: () => void;
  authError?: string | null;
}

export function AdminLogin({ onSuccess, authError = null }: AdminLoginProps) {
  const [email, setEmail] = useState('');
  const [password, setPassword] = useState('');
  const [loading, setLoading] = useState(false);
  const [error, setError] = useState<string | null>(null);

  const handleSubmit = async (e: FormEvent) => {
    e.preventDefault();
    setLoading(true);
    setError(null);

    try {
      if (import.meta.env.DEV && isMockMode) {
        const { mockRpc } = await import('../../lib/mockBackend');
        mockRpc.admin_sign_in();
        onSuccess();
        return;
      }

      if (!supabase) {
        setError('Supabase is not configured.');
        return;
      }

      const { error: authErr } = await supabase.auth.signInWithPassword({
        email: email.trim(),
        password,
      });

      if (authErr) {
        setError(authErr.message);
        return;
      }

      onSuccess();
    } catch (err) {
      const f = formatRpcException(err, 'Failed to sign in.');
      setError(f.detail ? `${f.message} (Details: ${f.detail})` : f.message);
    } finally {
      setLoading(false);
    }
  };

  const displayError = error || authError;

  return (
    <div className="max-w-md mx-auto">
      <Panel label="RESTRICTED ACCESS // HOST AUTHENTICATION">
        <div className="space-y-5">
          <h1 className="font-display text-4xl uppercase text-[var(--text-primary)]">
            HOST COMMAND
          </h1>

          {import.meta.env.DEV && isMockMode && (
            <Toast
              tone="amber"
              message="DEV MOCK MODE ACTIVE: Click SIGN IN to enter Admin Command."
            />
          )}

          <form onSubmit={handleSubmit} className="space-y-4">
            {!(import.meta.env.DEV && isMockMode) && (
              <>
                <div>
                  <label
                    htmlFor="admin-email"
                    className="block font-mono-tech text-[11px] font-bold uppercase tracking-wider text-[var(--text-muted)] mb-1"
                  >
                    ADMIN / VOLUNTEER EMAIL
                  </label>
                  <input
                    id="admin-email"
                    type="email"
                    required
                    value={email}
                    onChange={(e) => setEmail(e.target.value)}
                    className="w-full border border-[var(--border-hairline)] bg-[var(--bg-console)] px-3 py-2.5 font-mono-tech text-sm text-[var(--text-primary)]"
                  />
                </div>
                <div>
                  <label
                    htmlFor="admin-password"
                    className="block font-mono-tech text-[11px] font-bold uppercase tracking-wider text-[var(--text-muted)] mb-1"
                  >
                    PASSWORD
                  </label>
                  <input
                    id="admin-password"
                    type="password"
                    required
                    value={password}
                    onChange={(e) => setPassword(e.target.value)}
                    className="w-full border border-[var(--border-hairline)] bg-[var(--bg-console)] px-3 py-2.5 font-mono-tech text-sm text-[var(--text-primary)]"
                  />
                </div>
              </>
            )}

            {displayError && <Toast tone="red" message={displayError} />}

            <Button type="submit" fullWidth disabled={loading} className="min-h-[52px]">
              {loading ? 'VERIFYING...' : 'SIGN IN'}
            </Button>
          </form>
        </div>
      </Panel>
    </div>
  );
}
