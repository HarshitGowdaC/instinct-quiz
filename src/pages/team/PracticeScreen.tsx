import { useState } from 'react';
import { Badge, Button, OptionCard, Panel, Toast } from '../../components/ui';
import { formatRpcException, formatTeamError } from '../../lib/errors';
import { rpc } from '../../lib/rpc';
import type { OptionLetter, QuestionPayload } from '../../lib/types';

interface PracticeScreenProps {
  token: string;
  question: QuestionPayload;
  onSessionReplaced: () => void;
}

const OPTIONS: { key: OptionLetter; field: keyof QuestionPayload }[] = [
  { key: 'A', field: 'option_a' },
  { key: 'B', field: 'option_b' },
  { key: 'C', field: 'option_c' },
  { key: 'D', field: 'option_d' },
];

export function PracticeScreen({ token, question, onSessionReplaced }: PracticeScreenProps) {
  const [selected, setSelected] = useState<OptionLetter | null>(null);
  const [result, setResult] = useState<{
    is_correct: boolean;
    correct_option: OptionLetter;
    explanation: string;
  } | null>(null);
  const [error, setError] = useState<string | null>(null);
  const [busy, setBusy] = useState(false);

  const handleLock = async () => {
    if (!selected) return;
    setBusy(true);
    setError(null);
    try {
      const res = await rpc.submitPracticeAnswer(token, selected);
      if (res.ok && res.correct_option) {
        setResult({
          is_correct: Boolean(res.is_correct),
          correct_option: res.correct_option,
          explanation: res.explanation || '',
        });
      } else if (res.error === 'SESSION_REPLACED') {
        onSessionReplaced();
      } else {
        const f = formatTeamError(res.error, false);
        setError(f.detail ? `${f.message} (Details: ${f.detail})` : f.message);
      }
    } catch (err) {
      const f = formatRpcException(err, 'Failed to submit practice answer.');
      setError(f.detail ? `${f.message} (Details: ${f.detail})` : f.message);
    } finally {
      setBusy(false);
    }
  };

  return (
    <Panel
      label="PRACTICE DRILL (UNSCORED)"
      rightSlot={<Badge tone="amber">PRACTICE ONLY</Badge>}
    >
      <div className="space-y-4">
        <p className="font-sans-body text-[18px] font-semibold leading-snug text-[var(--text-primary)]">
          {question.body}
        </p>
        <div className="space-y-2.5">
          {OPTIONS.map(({ key, field }) => (
            <OptionCard
              key={key}
              letter={key}
              text={String(question[field])}
              selected={selected === key && !result}
              locked={Boolean(result && selected === key && result.is_correct)}
              correct={Boolean(result && result.correct_option === key)}
              dimmed={Boolean(result && result.correct_option !== key && selected !== key)}
              disabled={Boolean(result) || busy}
              onSelect={() => {
                setSelected(key);
                setError(null);
              }}
            />
          ))}
        </div>

        {error && <Toast tone="red" message={error} />}

        {result ? (
          <div className="space-y-2">
            <Toast
              tone={result.is_correct ? 'green' : 'red'}
              message={
                result.is_correct
                  ? 'Correct! Practice drills do not affect your score.'
                  : `Correct option was ${result.correct_option}. Practice drills do not affect your score.`
              }
            />
            <p className="text-xs text-[var(--text-muted)]">{result.explanation}</p>
          </div>
        ) : (
          <Button
            type="button"
            fullWidth
            disabled={!selected || busy}
            onClick={() => void handleLock()}
            className="min-h-[52px]"
          >
            {busy ? 'CHECKING...' : 'LOCK PRACTICE ANSWER'}
          </Button>
        )}
      </div>
    </Panel>
  );
}
