import { useCallback, useEffect, useRef, useState } from 'react';
import { CountdownTimer } from '../../components/CountdownTimer';
import { rpc } from '../../lib/rpc';
import { sharedServerClock } from '../../lib/time';
import type { OptionLetter, QuestionPayload } from '../../lib/types';

interface QuestionScreenProps {
  token: string;
  question: QuestionPayload | null;
  endsAt: string | null | undefined;
  durationS: number;
  graceMs: number;
  autoLockOnTimeout: boolean;
  serverLockedOption: OptionLetter | null;
  onLocked: (opt: OptionLetter) => void;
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
  question,
  endsAt,
  durationS,
  graceMs,
  autoLockOnTimeout,
  serverLockedOption,
  onLocked,
  onSessionReplaced,
}: QuestionScreenProps) {
  const [selected, setSelected] = useState<OptionLetter | null>(serverLockedOption);
  const [lockedOption, setLockedOption] = useState<OptionLetter | null>(serverLockedOption);
  const [sending, setSending] = useState(false);
  const [statusMsg, setStatusMsg] = useState<string | null>(null);
  const [expired, setExpired] = useState(false);
  const retryTimerRef = useRef<number | null>(null);
  const autoSubmittedRef = useRef(false);

  useEffect(() => {
    setSelected(serverLockedOption);
    setLockedOption(serverLockedOption);
    setSending(false);
    setStatusMsg(null);
    setExpired(false);
    autoSubmittedRef.current = false;
    return () => {
      if (retryTimerRef.current) window.clearTimeout(retryTimerRef.current);
    };
  }, [question?.question_no, serverLockedOption]);

  const attemptSubmit = useCallback(
    async (opt: OptionLetter, attempt = 0) => {
      if (!question) return;
      setSending(true);
      setStatusMsg('Sending...');

      try {
        const res = await rpc.submitAnswer(token, question.question_no, opt);
        if (res.ok && (res.status === 'LOCKED' || res.status === 'ALREADY_LOCKED')) {
          const finalOpt = res.option ?? opt;
          setLockedOption(finalOpt);
          setSelected(finalOpt);
          setSending(false);
          setStatusMsg(null);
          onLocked(finalOpt);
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
          setStatusMsg('Time up. Deadline passed before lock reached the server.');
          return;
        }

        setSending(false);
        setStatusMsg('Could not lock answer. Tap LOCK ANSWER again.');
      } catch {
        const endsMs = endsAt ? Date.parse(endsAt) : 0;
        const stillInGrace =
          endsMs > 0 && sharedServerClock.getServerNowMs() <= endsMs + graceMs;

        if (stillInGrace) {
          const delay = Math.min(3000, 400 * Math.pow(2, attempt));
          setStatusMsg('Sending... retrying connection');
          retryTimerRef.current = window.setTimeout(() => {
            void attemptSubmit(opt, attempt + 1);
          }, delay);
        } else {
          setSending(false);
          setExpired(true);
          setStatusMsg('Network lost past deadline. Answer not locked.');
        }
      }
    },
    [endsAt, graceMs, onLocked, onSessionReplaced, question, token]
  );

  const handleExpire = useCallback(() => {
    setExpired(true);
    if (
      autoLockOnTimeout &&
      selected &&
      !lockedOption &&
      !sending &&
      !autoSubmittedRef.current
    ) {
      autoSubmittedRef.current = true;
      void attemptSubmit(selected, 0);
    }
  }, [attemptSubmit, autoLockOnTimeout, lockedOption, selected, sending]);

  if (!question) {
    return (
      <div className="border-4 border-black bg-white p-6 text-center">
        <p className="font-bold text-sm uppercase">LOADING QUESTION...</p>
      </div>
    );
  }

  const isLocked = lockedOption !== null;
  const inputsDisabled = isLocked || sending || expired;

  return (
    <div className="space-y-4">
      <div className="border-4 border-black bg-white p-4 space-y-3">
        <div className="flex items-center justify-between border-b-2 border-black pb-2">
          <span className="font-display text-2xl uppercase">
            QUESTION {question.question_no} / 15
          </span>
          {isLocked && (
            <span className="bg-black text-white px-2.5 py-1 text-xs font-bold uppercase">
              ✓ LOCKED
            </span>
          )}
        </div>

        <CountdownTimer
          endsAt={endsAt}
          durationS={durationS}
          showHintAt10s={!isLocked && !expired}
          hasLocked={isLocked}
          onExpire={handleExpire}
        />
      </div>

      <div className="border-4 border-black bg-white p-4 sm:p-5">
        <p className="text-base sm:text-lg font-bold leading-snug mb-4">{question.body}</p>

        <div className="space-y-3">
          {OPTIONS.map(({ key, field }) => {
            const isSelected = selected === key;
            const isThisLocked = lockedOption === key;

            return (
              <button
                key={key}
                type="button"
                disabled={inputsDisabled}
                onClick={() => {
                  if (!inputsDisabled) setSelected(key);
                }}
                onContextMenu={(e) => e.preventDefault()}
                className={`w-full min-h-[56px] p-3.5 border-3 border-black text-left flex items-start gap-3 transition-colors ${
                  isSelected
                    ? 'bg-black text-white'
                    : 'bg-white text-black hover:bg-neutral-100'
                } ${inputsDisabled && !isSelected ? 'opacity-50' : ''}`}
              >
                <span
                  className={`w-7 h-7 shrink-0 border-2 flex items-center justify-center font-bold text-sm ${
                    isSelected
                      ? 'border-white bg-white text-black'
                      : 'border-black bg-white text-black'
                  }`}
                >
                  {isThisLocked ? '✓' : key}
                </span>
                <span className="text-sm sm:text-base font-bold leading-snug">
                  {String(question[field])}
                </span>
              </button>
            );
          })}
        </div>
      </div>

      {isLocked ? (
        <div
          role="status"
          className="border-4 border-black bg-black text-white p-4 text-center font-bold uppercase tracking-wider text-sm"
        >
          ✓ ANSWER LOCKED. Wait for others.
        </div>
      ) : expired && !sending && !autoLockOnTimeout ? (
        <div
          role="status"
          className="border-4 border-black bg-white p-4 text-center font-bold uppercase text-sm"
        >
          {statusMsg || 'Time up. Not locked, so no answer counted.'}
        </div>
      ) : (
        <div className="space-y-2">
          {statusMsg && (
            <div className="border-2 border-black bg-neutral-100 p-2.5 text-center text-xs font-bold uppercase">
              {statusMsg}
            </div>
          )}
          <button
            type="button"
            disabled={!selected || inputsDisabled}
            onClick={() => {
              if (selected) void attemptSubmit(selected, 0);
            }}
            onContextMenu={(e) => e.preventDefault()}
            className="w-full min-h-[60px] bg-black text-white font-display text-2xl tracking-wider uppercase border-4 border-black disabled:opacity-35 active:translate-y-0.5"
          >
            {sending ? 'SENDING...' : 'LOCK ANSWER'}
          </button>
        </div>
      )}
    </div>
  );
}
