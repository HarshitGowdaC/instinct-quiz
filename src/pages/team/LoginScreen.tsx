import { useState, type FormEvent } from 'react';
import { rpc } from '../../lib/rpc';
import type { TeamSession } from '../../lib/types';

interface LoginScreenProps {
  onSuccess: (session: TeamSession) => void;
}

export function LoginScreen({ onSuccess }: LoginScreenProps) {
  const [code, setCode] = useState('');
  const [loading, setLoading] = useState(false);
  const [error, setError] = useState<string | null>(null);
  const [takeoverPrompt, setTakeoverPrompt] = useState<{ teamName: string } | null>(null);

  const handleCodeChange = (val: string) => {
    const cleaned = val
      .toUpperCase()
      .replace(/[^A-Z0-9]/g, '')
      .slice(0, 6);
    setCode(cleaned);
    setError(null);
    setTakeoverPrompt(null);
  };

  const submitLogin = async (takeover: boolean) => {
    if (code.length < 4) {
      setError('Enter your 6-character team code.');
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
      } else if (res.error === 'TOO_MANY_ATTEMPTS') {
        setError('Too many failed attempts. Wait 60 seconds and try again.');
      } else if (res.error === 'INVALID_CODE') {
        setError('Code not recognized. Check your card and try again.');
      } else {
        setError('Unable to sign in. Please try again.');
      }
    } catch {
      setError('No internet connection. Check Wi-Fi and try again.');
    } finally {
      setLoading(false);
    }
  };

  const handleSubmit = (e: FormEvent) => {
    e.preventDefault();
    void submitLogin(false);
  };

  return (
    <div className="border-4 border-black bg-white p-5 sm:p-6">
      <div className="border-b-2 border-black pb-3 mb-5">
        <p className="text-xs font-bold uppercase tracking-widest mb-1">
          AWS SBG CLUB, DBIT // ROUND 1
        </p>
        <h1 className="font-display text-4xl sm:text-5xl uppercase leading-none">
          THE INSTINCT
        </h1>
      </div>

      <form onSubmit={handleSubmit} className="space-y-4">
        <div>
          <label
            htmlFor="team-code-input"
            className="block text-xs font-bold uppercase tracking-wider mb-2"
          >
            ENTER 6-CHARACTER TEAM CODE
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
            onChange={(e) => handleCodeChange(e.target.value)}
            placeholder="A2B3C4"
            className="w-full border-4 border-black px-3 py-4 text-center font-mono text-3xl font-bold tracking-[0.35em] uppercase bg-white text-black focus:outline-none focus:bg-neutral-50"
          />
        </div>

        {error && (
          <div role="alert" className="border-2 border-black bg-black text-white p-3 text-xs font-bold">
            {error}
          </div>
        )}

        {takeoverPrompt && (
          <div className="border-2 border-black p-4 bg-neutral-100 space-y-3">
            <p className="text-xs font-bold uppercase">
              TEAM: {takeoverPrompt.teamName}
            </p>
            <p className="text-sm font-bold">
              This team is already playing on another device. Take over here?
            </p>
            <div className="flex gap-2">
              <button
                type="button"
                disabled={loading}
                onClick={() => void submitLogin(true)}
                className="flex-1 py-3 px-4 bg-black text-white font-bold text-xs uppercase tracking-wider border-2 border-black"
              >
                {loading ? 'TAKING OVER...' : 'YES, TAKE OVER'}
              </button>
              <button
                type="button"
                disabled={loading}
                onClick={() => setTakeoverPrompt(null)}
                className="py-3 px-4 bg-white text-black font-bold text-xs uppercase tracking-wider border-2 border-black"
              >
                CANCEL
              </button>
            </div>
          </div>
        )}

        {!takeoverPrompt && (
          <button
            type="submit"
            disabled={loading || code.length < 4}
            className="w-full py-4 bg-black text-white font-display text-2xl tracking-wider uppercase border-2 border-black disabled:opacity-40 active:translate-y-0.5"
          >
            {loading ? 'VERIFYING...' : 'ENTER'}
          </button>
        )}
      </form>

      <p className="mt-5 text-xs text-center font-bold border-t-2 border-black pt-3">
        Lost your code? Ask a volunteer.
      </p>
    </div>
  );
}
