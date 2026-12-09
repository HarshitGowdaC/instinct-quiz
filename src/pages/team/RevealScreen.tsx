import { LeaderboardTable } from '../../components/LeaderboardTable';
import type { LeaderboardEntry, OptionLetter, QuestionPayload } from '../../lib/types';

interface RevealScreenProps {
  question: QuestionPayload | null;
  correctOption?: OptionLetter;
  explanation?: string;
  mySelected?: OptionLetter | null;
  myPoints?: number;
  showLeaderboard: boolean;
  leaderboardTop: LeaderboardEntry[];
  leaderboardMine: LeaderboardEntry | null;
  teamId?: string;
}

const OPTIONS: { key: OptionLetter; field: keyof QuestionPayload }[] = [
  { key: 'A', field: 'option_a' },
  { key: 'B', field: 'option_b' },
  { key: 'C', field: 'option_c' },
  { key: 'D', field: 'option_d' },
];

export function RevealScreen({
  question,
  correctOption,
  explanation,
  mySelected,
  myPoints = 0,
  showLeaderboard,
  leaderboardTop,
  leaderboardMine,
  teamId,
}: RevealScreenProps) {
  return (
    <div className="space-y-4">
      <div className="border-4 border-black bg-white p-4 sm:p-5 space-y-4">
        <div className="flex items-center justify-between border-b-2 border-black pb-2">
          <span className="font-display text-2xl uppercase">
            {question ? `QUESTION ${question.question_no} CLOSED` : 'QUESTION CLOSED'}
          </span>
          <span className="bg-black text-white px-3 py-1 font-display text-xl">
            +{myPoints} PTS
          </span>
        </div>

        {question && (
          <>
            <p className="text-sm sm:text-base font-bold">{question.body}</p>
            <div className="space-y-2">
              {OPTIONS.map(({ key, field }) => {
                const isCorrect = key === correctOption;
                const isMine = key === mySelected;
                return (
                  <div
                    key={key}
                    className={`p-3 border-2 border-black flex items-start justify-between gap-2 text-xs sm:text-sm ${
                      isCorrect ? 'bg-black text-white font-bold' : 'bg-white text-black'
                    }`}
                  >
                    <div className="flex items-start gap-2">
                      <span className="font-bold shrink-0">{key}.</span>
                      <span>{String(question[field])}</span>
                    </div>
                    <div className="shrink-0 flex gap-1">
                      {isMine && (
                        <span
                          className={`px-1.5 py-0.5 text-[10px] font-bold uppercase border ${
                            isCorrect
                              ? 'border-white text-white'
                              : 'border-black bg-neutral-200 text-black'
                          }`}
                        >
                          YOURS
                        </span>
                      )}
                      {isCorrect && (
                        <span className="px-1.5 py-0.5 text-[10px] font-bold uppercase border border-white">
                          CORRECT
                        </span>
                      )}
                    </div>
                  </div>
                );
              })}
            </div>
          </>
        )}

        {explanation && (
          <div className="border-2 border-black bg-neutral-100 p-3 text-xs sm:text-sm leading-relaxed">
            <span className="font-bold uppercase block mb-1">DEBRIEF</span>
            {explanation}
          </div>
        )}

        <p className="text-center text-xs font-bold uppercase tracking-wider border-t-2 border-black pt-3">
          Waiting for the next question...
        </p>
      </div>

      {showLeaderboard && (
        <LeaderboardTable rows={leaderboardTop} myTeamId={teamId} myRow={leaderboardMine} />
      )}
    </div>
  );
}
