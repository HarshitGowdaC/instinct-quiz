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
 * Client-side driver for automatic question flow.
 * Calls advance_event() with 0-700ms jitter when a phase deadline passes or all active teams lock.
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
  const firedKeyRef = useRef<string>('');

  useEffect(() => {
    if (!enabled || paused || !flowPhase || flowPhase === 'lobby' || flowPhase === 'finished') {
      return;
    }

    const deadline = flowPhase === 'open' ? questionEndsAt : phaseEndsAt;
    if (!deadline) return;

    let cancelled = false;
    let timerId: number | null = null;

    const triggerAdvance = async (attempt = 0) => {
      if (cancelled) return;
      try {
        await rpc.advanceEvent();
        if (!cancelled) {
          onAdvancedRef.current();
        }
      } catch {
        if (!cancelled && attempt < 4) {
          const delay = Math.min(3000, 400 * Math.pow(2, attempt) + Math.floor(Math.random() * 250));
          timerId = window.setTimeout(() => void triggerAdvance(attempt + 1), delay);
        }
      }
    };

    const remMs = sharedServerClock.getRemainingMs(deadline);
    const key = `${flowPhase}:${questionNo}:${deadline}:${allActiveLocked ? '1' : '0'}`;
    const jitter = Math.floor(Math.random() * 700);

    if (allActiveLocked && flowPhase === 'open') {
      if (firedKeyRef.current !== key) {
        firedKeyRef.current = key;
        timerId = window.setTimeout(() => void triggerAdvance(0), jitter);
      }
    } else if (remMs <= 0) {
      if (firedKeyRef.current !== key) {
        firedKeyRef.current = key;
        timerId = window.setTimeout(() => void triggerAdvance(0), jitter);
      }
    } else {
      timerId = window.setTimeout(() => {
        if (!cancelled) {
          firedKeyRef.current = key;
          void triggerAdvance(0);
        }
      }, remMs + jitter);
    }

    return () => {
      cancelled = true;
      if (timerId !== null) window.clearTimeout(timerId);
    };
  }, [allActiveLocked, enabled, flowPhase, paused, phaseEndsAt, questionEndsAt, questionNo]);
}
