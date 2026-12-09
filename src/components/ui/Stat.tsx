interface StatProps {
  label: string;
  value: string | number;
  sub?: string;
  accent?: 'default' | 'amber' | 'green' | 'red';
}

const ACCENT_CLASSES = {
  default: 'text-[var(--text-primary)]',
  amber: 'text-[var(--accent-amber)]',
  green: 'text-[var(--accent-green)]',
  red: 'text-[var(--accent-red)]',
};

export function Stat({ label, value, sub, accent = 'default' }: StatProps) {
  return (
    <div>
      <p className="font-mono-tech text-[11px] font-bold uppercase tracking-widest text-[var(--text-muted)]">
        {label}
      </p>
      <p className={`font-display text-3xl sm:text-4xl tabular-nums leading-tight ${ACCENT_CLASSES[accent]}`}>
        {value}
      </p>
      {sub && <p className="font-mono-tech text-[11px] text-[var(--text-muted)] mt-0.5">{sub}</p>}
    </div>
  );
}
