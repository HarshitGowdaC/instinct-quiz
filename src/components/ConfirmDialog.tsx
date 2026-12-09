interface ConfirmDialogProps {
  open: boolean;
  title: string;
  message: string;
  confirmLabel?: string;
  cancelLabel?: string;
  onConfirm: () => void;
  onCancel: () => void;
}

export function ConfirmDialog({
  open,
  title,
  message,
  confirmLabel = 'CONFIRM',
  cancelLabel = 'CANCEL',
  onConfirm,
  onCancel,
}: ConfirmDialogProps) {
  if (!open) return null;

  return (
    <div
      role="dialog"
      aria-modal="true"
      className="fixed inset-0 z-50 bg-black/70 flex items-center justify-center p-4"
    >
      <div className="w-full max-w-md bg-white border-4 border-black p-5 shadow-none">
        <h2 className="font-display text-2xl uppercase tracking-wide mb-2">{title}</h2>
        <p className="text-sm mb-5 leading-relaxed">{message}</p>
        <div className="flex items-center justify-end gap-3">
          <button
            type="button"
            onClick={onCancel}
            className="px-4 py-2.5 border-2 border-black bg-white text-black font-bold text-xs uppercase tracking-wider hover:bg-neutral-100"
          >
            {cancelLabel}
          </button>
          <button
            type="button"
            onClick={onConfirm}
            className="px-4 py-2.5 border-2 border-black bg-black text-white font-bold text-xs uppercase tracking-wider hover:bg-neutral-800"
          >
            {confirmLabel}
          </button>
        </div>
      </div>
    </div>
  );
}
