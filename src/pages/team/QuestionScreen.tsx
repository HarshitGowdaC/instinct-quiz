import { useCallback, useEffect, useRef, useState } from 'react';
import { Badge, Button, OptionCard, Panel, Timer, Toast } from '../../components/ui';
import { formatRpcException, isLikelyNetworkFailure, mapTeamError } from '../../lib/errors';
import { rpc } from '../../lib/rpc';
import { sharedServerClock } from '../../lib/time';
import type { OptionLetter, QuestionPayload } from '../../lib/types';

interface QuestionScreenProps {
  token: string;
  teamName: string;
  flowMode?: 'self_paced' | 'synced';
  displayNo?: number;
  question: QuestionPayload | null;
  endsAt: string | null | undefined;
  durationS: number;
  graceMs: number;
  autoLockOnTimeout: boolean;
  serverLockedOption: OptionLetter | null;
  serverHasLocked?: boolean;
  onForfeitWarning?: (message: string) => void;
  onForfeitRecorded?: () => void;
  connected: boolean;
  latencyMs?: number | null;
  paused?: boolean;
  pausedRemainingMs?: number | null;
  teamsLocked?: number;
  activeTeamsCount?: number;
  onLocked: (opt: OptionLetter, allActiveLocked?: boolean) => void;
  onSessionReplaced: () => void;
}

const OPTIONS: { key: OptionLetter; field: keyof QuestionPayload }[] = [
  { key: 'A', field: 'option_a' },
  { key: 'B', field: 'option_b' },
  { key: 'C', field: 'option_c' },
  { key: 'D', field: 'option_d' },
];

export function QuestionScreen({
  token,
  teamName,
  flowMode = 'synced',
  displayNo,
  question,
  endsAt,
  durationS,
  graceMs,
  autoLockOnTimeout,
  serverLockedOption,
  serverHasLocked = false,
  onForfeitWarning,
  onForfeitRecorded,
  connected,
  latencyMs = null,
  paused = false,
  pausedRemainingMs = null,
  teamsLocked = 0,
  activeTeamsCount = 0,
  onLocked,
  onSessionReplaced,
}: QuestionScreenProps) {
  const [selected, setSelected] = useState<OptionLetter | null>(serverLockedOption);
  const [lockedOption, setLockedOption] = useState<OptionLetter | null>(serverLockedOption);
  const [skipped, setSkipped] = useState(false);
  const [forfeiting, setForfeiting] = useState(false);
  const [privacyShield, setPrivacyShield] = useState(false);
  const forfeitRef = useRef<'pending' | 'sending' | 'done' | null>(null);
  const [sending, setSending] = useState(false);
  const [statusMsg, setStatusMsg] = useState<string | null>(null);
  const [expired, setExpired] = useState<boolean>(() =>
    Boolean(!paused && endsAt && sharedServerClock.getRemainingMs(endsAt) <= 0)
  );
  const retryTimerRef = useRef<number | null>(null);
  const autoSubmittedRef = useRef(false);

  useEffect(() => {
    setSelected(serverLockedOption);
    setLockedOption(serverLockedOption);
    setSkipped(false);
    setSending(false);
    setStatusMsg(null);
    autoSubmittedRef.current = false;
    return () => {
      if (retryTimerRef.current) window.clearTimeout(retryTimerRef.current);
    };
  }, [question?.question_no, serverLockedOption]);

  useEffect(() => {
    if (paused) {
      if (retryTimerRef.current) {
        window.clearTimeout(retryTimerRef.current);
        retryTimerRef.current = null;
      }
      setSending(false);
    }
  }, [paused]);

  useEffect(() => {
    if (!paused && endsAt) {
      const rem = sharedServerClock.getRemainingMs(endsAt);
      setExpired(rem <= 0);
      if (rem > 0) autoSubmittedRef.current = false;
    }
  }, [endsAt, paused]);

  const attemptSubmit = useCallback(
    async (opt: OptionLetter | 'SKIP', attempt = 0) => {
      if (!question || paused || forfeitRef.current) return;
      setSending(true);
      setStatusMsg('Transmitting lock to server...');

      try {
        const res = await rpc.submitAnswer(token, question.question_no, opt);
        if (res.ok && (res.status === 'LOCKED' || res.status === 'ALREADY_LOCKED')) {
          const finalOpt = res.option ?? null;
          setLockedOption(finalOpt);
          setSelected(finalOpt);
          setSkipped(finalOpt === null);
          setSending(false);
          setStatusMsg(null);
          if (finalOpt) onLocked(finalOpt, res.all_active_locked);
          else onForfeitRecorded?.();
          return;
        }

        if (res.error === 'SESSION_REPLACED') {
          setSending(false);
          onSessionReplaced();
          return;
        }

        if (res.error === 'TIME_EXPIRED' || res.error === 'QUESTION_NOT_OPEN') {
          setSending(false);
          setExpired(true);
          setStatusMsg(mapTeamError(res.error));
          return;
        }

        setSending(false);
        setStatusMsg(mapTeamError(res.error));
      } catch (err) {
        const formatted = formatRpcException(err, 'Failed to submit answer');
        const networkRetryable =
          isLikelyNetworkFailure(err) ||
          /500|502|503|504|429|timeout/i.test(formatted.message);
        const endsMs = endsAt ? Date.parse(endsAt) : 0;
        const stillInGrace =
          endsMs > 0 && sharedServerClock.getServerNowMs() <= endsMs + graceMs;

        if (networkRetryable && stillInGrace) {
          const jitter = Math.floor(Math.random() * 250);
          const delay = Math.min(3000, 400 * Math.pow(2, attempt) + jitter);
          setStatusMsg('Reconnecting... retrying lock automatically');
          retryTimerRef.current = window.setTimeout(() => {
            void attemptSubmit(opt, attempt + 1);
          }, delay);
        } else {
          setSending(false);
          if (networkRetryable && !stillInGrace) {
            setExpired(true);
            setStatusMsg('Network lost past deadline. Answer not locked.');
          } else {
            setStatusMsg(
              formatted.detail ? `${formatted.message} (Details: ${formatted.detail})` : formatted.message
            );
          }
        }
      }
    },
    [endsAt, graceMs, onForfeitRecorded, onLocked, onSessionReplaced, paused, question, token]
  );

  useEffect(() => {
    if (!question || !onForfeitWarning) return;
    const cover = () => setPrivacyShield(true);
    const restore = () => setPrivacyShield(document.visibilityState === 'hidden');
    const onVisibilityChange = () => {
      if (document.visibilityState === 'hidden') cover();
      else setPrivacyShield(!document.hasFocus());
    };
    window.addEventListener('blur', cover);
    window.addEventListener('focus', restore);
    document.addEventListener('visibilitychange', onVisibilityChange);
    return () => {
      window.removeEventListener('blur', cover);
      window.removeEventListener('focus', restore);
      document.removeEventListener('visibilitychange', onVisibilityChange);
    };
  }, [onForfeitWarning, question]);

  useEffect(() => {
    if (!question || !onForfeitWarning || !onForfeitRecorded) return;
    const submitForfeit = async () => {
      if (forfeitRef.current !== 'pending' || paused) return;
      forfeitRef.current = 'sending';
      try {
        const result = await rpc.submitAnswer(token, question.question_no, 'SKIP');
        if (result.error === 'SESSION_REPLACED') onSessionReplaced();
        if (result.error === 'PAUSED' || result.error === 'RATE_LIMITED') {
          forfeitRef.current = 'pending';
          return;
        }
        forfeitRef.current = 'done';
        if (result.ok && result.option) {
          onForfeitWarning('You left the quiz. Your answer had already been locked.');
        } else if (result.ok) {
          onForfeitWarning('You left the quiz. This question was skipped.');
        } else {
          onForfeitWarning('You left the quiz. The question is no longer available to answer.');
        }
        onForfeitRecorded();
      } catch {
        forfeitRef.current = 'pending';
      }
    };
    const onVisibilityChange = () => {
      if (document.visibilityState === 'hidden') {
        if (paused || expired || serverHasLocked || lockedOption || skipped || forfeitRef.current) return;
        forfeitRef.current = 'pending';
        setForfeiting(true);
        onForfeitWarning('You left the quiz. Your current question is being skipped.');
      }
      void submitForfeit();
    };
    const retryWhenOnline = () => void submitForfeit();
    if (document.visibilityState === 'visible') void submitForfeit();
    document.addEventListener('visibilitychange', onVisibilityChange);
    window.addEventListener('online', retryWhenOnline);
    const retryTimer = forfeiting ? window.setInterval(() => {
      if (document.visibilityState === 'visible') void submitForfeit();
    }, 2000) : undefined;
    return () => {
      document.removeEventListener('visibilitychange', onVisibilityChange);
      window.removeEventListener('online', retryWhenOnline);
      window.clearInterval(retryTimer);
    };
  }, [expired, forfeiting, lockedOption, onForfeitRecorded, onForfeitWarning, onSessionReplaced, paused, question, serverHasLocked, skipped, token]);

  const handleExpire = useCallback(() => {
    setExpired(true);
    if (
      autoLockOnTimeout &&
      selected &&
      !serverHasLocked &&
      !lockedOption &&
      !sending &&
      !autoSubmittedRef.current
    ) {
      autoSubmittedRef.current = true;
      void attemptSubmit(selected, 0);
    }
  }, [attemptSubmit, autoLockOnTimeout, lockedOption, selected, sending, serverHasLocked]);

  if (!question) {
    return (
      <Panel label="LOADING SCENARIO">
        <div className="py-8 space-y-3 animate-pulse">
          <div className="h-4 bg-[var(--bg-elevated)] w-3/4" />
          <div className="h-4 bg-[var(--bg-elevated)] w-1/2" />
        </div>
      </Panel>
    );
  }

  const isLocked = skipped || serverHasLocked || lockedOption !== null;
  const inputsDisabled = isLocked || sending || expired || paused || forfeiting || privacyShield;

  const shownNumber = displayNo ?? question.display_no ?? question.question_no;

  return (
    <div className="space-y-3 pb-20">
      {privacyShield && (
        <div aria-hidden="true" className="fixed inset-0 z-[100] bg-black" data-testid="quiz-privacy-shield" />
      )}
      <Panel>
        <div className="mb-3 flex items-center justify-between gap-3">
          <div className="min-w-0">
            <p className="truncate text-sm font-semibold text-[var(--text-primary)]">{teamName}</p>
            <p className="mt-0.5 font-mono-tech text-xs font-bold text-[var(--accent-amber)]">
              Question {shownNumber} of 15
            </p>
          </div>
          <span className="flex shrink-0 items-center gap-1.5 rounded-full border border-[var(--border-hairline)] px-2.5 py-1 font-mono-tech text-[10px] text-[var(--text-muted)]">
            <span
              className={`inline-block w-2 h-2 rounded-full ${
                paused
                  ? 'bg-[var(--accent-amber)]'
                  : connected
                  ? 'bg-[var(--accent-green)]'
                  : 'bg-[var(--accent-amber)]'
              }`}
            />
            {paused
              ? 'PAUSED'
              : !connected
              ? 'OFFLINE'
              : latencyMs !== null && latencyMs >= 800
              ? `SLOW (${latencyMs}ms)`
              : 'CONNECTED'}
          </span>
        </div>
        <div aria-hidden="true" className="mb-4 flex gap-1">
          {Array.from({ length: 15 }, (_, index) => (
            <span
              key={index}
              className={`h-1 flex-1 rounded-full ${
                index + 1 === shownNumber
                  ? 'bg-[var(--accent-amber)]'
                  : index + 1 < shownNumber
                    ? 'bg-[var(--accent-amber)]/40'
                    : 'bg-[var(--border-hairline)]'
              }`}
            />
          ))}
        </div>
        <Timer
          endsAt={endsAt}
          durationS={durationS}
          showHintAt10s={!isLocked && !expired}
          hasLocked={isLocked}
          paused={paused}
          pausedRemainingMs={pausedRemainingMs}
          onExpire={handleExpire}
          size="compact"
        />
      </Panel>

      {onForfeitWarning && !isLocked && !forfeiting && (
        <p className="text-xs text-[var(--text-muted)]">
          Leaving the quiz tab skips your current unanswered question.
        </p>
      )}
      <div className={privacyShield ? 'invisible select-none' : 'select-none'} onContextMenu={(e) => e.preventDefault()}>
        <Panel
          label="QUESTION"
          rightSlot={
            skipped ? (
              <Badge tone="amber">SKIPPED</Badge>
            ) : isLocked ? (
              <Badge tone="green">LOCKED</Badge>
            ) : selected ? (
              <Badge tone="amber">SELECTED: {selected}</Badge>
            ) : null
          }
        >
          <h2 id="round-question" className="mb-4 font-sans-body text-xl font-semibold leading-snug text-[var(--text-primary)] sm:text-2xl">
            {question.body}
          </h2>

          <div role="group" aria-labelledby="round-question" className="space-y-2.5">
            {OPTIONS.map(({ key, field }) => {
              const isSelected = selected === key;
              const isThisLocked = lockedOption === key;
              return (
                <OptionCard
                  key={key}
                  letter={key}
                  text={String(question[field])}
                  selected={isSelected}
                  locked={isThisLocked}
                  dimmed={inputsDisabled && !isSelected && !isThisLocked}
                  disabled={inputsDisabled}
                  onSelect={() => {
                    if (!inputsDisabled) setSelected(key);
                  }}
                />
              );
            })}
          </div>
        </Panel>
      </div>

      <div className="sticky bottom-0 z-20 rounded-xl border border-[var(--border-hairline)] bg-[var(--bg-console)]/95 p-2.5 pb-[max(0.625rem,env(safe-area-inset-bottom))] shadow-lg backdrop-blur-sm">
        {skipped ? (
          <Toast
            tone="amber"
            message={flowMode === 'self_paced'
              ? 'Question skipped. Moving to the next screen...'
              : 'Question skipped. Waiting for the next question.'}
          />
        ) : forfeiting || (serverHasLocked && !lockedOption) ? (
          <Toast tone="amber" message="This question is closed for your team." />
        ) : isLocked ? (
          flowMode === 'self_paced' ? (
            <Toast tone="green" message="Answer recorded. Advancing to next scenario..." />
          ) : (
            <div className="border border-[var(--accent-green)] bg-[var(--accent-green)]/12 px-4 py-3 space-y-1 text-center">
              <p className="font-mono-tech text-xs font-bold text-[var(--accent-green)] uppercase">
                LOCKED. Waiting for other teams...
              </p>
              <p className="font-mono-tech text-[11px] text-[var(--text-muted)] tabular-nums">
                {teamsLocked} / {Math.max(teamsLocked, activeTeamsCount)} teams locked
              </p>
            </div>
          )
        ) : paused ? (
          <Toast tone="amber" message="Quiz paused by host. Stand by." />
        ) : expired && !sending && (!autoLockOnTimeout || !selected || autoSubmittedRef.current) ? (
          <Toast
            tone="red"
            message={statusMsg || 'Time up. Not locked, so no answer counted.'}
          />
        ) : (
          <div className="space-y-2">
            {statusMsg && <Toast tone="amber" message={statusMsg} />}
            <div className="flex flex-wrap gap-2">
              <Button
                type="button"
                variant="primary"
                disabled={!selected || inputsDisabled}
                onClick={() => {
                  if (selected) void attemptSubmit(selected, 0);
                }}
                className="min-w-[10rem] flex-1 text-base"
              >
                {sending ? 'SENDING...' : selected ? `LOCK ANSWER (${selected})` : 'LOCK ANSWER'}
              </Button>
              <Button
                type="button"
                variant="secondary"
                className="grow sm:grow-0"
                disabled={inputsDisabled}
                onClick={() => void attemptSubmit('SKIP')}
              >
                Skip question
              </Button>
            </div>
          </div>
        )}
      </div>
    </div>
  );
}
