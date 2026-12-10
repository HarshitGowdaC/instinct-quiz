import { useEffect, useMemo, useState } from 'react';
import QRCode from 'qrcode';
import { Button, Panel } from '../../components/ui';
import type { AdminTeamRow } from '../../lib/types';

interface AdminPrintCodesProps {
  teams: AdminTeamRow[];
}

export function AdminPrintCodes({ teams }: AdminPrintCodesProps) {
  const active = useMemo(
    () => teams.filter((t) => t.status === 'active' && !t.is_test),
    [teams]
  );
  const teamSignature = useMemo(
    () => active.map((t) => `${t.id}:${t.team_code}`).join('|'),
    [active]
  );
  const [qrMap, setQrMap] = useState<Record<string, string>>({});

  useEffect(() => {
    let cancelled = false;
    const origin = typeof window !== 'undefined' ? window.location.origin : '';
    const generateAll = async () => {
      const next: Record<string, string> = {};
      for (const t of active) {
        try {
          next[t.id] = await QRCode.toDataURL(`${origin}/#${t.team_code}`, {
            width: 112,
            margin: 1,
            color: { dark: '#000000', light: '#FFFFFF' },
          });
        } catch {
          // ignore individual QR error
        }
      }
      if (!cancelled) setQrMap(next);
    };
    if (active.length > 0) {
      void generateAll();
    } else {
      setQrMap({});
    }
    return () => {
      cancelled = true;
    };
    // Keyed by stable signature to avoid regenerating QR codes on every 3s poll
    // eslint-disable-next-line react-hooks/exhaustive-deps
  }, [teamSignature]);

  return (
    <div className="space-y-4">
      <div className="no-print">
        <Panel
          label="PRINT TEAM CODES (8 PER A4 PAGE)"
          rightSlot={
            <Button type="button" disabled={active.length === 0} onClick={() => window.print()}>
              PRINT CARDS
            </Button>
          }
        >
          <p className="font-mono-tech text-xs text-[var(--text-muted)]">
            A4 cut-friendly cards ({active.length} active teams). Scanning the QR code opens login
            with the code in the URL fragment (<code>#CODE</code>) and removes it immediately.
          </p>
        </Panel>
      </div>

      {active.length === 0 ? (
        <Panel label="NO ACTIVE TEAMS">
          <p className="font-mono-tech text-xs text-[var(--text-muted)]">
            Add or import non-test teams in the TEAMS tab to generate printable QR code cards.
          </p>
        </Panel>
      ) : (
        <div className="grid grid-cols-1 sm:grid-cols-2 gap-3 print:grid-cols-2 print:gap-2">
          {active.map((t) => (
            <div
              key={t.id}
              className="border-2 border-dashed border-[var(--border-hairline)] print:border-black p-3.5 bg-[var(--bg-panel)] print:bg-white print:text-black break-inside-avoid flex items-center justify-between gap-3 min-h-[145px]"
            >
              <div className="min-w-0 flex-1 space-y-1.5">
                <p className="font-mono-tech text-[10px] font-bold uppercase tracking-wider text-[var(--text-muted)] print:text-black">
                  THE INSTINCT // ROUND 1
                </p>
                <p className="font-bold text-base truncate">{t.team_name}</p>
                {t.members && (
                  <p className="text-[11px] text-[var(--text-muted)] print:text-black truncate">
                    {t.members}
                  </p>
                )}
                <div className="pt-1">
                  <span className="font-mono-tech text-2xl font-bold tracking-[0.25em] text-[var(--accent-amber)] print:text-black">
                    {t.team_code}
                  </span>
                </div>
              </div>

              {qrMap[t.id] && (
                <img
                  src={qrMap[t.id]}
                  alt={`QR for ${t.team_name}`}
                  className="w-24 h-24 shrink-0 border border-black bg-white p-0.5"
                />
              )}
            </div>
          ))}
        </div>
      )}
    </div>
  );
}
