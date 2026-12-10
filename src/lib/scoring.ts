import type { ScoringMode } from './types';

export function calculateSpeedPoints(opts: {
  isCorrect: boolean;
  isVoid?: boolean;
  isUnanswered?: boolean;
  responseMs: number;
  durationMs: number;
  scoringMode: ScoringMode;
  basePoints: number;
  speedBonusMax: number;
}): number {
  if (opts.isVoid || opts.isUnanswered || !opts.isCorrect) {
    return 0;
  }
  if (opts.scoringMode === 'flat') {
    return Math.max(0, opts.basePoints);
  }
  const dur = Math.max(1, opts.durationMs);
  const clamped = Math.max(0, Math.min(dur, opts.responseMs));
  const bonus = Math.round(opts.speedBonusMax * (1 - clamped / dur));
  return Math.max(
    opts.basePoints,
    Math.min(opts.basePoints + opts.speedBonusMax, opts.basePoints + bonus)
  );
}
