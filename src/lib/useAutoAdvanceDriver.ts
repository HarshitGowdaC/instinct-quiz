import { useEffect, useRef } from 'react';
import { rpc } from './rpc';
import { sharedServerClock } from './time';
import type { FlowPhase } from './types';

interface UseAutoAdvanceDriverOptions {
  enabled: boolean;
  paused: boolean;
  flowPhase?: FlowPhase;
  questionNo: number;
  questionEndsAt?: string | null;
  phaseEndsAt?: string | null;
  allActiveLocked?: boolean;
  onAdvanced: () => void;
}

/**
 * Client-side driver for automatic question flow (SYNCED mode only).
 * Calls advance_event() with 0-700ms jitter when a phase deadline passes or all active teams lock.
 * Keeps scheduling until the server transitions phase, so min_open_seconds never stalls the flow.
 */
export function useAutoAdvanceDriver({
  enabled,
  paused,
  flowPhase,
  questionNo,
  questionEndsAt,
  phaseEndsAt,
  allActiveLocked,
  onAdvanced,
}: UseAutoAdvanceDriverOptions): void {
  const onAdvancedRef = useRef(onAdvanced);
  onAdvancedRef.current = onAdvanced;
  const transitionedKeyRef = useRef<string>('');

  useEffect(() => {
    if (!enabled || paused || !flowPhase || flowPhase === 'lobby' || flowPhase === 'finished') {
      return;
    }

    const deadline = flowPhase === 'open' ? questionEndsAt : phaseEndsAt;
    if (!deadline) return;

    const phaseKey = `${flowPhase}:${questionNo}:${deadline}`;
    if (transitionedKeyRef.current === phaseKey) return;

    let cancelled = false;
    const timers: number[] = [];

    const clearAll = () => {
      for (const id of timers) window.clearTimeout(id);
      timers.length = 0;
    };

    const triggerAdvance = async (attempt = 0, allowEarlyRetry = false) => {
      if (cancelled || transitionedKeyRef.current === phaseKey) return;
      try {
        const res = await rpc.advanceEvent();
        if (cancelled) return;
        const transitioned =
          res.flow_phase !== flowPhase || res.current_question_no !== questionNo;
        if (transitioned) {
          transitionedKeyRef.current = phaseKey;
          onAdvancedRef.current();
          return;
        }
        // Server refused transition because min_open_seconds or clock skew hasn't elapsed yet.
        // Retry if early-locked OR if client clock hit deadline slightly before server clock.
        if (allowEarlyRetry && sharedServerClock.getRemainingMs(deadline) > 1500) {
          const retryMs = 2000 + Math.floor(Math.random() * 600);
          timers.push(window.setTimeout(() => void triggerAdvance(0, true), retryMs));
        } else if (!allowEarlyRetry && attempt < 3) {
          const skewRetryMs = 500 + Math.floor(Math.random() * 400);
          timers.push(window.setTimeout(() => void triggerAdvance(attempt + 1, false), skewRetryMs));
        } else {
          onAdvancedRef.current();
        }
      } catch {
        if (!cancelled && attempt < 4) {
          const delay = Math.min(3000, 400 * Math.pow(2, attempt) + Math.floor(Math.random() * 250));
          timers.push(window.setTimeout(() => void triggerAdvance(attempt + 1, allowEarlyRetry), delay));
        }
      }
    };

    const remMs = sharedServerClock.getRemainingMs(deadline);
    const jitter = Math.floor(Math.random() * 700);

    // Always schedule the hard deadline timer so even if early retry stops or errors, deadline closes the phase.
    if (remMs > 0) {
      timers.push(window.setTimeout(() => void triggerAdvance(0, false), remMs + jitter));
    }

    if (remMs <= 0) {
      timers.push(window.setTimeout(() => void triggerAdvance(0, false), jitter));
    } else if (allActiveLocked && flowPhase === 'open') {
      timers.push(window.setTimeout(() => void triggerAdvance(0, true), jitter));
    }

    return () => {
      cancelled = true;
      clearAll();
    };
  }, [allActiveLocked, enabled, flowPhase, paused, phaseEndsAt, questionEndsAt, questionNo]);
}
