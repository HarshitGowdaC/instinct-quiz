import type { ReactNode } from 'react';

interface TableProps {
  headers: string[];
  children: ReactNode;
  maxHeightClass?: string;
}

export function Table({ headers, children, maxHeightClass = 'max-h-[420px]' }: TableProps) {
  return (
    <div className={`border border-[var(--border-hairline)] bg-[var(--bg-panel)] overflow-auto ${maxHeightClass}`}>
      <table className="w-full text-left border-collapse font-mono-tech text-xs">
        <thead className="sticky top-0 z-10 bg-[var(--bg-elevated)] border-b border-[var(--border-hairline)]">
          <tr>
            {headers.map((h) => (
              <th
                key={h}
                className="px-3 py-2.5 font-bold uppercase tracking-wider text-[11px] text-[var(--text-muted)] whitespace-nowrap"
              >
                {h}
              </th>
            ))}
          </tr>
        </thead>
        <tbody className="divide-y divide-[var(--border-hairline)]">{children}</tbody>
      </table>
    </div>
  );
}
