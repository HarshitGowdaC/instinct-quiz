import { Button, Panel } from '../../components/ui';

interface RulesScreenProps {
  onClose: () => void;
}

export function RulesScreen({ onClose }: RulesScreenProps) {
  return (
    <Panel label="OFFICIAL BRIEFING // MISSION RULES">
      <div className="space-y-4 text-sm leading-relaxed">
        <ul className="space-y-2.5 list-disc pl-5 text-[var(--text-primary)]">
          <li>
            <strong>60 seconds per scenario:</strong> Your timer begins the moment each scenario is
            served to your unit.
          </li>
          <li>
            <strong>One lock is final:</strong> Tap an option (A–D), then tap{' '}
            <strong>LOCK ANSWER</strong>. Locked answers cannot be changed.
          </li>
          <li>
            <strong>Speed-based scoring:</strong> Correct answers earn 500 to 1000 points. The
            faster you lock a correct answer, the more points you get. Wrong or unanswered is 0.
          </li>
          <li>
            <strong>One device per team:</strong> If your phone dies, log in on another device and
            confirm takeover to resume at your exact position.
          </li>
          <li>
            <strong>Keep the screen on:</strong> Avoid switching tabs or apps; focus-loss events and
            duration are recorded for host review.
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
