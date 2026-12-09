interface HazardBarProps {
  compact?: boolean;
}

export function HazardBar({ compact = false }: HazardBarProps) {
  return (
    <div
      aria-hidden="true"
      className={`w-full border-y-2 border-black ${
        compact ? 'h-2.5 hazard-stripe-sm' : 'h-4 hazard-stripe'
      }`}
    />
  );
}
