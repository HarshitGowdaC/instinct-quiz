import { useEffect, useState } from 'react';
import { sharedServerClock } from '../lib/time';

interface CountdownTimerProps {
  endsAt: string | null | undefined;
  durationS: number;
  showHintAt10s?: boolean;
  hasLocked?: boolean;
  onExpire?: () => void;
  size?: 'normal' | 'projector';
}

export function CountdownTimer({
  endsAt,
  durationS,
  showHintAt10s = false,
  hasLocked = false,
  onExpire,
  size = 'normal',
}: CountdownTimerProps) {
  const [remainingMs, setRemainingMs] = useState<number>(() =>
    sharedServerClock.getRemainingMs(endsAt)
  );

  useEffect(() => {
    const update = () => {
      const rem = sharedServerClock.getRemainingMs(endsAt);
      setRemainingMs(rem);
      if (rem <= 0 && endsAt && onExpire) {
        onExpire();
      }
    };

    update();
    const id = window.setInterval(update, 100);
    const onVis = () => {
      if (document.visibilityState === 'visible') {
        update();
      }
    };
    document.addEventListener('visibilitychange', onVis);
    return () => {
      window.clearInterval(id);
      document.removeEventListener('visibilitychange', onVis);
    };
  }, [endsAt, onExpire]);

  const remainingSec = Math.ceil(remainingMs / 1000);
  const totalMs = Math.max(1000, durationS * 1000);
  const pct = Math.max(0, Math.min(100, (remainingMs / totalMs) * 100));

  const isRed = remainingSec <= 10 && remainingSec > 0;
  const isAmber = remainingSec <= 20 && remainingSec > 10;

  const textColor = isRed
    ? 'text-red-600 animate-urgent'
    : isAmber
    ? 'text-amber-600'
    : 'text-black';

  const barColor = isRed
    ? 'bg-red-600'
    : isAmber
    ? 'bg-amber-500'
    : 'bg-black';

  return (
    <div className="w-full">
      <div className="flex items-baseline justify-between gap-2 mb-1">
        <span className="text-xs font-bold uppercase tracking-wider">TIME REMAINING</span>
        <span
          className={`font-display tabular-nums leading-none ${textColor} ${
            size === 'projector' ? 'text-7xl sm:text-8xl' : 'text-4xl sm:text-5xl'
          }`}
        >
          {String(Math.max(0, remainingSec)).padStart(2, '0')}s
        </span>
      </div>

      <div className="w-full h-3.5 border-2 border-black bg-white overflow-hidden">
        <div
          className={`h-full transition-all duration-100 ${barColor}`}
          style={{ width: `${pct}%` }}
        />
      </div>

      {showHintAt10s && !hasLocked && remainingSec > 0 && remainingSec <= 10 && (
        <p className="mt-1.5 text-xs font-bold text-red-600 uppercase tracking-wider">
          Select, then press LOCK
        </p>
      )}
    </div>
  );
}
