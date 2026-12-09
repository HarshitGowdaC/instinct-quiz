import { useState, type FormEvent } from 'react';
import { mockRpc } from '../../lib/mockBackend';
import { isMockMode, supabase } from '../../lib/supabase';

interface AdminLoginProps {
  onSuccess: () => void;
}

export function AdminLogin({ onSuccess }: AdminLoginProps) {
  const [email, setEmail] = useState('');
  const [password, setPassword] = useState('');
  const [loading, setLoading] = useState(false);
  const [error, setError] = useState<string | null>(null);

  const handleSubmit = async (e: FormEvent) => {
    e.preventDefault();
    setLoading(true);
    setError(null);

    try {
      if (isMockMode) {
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
    } catch {
      setError('Failed to sign in.');
    } finally {
      setLoading(false);
    }
  };

  return (
    <div className="max-w-md mx-auto border-4 border-black bg-white p-6 space-y-5">
      <div className="border-b-2 border-black pb-3">
        <p className="text-xs font-bold uppercase tracking-widest">RESTRICTED ACCESS</p>
        <h1 className="font-display text-4xl uppercase">HOST COMMAND</h1>
      </div>

      {isMockMode && (
        <div className="border-2 border-black bg-neutral-100 p-3 text-xs font-bold">
          MOCK MODE ACTIVE: Click SIGN IN below to enter Admin Command without credentials.
        </div>
      )}

      <form onSubmit={handleSubmit} className="space-y-4">
        {!isMockMode && (
          <>
            <div>
              <label htmlFor="admin-email" className="block text-xs font-bold uppercase mb-1">
                ADMIN EMAIL
              </label>
              <input
                id="admin-email"
                type="email"
                required
                value={email}
                onChange={(e) => setEmail(e.target.value)}
                className="w-full border-2 border-black px-3 py-2.5 text-sm bg-white"
              />
            </div>
            <div>
              <label htmlFor="admin-password" className="block text-xs font-bold uppercase mb-1">
                PASSWORD
              </label>
              <input
                id="admin-password"
                type="password"
                required
                value={password}
                onChange={(e) => setPassword(e.target.value)}
                className="w-full border-2 border-black px-3 py-2.5 text-sm bg-white"
              />
            </div>
          </>
        )}

        {error && (
          <div role="alert" className="border-2 border-black bg-black text-white p-3 text-xs font-bold">
            {error}
          </div>
        )}

        <button
          type="submit"
          disabled={loading}
          className="w-full py-3.5 bg-black text-white font-display text-2xl uppercase tracking-wider border-2 border-black"
        >
          {loading ? 'VERIFYING...' : 'SIGN IN'}
        </button>
      </form>
    </div>
  );
}
