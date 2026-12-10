import { useCallback, useEffect, useState } from 'react';
import { LeaderboardTable } from '../../components/LeaderboardTable';
import { Badge, Button, OptionCard, Panel, Stat, Toast } from '../../components/ui';
import { formatRpcException, formatTeamError } from '../../lib/errors';
import { rpc } from '../../lib/rpc';
import { formatMs } from '../../lib/time';
import type { LeaderboardEntry, OptionLetter, RoundReviewItem } from '../../lib/types';

interface MissionCompleteScreenProps {
  token: string;
  teamName: string;
  answeredCount: number;
  roundFinished: boolean;
  resultsOpen: boolean;
  finalRevealed: boolean;
  finalRank: number | null;
  eliminated: boolean;
  points: number | null;
  leaderboardTop: LeaderboardEntry[];
  leaderboardMine: LeaderboardEntry | null;
  teamId?: string;
  onSessionReplaced: () => void;
}

const LETTERS: OptionLetter[] = ['A', 'B', 'C', 'D'];

export function MissionCompleteScreen({
  token,
  teamName,
  answeredCount,
  roundFinished,
  resultsOpen,
  finalRevealed,
  finalRank,
  eliminated,
  points,
  leaderboardTop,
  leaderboardMine,
  teamId,
  onSessionReplaced,
}: MissionCompleteScreenProps) {
  const [review, setReview] = useState<RoundReviewItem[] | null>(null);
  const [loadingReview, setLoadingReview] = useState(false);
  const [reviewError, setReviewError] = useState<string | null>(null);

  const loadReview = useCallback(async () => {
    setLoadingReview(true);
    setReviewError(null);
    try {
      const res = await rpc.getRoundReview(token);
      if (res.ok && res.items) {
        setReview(res.items);
      } else if (res.error === 'SESSION_REPLACED') {
        onSessionReplaced();
      } else if (res.error && res.error !== 'RESULTS_NOT_OPEN') {
        const f = formatTeamError(res.error, false);
        setReviewError(f.detail ? `${f.message} (Details: ${f.detail})` : f.message);
      }
    } catch (err) {
      const f = formatRpcException(err, 'Could not load answer debrief.');
      setReviewError(f.detail ? `${f.message} (Details: ${f.detail})` : f.message);
    } finally {
      setLoadingReview(false);
    }
  }, [onSessionReplaced, token]);

  useEffect(() => {
    if (!roundFinished || !resultsOpen) return;
    void loadReview();
  }, [loadReview, resultsOpen, roundFinished]);

  return (
    <div className="space-y-4">
      {finalRevealed ? (
        <div
          className={`border p-6 space-y-5 ${
            eliminated
              ? 'border-[var(--accent-red)] bg-[var(--accent-red)]/12'
              : 'border-[var(--accent-green)] bg-[var(--accent-green)]/12'
          }`}
        >
          <div className="flex items-center justify-between border-b border-current/25 pb-3">
            <Badge tone={eliminated ? 'red' : 'green'}>
              {eliminated ? 'ELIMINATED' : 'SAFE // ADVANCE'}
            </Badge>
            <span className="font-mono-tech text-xs font-bold uppercase">{teamName}</span>
          </div>
          <h1
            className={`font-display text-4xl sm:text-5xl uppercase leading-tight ${
              eliminated ? 'text-[var(--accent-red)]' : 'text-[var(--accent-green)]'
            }`}
          >
            {eliminated
              ? 'Your mission ends here. Thank you for playing.'
              : 'YOU HAVE REACHED THE SAFE POINT. Proceed to Round 2.'}
          </h1>
          <div className="grid grid-cols-2 gap-4 border-t border-current/25 pt-4">
            <Stat label="FINAL RANK" value={`#${finalRank ?? '-'}`} />
            <Stat
              label="TOTAL POINTS"
              value={points ?? 0}
              accent={eliminated ? 'red' : 'green'}
            />
          </div>
        </div>
      ) : (
        <Panel
          label="MISSION COMPLETE"
          rightSlot={<Badge tone="green">{answeredCount} / 15 RECORDED</Badge>}
        >
          <div className="py-4 text-center space-y-3">
            <h1 className="font-display text-3xl sm:text-4xl uppercase text-[var(--text-primary)]">
              MISSION COMPLETE
            </h1>
            <p className="text-sm text-[var(--text-muted)]">
              {roundFinished
                ? resultsOpen
                  ? 'Round finished. Review your answers and standings below.'
                  : 'Round finished. Waiting for host to open results and elimination disposition.'
                : 'Waiting for results. All units are completing their scenarios.'}
            </p>
            {points !== null && (
              <p className="font-mono-tech text-sm font-bold text-[var(--accent-amber)]">
                CURRENT TOTAL: {points} PTS
              </p>
            )}
          </div>
        </Panel>
      )}

      {roundFinished && (resultsOpen || finalRevealed) && leaderboardTop.length > 0 && (
        <LeaderboardTable
          rows={leaderboardTop}
          myTeamId={teamId}
          myRow={leaderboardMine}
          showElimination={finalRevealed}
        />
      )}

      {roundFinished && resultsOpen && (
        <Panel label="SCENARIO-BY-SCENARIO REVIEW">
          {loadingReview && !review ? (
            <div className="py-6 space-y-3 animate-pulse">
              <div className="h-4 bg-[var(--bg-elevated)] w-3/4" />
              <div className="h-4 bg-[var(--bg-elevated)] w-1/2" />
            </div>
          ) : reviewError && !review ? (
            <div className="space-y-3">
              <Toast tone="red" message={reviewError} />
              <Button type="button" fullWidth onClick={() => void loadReview()}>
                RETRY DEBRIEF
              </Button>
            </div>
          ) : review && review.length === 0 ? (
            <p className="font-mono-tech text-xs text-[var(--text-muted)]">No review items found.</p>
          ) : review ? (
            <div className="space-y-4">
              {review.map((item) => {
                const optFieldMap: Record<OptionLetter, string | undefined> = {
                  A: item.option_a,
                  B: item.option_b,
                  C: item.option_c,
                  D: item.option_d,
                };
                const correctText = optFieldMap[item.correct_option];
                return (
                  <div
                    key={item.question_no}
                    className="border border-[var(--border-hairline)] bg-[var(--bg-console)] p-3.5 space-y-2"
                  >
                    <div className="flex items-center justify-between gap-2">
                      <span className="font-mono-tech text-xs font-bold text-[var(--accent-amber)]">
                        Q{item.display_no} (#{item.question_no})
                      </span>
                      <div className="flex items-center gap-2">
                        {item.is_void ? (
                          <Badge tone="neutral">VOIDED</Badge>
                        ) : (
                          <Badge tone={item.is_correct ? 'green' : 'red'}>
                            {item.is_correct
                              ? `+${item.points} PTS`
                              : item.is_unanswered
                              ? 'UNANSWERED · 0'
                              : 'WRONG · 0'}
                          </Badge>
                        )}
                        <span className="font-mono-tech text-[11px] text-[var(--text-muted)] tabular-nums">
                          {formatMs(item.response_ms)}
                        </span>
                      </div>
                    </div>
                    <p className="text-sm font-medium text-[var(--text-primary)]">{item.body}</p>
                    <div className="text-xs font-mono-tech text-[var(--text-muted)] flex flex-wrap gap-3">
                      <span>YOUR PICK: {item.selected_option ?? '—'}</span>
                      <span className="text-[var(--accent-green)]">
                        CORRECT: {item.correct_option}
                      </span>
                    </div>
                    <p className="text-xs text-[var(--text-muted)] leading-relaxed">
                      {item.explanation}
                    </p>
                    {correctText ? (
                      <div className="space-y-1.5 pt-1">
                        {LETTERS.map((ltr) => {
                          const txt = optFieldMap[ltr];
                          if (!txt) return null;
                          const isCorr = ltr === item.correct_option;
                          const isMine = ltr === item.selected_option;
                          return (
                            <OptionCard
                              key={ltr}
                              letter={ltr}
                              text={txt}
                              selected={isMine && !isCorr}
                              locked={false}
                              correct={isCorr}
                              dimmed={!isCorr && !isMine}
                              disabled
                              onSelect={() => undefined}
                            />
                          );
                        })}
                      </div>
                    ) : (
                      <OptionCard
                        letter={item.correct_option}
                        text={`Option ${item.correct_option}`}
                        selected={false}
                        locked={false}
                        correct
                        dimmed={false}
                        disabled
                        onSelect={() => undefined}
                      />
                    )}
                  </div>
                );
              })}
            </div>
          ) : null}
        </Panel>
      )}
    </div>
  );
}
