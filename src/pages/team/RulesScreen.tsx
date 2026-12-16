import { Button, Panel } from '../../components/ui';
import type { ScoringMode } from '../../lib/types';

interface RulesScreenProps {
  durationS?: number;
  scoringMode?: ScoringMode;
  basePoints?: number;
  speedBonusMax?: number;
  onClose: () => void;
}

export function RulesScreen({
  durationS = 60,
  scoringMode = 'speed',
  basePoints = 500,
  speedBonusMax = 500,
  onClose,
}: RulesScreenProps) {
  return (
    <Panel label="OFFICIAL BRIEFING // MISSION RULES">
      <div className="space-y-4 text-sm leading-relaxed">
        <ul className="space-y-2.5 list-disc pl-5 text-[var(--text-primary)]">
          <li>
            <strong>{durationS} seconds per scenario:</strong> Your timer begins the moment each
            scenario is served to your unit.
          </li>
          <li>
            <strong>One lock is final:</strong> Tap an option (A–D), then tap{' '}
            <strong>LOCK ANSWER</strong>. Locked answers cannot be changed.
          </li>
          <li>
            {scoringMode === 'speed' ? (
              <>
                <strong>Speed-based scoring:</strong> Correct answers earn {basePoints} to{' '}
                {basePoints + speedBonusMax} points. The faster you lock a correct answer, the more
                points you get. Wrong or unanswered is 0.
              </>
            ) : (
              <>
                <strong>Flat scoring:</strong> Correct answers earn {basePoints} points. Wrong or
                unanswered is 0.
              </>
            )}
          </li>
          <li>
            <strong>Skip question:</strong> Skip an unanswered question for zero points.
            Skips are final.
          </li>
          <li>
            <strong>One device per team:</strong> If your phone dies, log in on another device and
            confirm takeover to resume at your exact position.
          </li>
          <li>
            <strong>Stay on the quiz tab:</strong> If the quiz becomes hidden during an unanswered
            question, that question is skipped and earns zero points.
          </li>
          <li>
            <strong>Host decisions are final:</strong> Any technical extensions, adjustments, or
            tiebreakers are audited and final.
          </li>
        </ul>
        <Button type="button" fullWidth onClick={onClose}>
          BACK TO TERMINAL
        </Button>
      </div>
    </Panel>
  );
}
