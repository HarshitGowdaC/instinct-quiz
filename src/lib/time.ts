/**
 * Server-time offset tracker.
 * Computes offset = server_now - (receiptMs - rttMs / 2) and keeps the median of the last 5 samples.
 * Remaining time = questionEndsAtMs - (clientNowMs + offsetMs).
 */

const MAX_SAMPLES = 5;

export function computeMedian(values: readonly number[]): number {
  if (values.length === 0) return 0;
  const sorted = [...values].sort((a, b) => a - b);
  const mid = Math.floor(sorted.length / 2);
  if (sorted.length % 2 === 1) {
    return sorted[mid];
  }
  return Math.round((sorted[mid - 1] + sorted[mid]) / 2);
}

export function computeSampleOffset(
  serverNowIso: string,
  clientSendMs: number,
  clientReceiptMs: number
): number | null {
  const serverMs = Date.parse(serverNowIso);
  if (!Number.isFinite(serverMs)) return null;
  const rtt = Math.max(0, clientReceiptMs - clientSendMs);
  const estimatedClientAtServerTime = clientReceiptMs - rtt / 2;
  return Math.round(serverMs - estimatedClientAtServerTime);
}

export function computeRemainingMs(
  questionEndsAtIso: string | null | undefined,
  offsetMs: number,
  clientNowMs: number = Date.now()
): number {
  if (!questionEndsAtIso) return 0;
  const endsMs = Date.parse(questionEndsAtIso);
  if (!Number.isFinite(endsMs)) return 0;
  const serverNowEstimate = clientNowMs + offsetMs;
  return Math.max(0, endsMs - serverNowEstimate);
}

export class ServerClock {
  private samples: number[] = [];

  recordSample(serverNowIso: string | undefined, clientSendMs: number, clientReceiptMs: number): void {
    if (!serverNowIso) return;
    const offset = computeSampleOffset(serverNowIso, clientSendMs, clientReceiptMs);
    if (offset === null) return;
    this.samples.push(offset);
    if (this.samples.length > MAX_SAMPLES) {
      this.samples.shift();
    }
  }

  getOffsetMs(): number {
    return computeMedian(this.samples);
  }

  getSampleCount(): number {
    return this.samples.length;
  }

  getServerNowMs(clientNowMs: number = Date.now()): number {
    return clientNowMs + this.getOffsetMs();
  }

  getRemainingMs(questionEndsAtIso: string | null | undefined, clientNowMs: number = Date.now()): number {
    return computeRemainingMs(questionEndsAtIso, this.getOffsetMs(), clientNowMs);
  }

  reset(): void {
    this.samples = [];
  }
}

export const sharedServerClock = new ServerClock();

export function formatMs(ms: number): string {
  return `${(ms / 1000).toFixed(1)}s`;
}
