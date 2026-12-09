import { useEffect, useState, type KeyboardEvent } from 'react';
import { Button } from './Button';

export interface ConfirmDialogProps {
  open: boolean;
  title: string;
  message: string;
  confirmLabel?: string;
  submittingLabel?: string;
  requireText?: string;
  danger?: boolean;
  onConfirm: () => Promise<void> | void;
  onCancel: () => void;
}

export function ConfirmDialog({
  open,
  title,
  message,
  confirmLabel = 'CONFIRM',
  submittingLabel = 'WORKING...',
  requireText,
  danger = false,
  onConfirm,
  onCancel,
}: ConfirmDialogProps) {
  const [typed, setTyped] = useState('');
  const [submitting, setSubmitting] = useState(false);
  const [errorMsg, setErrorMsg] = useState<string | null>(null);

  useEffect(() => {
    if (!open) {
      setTyped('');
      setSubmitting(false);
      setErrorMsg(null);
      return;
    }
    const onKey = (e: globalThis.KeyboardEvent) => {
      if (e.key === 'Escape' && !submitting) {
        onCancel();
      }
    };
    window.addEventListener('keydown', onKey);
    return () => window.removeEventListener('keydown', onKey);
  }, [onCancel, open, submitting]);

  if (!open) return null;

  const expected = requireText?.trim().toUpperCase();
  const canConfirm = !expected || typed.trim().toUpperCase() === expected;

  const handleConfirm = async () => {
    if (!canConfirm || submitting) return;
    setSubmitting(true);
    setErrorMsg(null);
    try {
      await onConfirm();
      setTyped('');
    } catch (err) {
      setErrorMsg(err instanceof Error ? err.message : 'Network error, try again');
    } finally {
      setSubmitting(false);
    }
  };

  const handleInputKeyDown = (e: KeyboardEvent<HTMLInputElement>) => {
    if (e.key === 'Enter' && canConfirm && !submitting) {
      e.preventDefault();
      void handleConfirm();
    }
  };

  return (
    <div
      role="dialog"
      aria-modal="true"
      className="fixed inset-0 z-50 bg-black/80 flex items-center justify-center p-4"
    >
      <div className="w-full max-w-md border border-[var(--border-hairline)] bg-[var(--bg-panel)] p-5 space-y-4">
        <h2
          className={`font-display text-2xl uppercase ${
            danger ? 'text-[var(--accent-red)]' : 'text-[var(--accent-amber)]'
          }`}
        >
          {title}
        </h2>
        <p className="text-sm text-[var(--text-primary)] leading-relaxed">{message}</p>

        {requireText && (
          <div>
            <label className="block font-mono-tech text-[11px] uppercase tracking-wider text-[var(--text-muted)] mb-1.5">
              Type <span className="text-[var(--text-primary)] font-bold">{expected}</span> to confirm
            </label>
            <input
              type="text"
              autoFocus
              autoComplete="off"
              autoCapitalize="characters"
              spellCheck={false}
              value={typed}
              onChange={(e) => setTyped(e.target.value)}
              onInput={(e) => setTyped((e.target as HTMLInputElement).value)}
              onPaste={(e) => {
                e.preventDefault();
                setTyped(e.clipboardData.getData('text'));
              }}
              onKeyDown={handleInputKeyDown}
              placeholder={expected}
              className="w-full border border-[var(--border-hairline)] bg-[var(--bg-console)] px-3 py-2.5 font-mono-tech text-sm text-[var(--text-primary)] uppercase focus:border-[var(--accent-amber)] focus:outline-none"
            />
          </div>
        )}

        {errorMsg && (
          <div
            role="alert"
            className="border border-[var(--accent-red)] bg-[var(--accent-red)]/15 px-3 py-2 font-mono-tech text-xs font-bold text-[var(--accent-red)]"
          >
            {errorMsg}
          </div>
        )}

        <div className="flex items-center justify-end gap-3 pt-2">
          <Button
            type="button"
            variant="secondary"
            disabled={submitting}
            onClick={() => {
              setTyped('');
              setErrorMsg(null);
              onCancel();
            }}
          >
            CANCEL
          </Button>
          <Button
            type="button"
            variant={danger ? 'danger' : 'primary'}
            disabled={!canConfirm || submitting}
            onClick={() => void handleConfirm()}
          >
            {submitting ? submittingLabel : confirmLabel}
          </Button>
        </div>
      </div>
    </div>
  );
}

export { ConfirmDialog as Modal };
