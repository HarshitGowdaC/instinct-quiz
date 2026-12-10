import { useState, type ChangeEvent } from 'react';
import { Badge, Button, Panel, Toast } from '../../components/ui';
import { parseQuestionsCsv, type ParsedQuestionRow } from '../../lib/csv';
import { formatRpcException } from '../../lib/errors';
import { rpc } from '../../lib/rpc';

interface AdminQuestionsProps {
  quizStarted: boolean;
  questionsCount: number;
  onRefresh: () => Promise<void>;
}

export function AdminQuestions({
  quizStarted,
  questionsCount,
  onRefresh,
}: AdminQuestionsProps) {
  const [preview, setPreview] = useState<ParsedQuestionRow[] | null>(null);
  const [errors, setErrors] = useState<string[]>([]);
  const [msg, setMsg] = useState<{ tone: 'green' | 'red'; text: string } | null>(null);
  const [busy, setBusy] = useState(false);

  const handleFile = async (e: ChangeEvent<HTMLInputElement>) => {
    const file = e.target.files?.[0];
    if (!file) return;
    setMsg(null);
    setErrors([]);
    setPreview(null);
    try {
      const text = await file.text();
      const parsed = parseQuestionsCsv(text);
      if (parsed.errors.length > 0) setErrors(parsed.errors);
      else setPreview(parsed.rows);
    } catch (err) {
      setErrors([err instanceof Error ? err.message : 'Failed to parse CSV']);
    } finally {
      e.target.value = '';
    }
  };

  const handleSave = async () => {
    if (!preview) return;
    setBusy(true);
    setMsg(null);
    try {
      const res = await rpc.adminImportQuestions(preview);
      if (res.ok) {
        setMsg({ tone: 'green', text: 'Imported all 15 questions and answer keys.' });
        setPreview(null);
        await onRefresh();
      } else {
        setMsg({ tone: 'red', text: `Import blocked: ${res.error}` });
      }
    } catch (err) {
      const f = formatRpcException(err, 'Failed to save questions.');
      setMsg({ tone: 'red', text: f.detail ? `${f.message} (Details: ${f.detail})` : f.message });
    } finally {
      setBusy(false);
    }
  };

  return (
    <div className="space-y-4">
      <Panel
        label="QUESTION BANK"
        rightSlot={<Badge tone={questionsCount === 15 ? 'green' : 'red'}>{questionsCount} / 15 LOADED</Badge>}
      >
        <div className="space-y-3">
          <p className="font-mono-tech text-xs text-[var(--text-muted)]">
            CSV columns:{' '}
            <code>
              question_no,question,option_a,option_b,option_c,option_d,correct_option,explanation
            </code>
          </p>

          {quizStarted ? (
            <Toast
              tone="amber"
              message="Question editing is locked because the quiz has already started."
            />
          ) : (
            <input
              type="file"
              accept=".csv,text/csv"
              disabled={busy}
              onChange={(e) => void handleFile(e)}
              className="block w-full text-xs font-mono-tech file:mr-3 file:py-2.5 file:px-3 file:border file:border-[var(--accent-amber)] file:bg-[var(--accent-amber)] file:text-[var(--bg-console)] file:font-bold file:uppercase"
            />
          )}

          {msg && <Toast tone={msg.tone} message={msg.text} />}

          {errors.length > 0 && (
            <div className="border border-[var(--accent-red)] p-3 text-xs space-y-1 text-[var(--accent-red)]">
              <p className="font-bold uppercase">VALIDATION ERRORS:</p>
              {errors.map((err, i) => (
                <p key={i}>• {err}</p>
              ))}
            </div>
          )}
        </div>
      </Panel>

      {preview && (
        <Panel
          label="VALIDATION PASSED — 15 ROWS READY"
          rightSlot={
            <div className="flex gap-2">
              <Button type="button" size="sm" variant="secondary" disabled={busy} onClick={() => setPreview(null)}>
                CANCEL
              </Button>
              <Button type="button" size="sm" disabled={busy} onClick={() => void handleSave()}>
                {busy ? 'SAVING...' : 'CONFIRM & SAVE'}
              </Button>
            </div>
          }
        >
          <div className="divide-y divide-[var(--border-hairline)] max-h-96 overflow-y-auto text-xs font-mono-tech">
            {preview.map((q) => (
              <div key={q.question_no} className="py-2">
                <span className="font-bold text-[var(--accent-amber)]">
                  Q{q.question_no} [KEY: {q.correct_option}]:
                </span>{' '}
                {q.body}
              </div>
            ))}
          </div>
        </Panel>
      )}
    </div>
  );
}
