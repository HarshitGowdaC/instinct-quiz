interface ToastProps {
  tone?: 'amber' | 'green' | 'red' | 'neutral';
  message: string;
}

const TOAST_STYLES = {
  amber: 'border-[var(--accent-amber)] text-[var(--accent-amber)] bg-[var(--accent-amber)]/10',
  green: 'border-[var(--accent-green)] text-[var(--accent-green)] bg-[var(--accent-green)]/10',
  red: 'border-[var(--accent-red)] text-[var(--accent-red)] bg-[var(--accent-red)]/10',
  neutral: 'border-[var(--border-hairline)] text-[var(--text-primary)] bg-[var(--bg-elevated)]',
};

export function Toast({ tone = 'neutral', message }: ToastProps) {
  return (
    <div
      role="status"
      className={`border px-3.5 py-2.5 font-mono-tech text-xs font-bold tracking-wide ${TOAST_STYLES[tone]}`}
    >
      {message}
    </div>
  );
}
