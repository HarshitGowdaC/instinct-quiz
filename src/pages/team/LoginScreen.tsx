import { useEffect, useState, type ClipboardEvent, type FormEvent } from 'react';
import { Button, Toast } from '../../components/ui';
import { formatRpcException, formatTeamError } from '../../lib/errors';
import { rpc } from '../../lib/rpc';
import type { TeamSession } from '../../lib/types';

interface LoginScreenProps {
  onSuccess: (session: TeamSession) => void;
}

export function LoginScreen({ onSuccess }: LoginScreenProps) {
  const [code, setCode] = useState('');
  const [loading, setLoading] = useState(false);
  const [error, setError] = useState<{ message: string; detail?: string } | null>(null);
  const [takeoverPrompt, setTakeoverPrompt] = useState<{ teamName: string } | null>(null);

  const normalizeInput = (val: string) =>
    val
      .toUpperCase()
      .replace(/[^A-Z0-9]/g, '')
      .slice(0, 6);

  // Support QR login with #CODE in URL fragment, immediately stripping it from the address bar
  useEffect(() => {
    if (typeof window === 'undefined') return;
    const hash = window.location.hash.replace(/^#/, '');
    if (hash) {
      const clean = normalizeInput(hash);
      if (clean.length > 0) setCode(clean);
      window.history.replaceState(null, '', window.location.pathname + window.location.search);
    }
  }, []);

  const handleCodeChange = (val: string) => {
    setCode(normalizeInput(val));
    setError(null);
    setTakeoverPrompt(null);
  };

  const handlePaste = (e: ClipboardEvent<HTMLInputElement>) => {
    e.preventDefault();
    handleCodeChange(e.clipboardData.getData('text'));
  };

  const submitLogin = async (takeover: boolean) => {
    if (code.length < 6) {
      setError({ message: 'Enter your 6-character team code.' });
      return;
    }
    setLoading(true);
    setError(null);

    try {
      const res = await rpc.teamLogin(code, takeover);
      if (res.ok && res.session_token && res.team_id && res.team_name) {
        onSuccess({
          session_token: res.session_token,
          team_id: res.team_id,
          team_name: res.team_name,
        });
        return;
      }

      if (res.error === 'ACTIVE_ELSEWHERE') {
        setTakeoverPrompt({ teamName: res.team_name || 'Your team' });
      } else {
        setError(formatTeamError(res.error, false));
      }
    } catch (err) {
      setError(formatRpcException(err, 'Unable to verify team code.'));
    } finally {
      setLoading(false);
    }
  };

  const handleSubmit = (e: FormEvent) => {
    e.preventDefault();
    void submitLogin(false);
  };

  return (
    <section className="wayout-entry">
      <div className="instinct-hero">
          <p className="font-mono-tech text-xs font-bold uppercase tracking-widest text-[var(--accent-amber)] mb-3">
            Round 1 · Qualification quiz
          </p>
          <h1 className="instinct-wordmark">
            Instinct
          </h1>
      </div>
      <div className="instinct-signin space-y-5">
        <div>
          <h2 className="text-2xl font-bold tracking-tight">Team sign-in</h2>
          <p className="mt-2 text-sm text-[var(--text-muted)]">Enter the code your team received at check-in.</p>
        </div>
        <details className="rounded-lg border border-[var(--border-hairline)] px-3 py-2 text-sm">
          <summary className="cursor-pointer font-semibold">Android setup before Round 1</summary>
          <p className="mt-2 text-[var(--text-muted)]">
            Open your phone’s Settings, search for Circle to Search, and switch it off if available.
            A volunteer can check the setting before you start.
          </p>
        </details>
        <form onSubmit={handleSubmit} className="space-y-4">
          <div>
            <label
              htmlFor="team-code-input"
              className="block font-mono-tech text-[11px] font-bold uppercase tracking-widest text-[var(--text-muted)] mb-2"
            >
              6-CHARACTER TEAM CODE
            </label>
            <input
              id="team-code-input"
              type="text"
              inputMode="text"
              autoComplete="off"
              autoCapitalize="characters"
              spellCheck={false}
              maxLength={6}
              value={code}
              onPaste={handlePaste}
              onChange={(e) => handleCodeChange(e.target.value)}
              placeholder="A2B3C4"
              className="w-full border border-[var(--border-hairline)] focus:border-[var(--accent-amber)] bg-[var(--bg-console)] px-3 py-4 text-center font-mono-tech text-3xl font-bold tracking-[0.35em] uppercase text-[var(--text-primary)] placeholder:text-[var(--text-muted)]/40 focus:outline-none"
            />
          </div>

          {error && (
            <Toast
              tone="red"
              message={
                error.detail ? `${error.message} (Details: ${error.detail})` : error.message
              }
            />
          )}

          {takeoverPrompt && (
            <div className="border border-[var(--accent-amber)] bg-[var(--accent-amber)]/10 p-4 space-y-3">
              <p className="font-mono-tech text-[11px] font-bold uppercase text-[var(--accent-amber)]">
                TEAM: {takeoverPrompt.teamName}
              </p>
              <p className="text-sm font-medium text-[var(--text-primary)]">
                {formatTeamError('ACTIVE_ELSEWHERE').message}
              </p>
              <div className="flex gap-2">
                <Button
                  type="button"
                  fullWidth
                  disabled={loading}
                  onClick={() => void submitLogin(true)}
                >
                  {loading ? 'TAKING OVER...' : 'YES, TAKE OVER'}
                </Button>
                <Button
                  type="button"
                  variant="secondary"
                  disabled={loading}
                  onClick={() => setTakeoverPrompt(null)}
                >
                  CANCEL
                </Button>
              </div>
            </div>
          )}

          {!takeoverPrompt && (
            <Button
              type="submit"
              fullWidth
              disabled={loading || code.length < 6}
              className="min-h-[56px] text-base"
            >
              {loading ? 'Verifying…' : 'Join Round 1'}
            </Button>
          )}
        </form>

        <div className="border-t border-[var(--border-hairline)] pt-3 space-y-1 text-center font-mono-tech text-xs text-[var(--text-muted)]">
          <p>Lost your code? Ask a volunteer.</p>
          <p className="text-[10px]">
            Privacy: Only your team name and quiz responses are stored for event scoring.
          </p>
        </div>
      </div>
    </section>
  );
}
