import { describe, expect, it } from 'vitest';
import {
  ServerClock,
  computeMedian,
  computeRemainingMs,
  computeSampleOffset,
} from './time';

describe('server-time offset module', () => {
  it('computes median for odd and even sample counts', () => {
    expect(computeMedian([])).toBe(0);
    expect(computeMedian([100])).toBe(100);
    expect(computeMedian([300, 100, 200])).toBe(200);
    expect(computeMedian([100, 200, 300, 400])).toBe(250);
  });

  it('subtracts half the round-trip time when calculating sample offset', () => {
    const serverIso = new Date(1_700_000_010_000).toISOString();
    // Client clock is 5s behind server; RTT is 200ms (send=4900, receipt=5100 -> midpoint=5000)
    const offset = computeSampleOffset(serverIso, 1_700_000_004_900, 1_700_000_005_100);
    expect(offset).toBe(5000);
  });

  it('keeps only the last 5 samples and resists single network spike', () => {
    const clock = new ServerClock();
    const base = 1_700_000_000_000;

    // 4 normal samples with +2000ms skew
    for (let i = 0; i < 4; i++) {
      const serverIso = new Date(base + 2000 + i * 1000).toISOString();
      clock.recordSample(serverIso, base + i * 1000 - 20, base + i * 1000 + 20);
    }
    // 1 huge spike (+20000ms)
    clock.recordSample(new Date(base + 20000).toISOString(), base, base + 100);

    expect(clock.getSampleCount()).toBe(5);
    expect(clock.getOffsetMs()).toBe(2000);

    // Push 2 more normal samples -> spike shifts out
    clock.recordSample(new Date(base + 7000).toISOString(), base + 5000, base + 5020);
    clock.recordSample(new Date(base + 8000).toISOString(), base + 6000, base + 6020);
    expect(clock.getSampleCount()).toBe(5);
    expect(clock.getOffsetMs()).toBe(2000);
  });

  it('computes accurate remaining time even when device clock is skewed', () => {
    const clock = new ServerClock();
    const realServerNow = 1_700_000_060_000;
    const skewedPhoneNow = realServerNow - 120_000; // phone clock is 2 minutes slow

    clock.recordSample(
      new Date(realServerNow).toISOString(),
      skewedPhoneNow - 25,
      skewedPhoneNow + 25
    );

    const endsAt = new Date(realServerNow + 45_000).toISOString();
    expect(clock.getRemainingMs(endsAt, skewedPhoneNow)).toBe(45_000);
    expect(computeRemainingMs(endsAt, clock.getOffsetMs(), skewedPhoneNow + 50_000)).toBe(0);
  });

  it('server timer wins when device clock is 5 minutes fast or 5 minutes slow', () => {
    const realServerNow = 1_700_000_100_000;
    const endsAt = new Date(realServerNow + 30_000).toISOString();

    for (const skewMs of [300_000, -300_000]) {
      const clock = new ServerClock();
      const origNow = Date.now;
      Date.now = () => realServerNow + skewMs;
      try {
        clock.recordSample(
          new Date(realServerNow).toISOString(),
          Date.now() - 20,
          Date.now() + 20
        );
        expect(clock.getRemainingMs(endsAt)).toBe(30_000);
      } finally {
        Date.now = origNow;
      }
    }
  });
});
