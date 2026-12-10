import { useEffect, useState } from 'react';
import { Badge, Button, Panel, Table } from '../../components/ui';
import { rpc } from '../../lib/rpc';
import type { AdminTeamRow, EventLogRow, OptionLetter } from '../../lib/types';

interface AdminIntegrityPanelProps {
  teams: AdminTeamRow[];
  announcement: string | null | undefined;
  practiceActive: boolean;
  recentLog: EventLogRow[];
  busy: boolean;
  onRunAction: (
    fn: () => Promise<{ ok?: boolean; error?: string; warning?: string | null }>,
    successText?: string
  ) => Promise<void>;
}

export function AdminIntegrityPanel({
  teams,
  announcement,
  practiceActive,
  recentLog,
  busy,
  onRunAction,
}: AdminIntegrityPanelProps) {
  const activeTeams = teams.filter((t) => t.status === 'active');
  const [announceText, setAnnounceText] = useState('');
  const [voidQno, setVoidQno] = useState(1);
  const [voidMode, setVoidMode] = useState<'none' | 'exclude' | 'award_all'>('exclude');
  const [voidReason, setVoidReason] = useState('');
  const [altQno, setAltQno] = useState(1);
  const [altOption, setAltOption] = useState<OptionLetter>('A');
  const [altReason, setAltReason] = useState('');
  const [adjTeamId, setAdjTeamId] = useState(activeTeams[0]?.id ?? '');
  const [adjDelta, setAdjDelta] = useState(0);
  const [adjReason, setAdjReason] = useState('');

  useEffect(() => {
    if (!adjTeamId && activeTeams[0]?.id) {
      setAdjTeamId(activeTeams[0].id);
    }
  }, [activeTeams, adjTeamId]);

  const effectiveTeamId = adjTeamId || activeTeams[0]?.id || '';

  return (
    <div className="space-y-4">
      <div className="grid grid-cols-1 lg:grid-cols-2 gap-4">
        <Panel
          label="BROADCAST ANNOUNCEMENT (MAX 140 CHARS)"
          rightSlot={
            announcement ? <Badge tone="amber">LIVE</Badge> : <Badge tone="neutral">NONE</Badge>
          }
        >
          <div className="space-y-3">
            {announcement && (
              <div className="border border-[var(--accent-amber)] bg-[var(--accent-amber)]/10 px-3 py-2 text-xs font-mono-tech">
                ACTIVE: {announcement}
              </div>
            )}
            <input
              type="text"
              maxLength={140}
              value={announceText}
              onChange={(e) => setAnnounceText(e.target.value)}
              placeholder="Broadcast message to all teams & projector..."
              className="w-full border border-[var(--border-hairline)] bg-[var(--bg-console)] px-3 py-2 text-sm"
            />
            <div className="flex flex-wrap gap-2">
              <Button
                type="button"
                disabled={busy || !announceText.trim()}
                onClick={() =>
                  void onRunAction(async () => {
                    const res = await rpc.adminPostAnnouncement(announceText.trim());
                    if (res.ok) setAnnounceText('');
                    return res;
                  }, 'Announcement broadcast.')
                }
              >
                POST ANNOUNCEMENT
              </Button>
              <Button
                type="button"
                variant="secondary"
                disabled={busy || !announcement}
                onClick={() =>
                  void onRunAction(() => rpc.adminClearAnnouncement(), 'Announcement cleared.')
                }
              >
                CLEAR
              </Button>
              <Button
                type="button"
                variant={practiceActive ? 'danger' : 'secondary'}
                disabled={busy}
                onClick={() =>
                  void onRunAction(
                    () => rpc.adminSetPractice(!practiceActive),
                    practiceActive ? 'Practice stopped.' : 'Practice question live.'
                  )
                }
              >
                {practiceActive ? 'STOP PRACTICE Q0' : 'START PRACTICE Q0'}
              </Button>
            </div>
          </div>
        </Panel>

        <Panel label="INTEGRITY // VOID & SCORE ADJUSTMENTS">
          <div className="space-y-3 text-xs font-mono-tech">
            <div className="grid grid-cols-1 sm:grid-cols-4 gap-2 items-center">
              <span className="text-[var(--text-muted)]">VOID Q#:</span>
              <input
                type="number"
                min={1}
                max={15}
                value={voidQno}
                onChange={(e) => setVoidQno(Number(e.target.value))}
                className="border border-[var(--border-hairline)] bg-[var(--bg-console)] px-2 py-1.5"
              />
              <select
                value={voidMode}
                onChange={(e) => setVoidMode(e.target.value as 'none' | 'exclude' | 'award_all')}
                className="border border-[var(--border-hairline)] bg-[var(--bg-console)] px-2 py-1.5"
              >
                <option value="exclude">EXCLUDE</option>
                <option value="award_all">AWARD ALL</option>
                <option value="none">RESTORE</option>
              </select>
              <Button
                type="button"
                size="sm"
                variant="secondary"
                disabled={busy || !voidReason.trim()}
                onClick={() =>
                  void onRunAction(async () => {
                    const res = await rpc.adminVoidQuestion(voidQno, voidMode, voidReason.trim());
                    if (res.ok) setVoidReason('');
                    return res;
                  }, `Question ${voidQno} updated (${voidMode}).`)
                }
              >
                APPLY VOID
              </Button>
            </div>
            <input
              type="text"
              value={voidReason}
              onChange={(e) => setVoidReason(e.target.value)}
              placeholder="Mandatory reason for void/restore..."
              className="w-full border border-[var(--border-hairline)] bg-[var(--bg-console)] px-2.5 py-1.5"
            />

            <div className="border-t border-[var(--border-hairline)] pt-2.5 grid grid-cols-1 sm:grid-cols-4 gap-2 items-center">
              <span className="text-[var(--text-muted)]">ALT KEY Q#:</span>
              <input
                type="number"
                min={1}
                max={15}
                value={altQno}
                onChange={(e) => setAltQno(Number(e.target.value))}
                className="border border-[var(--border-hairline)] bg-[var(--bg-console)] px-2 py-1.5"
              />
              <select
                value={altOption}
                onChange={(e) => setAltOption(e.target.value as OptionLetter)}
                className="border border-[var(--border-hairline)] bg-[var(--bg-console)] px-2 py-1.5"
              >
                <option value="A">OPTION A</option>
                <option value="B">OPTION B</option>
                <option value="C">OPTION C</option>
                <option value="D">OPTION D</option>
              </select>
              <Button
                type="button"
                size="sm"
                variant="secondary"
                disabled={busy || !altReason.trim()}
                onClick={() =>
                  void onRunAction(async () => {
                    const res = await rpc.adminAddAcceptedAnswer(
                      altQno,
                      altOption,
                      altReason.trim()
                    );
                    if (res.ok) setAltReason('');
                    return res;
                  }, `Added accepted answer ${altOption} for Q${altQno}.`)
                }
              >
                ADD KEY
              </Button>
            </div>
            <input
              type="text"
              value={altReason}
              onChange={(e) => setAltReason(e.target.value)}
              placeholder="Mandatory reason for alternative answer..."
              className="w-full border border-[var(--border-hairline)] bg-[var(--bg-console)] px-2.5 py-1.5"
            />

            <div className="border-t border-[var(--border-hairline)] pt-2.5 grid grid-cols-1 sm:grid-cols-4 gap-2 items-center">
              <select
                value={effectiveTeamId}
                onChange={(e) => setAdjTeamId(e.target.value)}
                className="sm:col-span-2 border border-[var(--border-hairline)] bg-[var(--bg-console)] px-2 py-1.5"
              >
                {activeTeams.map((t) => (
                  <option key={t.id} value={t.id}>
                    {t.team_name} ({t.team_code})
                  </option>
                ))}
              </select>
              <input
                type="number"
                value={adjDelta}
                onChange={(e) => setAdjDelta(Number(e.target.value))}
                placeholder="Delta +/-"
                className="border border-[var(--border-hairline)] bg-[var(--bg-console)] px-2 py-1.5"
              />
              <Button
                type="button"
                size="sm"
                variant="secondary"
                disabled={busy || !effectiveTeamId || !adjReason.trim()}
                onClick={() =>
                  void onRunAction(async () => {
                    const res = await rpc.adminAdjustScore(
                      effectiveTeamId,
                      adjDelta,
                      adjReason.trim()
                    );
                    if (res.ok) {
                      setAdjDelta(0);
                      setAdjReason('');
                    }
                    return res;
                  }, 'Score adjustment applied.')
                }
              >
                ADJUST PTS
              </Button>
            </div>
            <input
              type="text"
              value={adjReason}
              onChange={(e) => setAdjReason(e.target.value)}
              placeholder="Mandatory reason for manual score adjustment..."
              className="w-full border border-[var(--border-hairline)] bg-[var(--bg-console)] px-2.5 py-1.5"
            />
          </div>
        </Panel>
      </div>

      <Panel label={`RECENT ACTIVITY LOG (${recentLog.length})`}>
        {recentLog.length === 0 ? (
          <p className="font-mono-tech text-xs text-[var(--text-muted)]">No audit events recorded yet.</p>
        ) : (
          <Table headers={['TIME', 'ACTOR', 'ACTION', 'DETAIL']} maxHeightClass="max-h-56">
            {recentLog.map((log) => (
              <tr key={log.id}>
                <td className="px-3 py-2 font-mono-tech text-xs text-[var(--text-muted)] whitespace-nowrap">
                  {new Date(log.at).toLocaleTimeString()}
                </td>
                <td className="px-3 py-2 font-mono-tech text-xs">{log.actor}</td>
                <td className="px-3 py-2 font-bold text-xs text-[var(--accent-amber)]">{log.action}</td>
                <td className="px-3 py-2 font-mono-tech text-[11px] text-[var(--text-muted)] truncate max-w-md">
                  {JSON.stringify(log.detail ?? {})}
                </td>
              </tr>
            ))}
          </Table>
        )}
      </Panel>
    </div>
  );
}
