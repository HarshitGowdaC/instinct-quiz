import type { ButtonHTMLAttributes, ReactNode } from 'react';

type ButtonVariant = 'primary' | 'secondary' | 'danger' | 'safe';

interface ButtonProps extends ButtonHTMLAttributes<HTMLButtonElement> {
  variant?: ButtonVariant;
  fullWidth?: boolean;
  children: ReactNode;
}

const VARIANT_CLASSES: Record<ButtonVariant, string> = {
  primary:
    'bg-[var(--accent-amber)] text-[var(--bg-console)] border-[var(--accent-amber)] hover:brightness-110',
  secondary:
    'bg-[var(--bg-elevated)] text-[var(--text-primary)] border-[var(--border-hairline)] hover:border-[var(--text-muted)]',
  danger:
    'bg-[var(--accent-red)] text-white border-[var(--accent-red)] hover:brightness-110 cursor-pointer',
  safe:
    'bg-[var(--accent-green)] text-[var(--bg-console)] border-[var(--accent-green)] hover:brightness-110',
};

export function Button({
  variant = 'primary',
  fullWidth = false,
  className = '',
  children,
  ...rest
}: ButtonProps) {
  return (
    <button
      {...rest}
      className={`min-h-[48px] px-4 py-2.5 border font-mono-tech text-xs sm:text-sm font-bold uppercase tracking-wider transition-all duration-150 disabled:opacity-35 disabled:cursor-not-allowed active:translate-y-px ${
        VARIANT_CLASSES[variant]
      } ${fullWidth ? 'w-full' : ''} ${className}`}
    >
      {children}
    </button>
  );
}
