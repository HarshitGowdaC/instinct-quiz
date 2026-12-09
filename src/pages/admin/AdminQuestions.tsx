import { useState, type ChangeEvent } from 'react';
import { parseQuestionsCsv, type ParsedQuestionRow } from '../../lib/csv';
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
  const [msg, setMsg] = useState<string | null>(null);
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
      if (parsed.errors.length > 0) {
        setErrors(parsed.errors);
      } else {
        setPreview(parsed.rows);
      }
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
        setMsg('Successfully imported all 15 questions and answer keys.');
        setPreview(null);
        await onRefresh();
      } else {
        setMsg(`Import blocked: ${res.error}`);
      }
    } finally {
      setBusy(false);
    }
  };

  return (
    <div className="space-y-4">
      <div className="border-4 border-black bg-white p-4 space-y-3">
        <div className="flex items-center justify-between border-b-2 border-black pb-2">
          <span className="font-display text-2xl uppercase">QUESTION BANK</span>
          <span className="text-xs font-bold uppercase">{questionsCount} / 15 LOADED</span>
        </div>

        <p className="text-xs">
          CSV columns:{' '}
          <code>
            question_no,question,option_a,option_b,option_c,option_d,correct_option,explanation
          </code>
        </p>

        {quizStarted ? (
          <div className="border-2 border-black bg-neutral-100 p-3 text-xs font-bold uppercase">
            Question editing is locked because the quiz has already started. Use RESET EVENT on the
            dashboard if rehearsing.
          </div>
        ) : (
          <input
            type="file"
            accept=".csv,text/csv"
            disabled={busy}
            onChange={(e) => void handleFile(e)}
            className="block w-full text-xs file:mr-3 file:py-2 file:px-3 file:border-2 file:border-black file:bg-black file:text-white file:font-bold file:uppercase"
          />
        )}

        {msg && (
          <div className="border-2 border-black bg-black text-white p-3 text-xs font-bold">
            {msg}
          </div>
        )}

        {errors.length > 0 && (
          <div className="border-2 border-red-600 p-3 text-xs space-y-1">
            <p className="font-bold text-red-600 uppercase">VALIDATION ERRORS:</p>
            {errors.map((err, i) => (
              <p key={i}>• {err}</p>
            ))}
          </div>
        )}
      </div>

      {preview && (
        <div className="border-4 border-black bg-white p-4 space-y-3">
          <div className="flex items-center justify-between">
            <span className="text-xs font-bold uppercase">
              VALIDATION PASSED — 15 ROWS READY
            </span>
            <button
              type="button"
              disabled={busy}
              onClick={() => void handleSave()}
              className="px-4 py-2 bg-black text-white text-xs font-bold uppercase"
            >
              {busy ? 'SAVING...' : 'CONFIRM & SAVE QUESTIONS'}
            </button>
          </div>
          <div className="divide-y divide-black max-h-96 overflow-y-auto text-xs">
            {preview.map((q) => (
              <div key={q.question_no} className="py-2">
                <span className="font-bold">
                  Q{q.question_no} [KEY: {q.correct_option}]:
                </span>{' '}
                {q.body}
              </div>
            ))}
          </div>
        </div>
      )}
    </div>
  );
}
