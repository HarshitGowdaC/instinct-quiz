import { describe, expect, it } from 'vitest';
import { calculateSpeedPoints } from './scoring';

describe('speed-based scoring formula', () => {
  const base = {
    isCorrect: true,
    durationMs: 60_000,
    scoringMode: 'speed' as const,
    basePoints: 500,
    speedBonusMax: 500,
  };

  it('matches spec examples and boundaries (0ms, 1ms, 10s, 40s, 60s)', () => {
    expect(calculateSpeedPoints({ ...base, responseMs: 0 })).toBe(1000);
    expect(calculateSpeedPoints({ ...base, responseMs: 1 })).toBe(1000);
    expect(calculateSpeedPoints({ ...base, responseMs: 10_000 })).toBe(917);
    expect(calculateSpeedPoints({ ...base, responseMs: 40_000 })).toBe(667);
    expect(calculateSpeedPoints({ ...base, responseMs: 60_000 })).toBe(500);
    // Clamped above durationMs (e.g. grace period)
    expect(calculateSpeedPoints({ ...base, responseMs: 61_200 })).toBe(500);
  });

  it('returns 0 for wrong, unanswered, or voided questions', () => {
    expect(calculateSpeedPoints({ ...base, isCorrect: false, responseMs: 5000 })).toBe(0);
    expect(calculateSpeedPoints({ ...base, isUnanswered: true, responseMs: 60_000 })).toBe(0);
    expect(calculateSpeedPoints({ ...base, isVoid: true, responseMs: 5000 })).toBe(0);
  });

  it('returns basePoints in flat mode', () => {
    expect(
      calculateSpeedPoints({ ...base, scoringMode: 'flat', responseMs: 40_000 })
    ).toBe(500);
    expect(
      calculateSpeedPoints({ ...base, scoringMode: 'flat', basePoints: 10, responseMs: 40_000 })
    ).toBe(10);
  });
});
