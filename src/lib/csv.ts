import type { OptionLetter } from './types';

const MAX_CSV_BYTES = 1024 * 1024; // 1 MB

/**
 * RFC-4180 compliant CSV parser (handles quoted fields, escaped quotes, CRLF/LF).
 */
export function parseCsv(text: string): string[][] {
  if (new Blob([text]).size > MAX_CSV_BYTES) {
    throw new Error('CSV file exceeds 1 MB size limit.');
  }

  const rows: string[][] = [];
  let row: string[] = [];
  let field = '';
  let inQuotes = false;

  for (let i = 0; i < text.length; i++) {
    const ch = text[i];

    if (inQuotes) {
      if (ch === '"') {
        if (text[i + 1] === '"') {
          field += '"';
          i++;
        } else {
          inQuotes = false;
        }
      } else {
        field += ch;
      }
      continue;
    }

    if (ch === '"') {
      inQuotes = true;
    } else if (ch === ',') {
      row.push(field);
      field = '';
    } else if (ch === '\r') {
      if (text[i + 1] === '\n') i++;
      row.push(field);
      rows.push(row);
      row = [];
      field = '';
    } else if (ch === '\n') {
      row.push(field);
      rows.push(row);
      row = [];
      field = '';
    } else {
      field += ch;
    }
  }

  if (inQuotes) {
    throw new Error('Malformed CSV: unclosed quote.');
  }

  if (field.length > 0 || row.length > 0) {
    row.push(field);
    rows.push(row);
  }

  return rows.filter((r) => r.some((cell) => cell.trim() !== ''));
}

export interface ParsedTeamRow {
  team_name: string;
  members: string;
  college?: string;
  phone?: string;
}

export function parseTeamsCsv(text: string): { rows: ParsedTeamRow[]; errors: string[] } {
  const matrix = parseCsv(text);
  if (matrix.length < 2) {
    return { rows: [], errors: ['CSV must include a header row and at least one team row.'] };
  }

  const header = matrix[0].map((h) => h.trim().toLowerCase());
  const nameIdx = header.indexOf('team_name');
  const membersIdx = header.indexOf('members');
  const m1Idx = header.indexOf('member1');
  const m2Idx = header.indexOf('member2');
  const m3Idx = header.indexOf('member3');
  const collegeIdx = header.indexOf('college');
  const phoneIdx = header.indexOf('phone');

  if (nameIdx === -1) {
    return { rows: [], errors: ['Missing required column: team_name'] };
  }

  const rows: ParsedTeamRow[] = [];
  const errors: string[] = [];
  const seenNames = new Set<string>();

  for (let i = 1; i < matrix.length; i++) {
    const r = matrix[i];
    const team_name = (r[nameIdx] ?? '').trim();
    const combinedMembers =
      membersIdx >= 0
        ? (r[membersIdx] ?? '').trim()
        : [m1Idx, m2Idx, m3Idx]
            .map((idx) => (idx >= 0 ? (r[idx] ?? '').trim() : ''))
            .filter(Boolean)
            .join(', ');
    const college = collegeIdx >= 0 ? (r[collegeIdx] ?? '').trim().slice(0, 100) : '';
    const phone = phoneIdx >= 0 ? (r[phoneIdx] ?? '').trim().slice(0, 20) : '';

    if (!team_name) {
      errors.push(`Row ${i + 1}: blank team_name`);
      continue;
    }
    if (team_name.length > 80) {
      errors.push(`Row ${i + 1}: team_name exceeds 80 characters`);
      continue;
    }
    const lower = team_name.toLowerCase();
    if (seenNames.has(lower)) {
      errors.push(`Row ${i + 1}: duplicate team_name "${team_name}"`);
      continue;
    }
    seenNames.add(lower);
    rows.push({ team_name, members: combinedMembers, college, phone });
  }

  return { rows, errors };
}

export interface ParsedQuestionRow {
  question_no: number;
  body: string;
  option_a: string;
  option_b: string;
  option_c: string;
  option_d: string;
  correct_option: OptionLetter;
  explanation: string;
}

export function parseQuestionsCsv(text: string): { rows: ParsedQuestionRow[]; errors: string[] } {
  const matrix = parseCsv(text);
  if (matrix.length < 2) {
    return { rows: [], errors: ['CSV must include header and 15 question rows.'] };
  }

  const header = matrix[0].map((h) => h.trim().toLowerCase());
  const required = [
    'question_no',
    'question',
    'option_a',
    'option_b',
    'option_c',
    'option_d',
    'correct_option',
    'explanation',
  ];
  const idx: Record<string, number> = {};
  for (const col of required) {
    const pos = header.indexOf(col);
    if (pos === -1) {
      return { rows: [], errors: [`Missing required column: ${col}`] };
    }
    idx[col] = pos;
  }

  const rows: ParsedQuestionRow[] = [];
  const errors: string[] = [];
  const seen = new Set<number>();

  for (let i = 1; i < matrix.length; i++) {
    const r = matrix[i];
    const qNo = Number((r[idx.question_no] ?? '').trim());
    const body = (r[idx.question] ?? '').trim();
    const option_a = (r[idx.option_a] ?? '').trim();
    const option_b = (r[idx.option_b] ?? '').trim();
    const option_c = (r[idx.option_c] ?? '').trim();
    const option_d = (r[idx.option_d] ?? '').trim();
    const correct = (r[idx.correct_option] ?? '').trim().toUpperCase();
    const explanation = (r[idx.explanation] ?? '').trim();

    if (!Number.isInteger(qNo) || qNo < 1 || qNo > 15) {
      errors.push(`Row ${i + 1}: question_no must be 1..15`);
      continue;
    }
    if (seen.has(qNo)) {
      errors.push(`Row ${i + 1}: duplicate question_no ${qNo}`);
      continue;
    }
    seen.add(qNo);

    if (!['A', 'B', 'C', 'D'].includes(correct)) {
      errors.push(`Row ${i + 1}: correct_option must be A, B, C, or D`);
      continue;
    }

    if (!body || !option_a || !option_b || !option_c || !option_d || !explanation) {
      errors.push(`Row ${i + 1}: blank required fields`);
      continue;
    }

    rows.push({
      question_no: qNo,
      body,
      option_a,
      option_b,
      option_c,
      option_d,
      correct_option: correct as OptionLetter,
      explanation,
    });
  }

  if (rows.length !== 15 && errors.length === 0) {
    errors.push(`Expected exactly 15 questions, found ${rows.length}.`);
  }

  rows.sort((a, b) => a.question_no - b.question_no);
  return { rows, errors };
}

/**
 * Prevents Excel/Sheets CSV formula injection by prefixing cells starting with = + - @ \t \r with a single quote.
 */
export function escapeCsvCell(value: unknown): string {
  const raw = value === null || value === undefined ? '' : String(value);
  const safe = /^[=+\-@\t\r]/.test(raw) ? `'${raw}` : raw;
  if (/[",\n\r]/.test(safe)) {
    return `"${safe.replace(/"/g, '""')}"`;
  }
  return safe;
}

export function buildCsv(headers: string[], rows: unknown[][]): string {
  const lines = [headers.map(escapeCsvCell).join(',')];
  for (const row of rows) {
    lines.push(row.map(escapeCsvCell).join(','));
  }
  return lines.join('\r\n');
}

export function downloadCsv(filename: string, content: string): void {
  const blob = new Blob([content], { type: 'text/csv;charset=utf-8;' });
  const url = URL.createObjectURL(blob);
  const a = document.createElement('a');
  a.href = url;
  a.download = filename;
  document.body.appendChild(a);
  a.click();
  document.body.removeChild(a);
  URL.revokeObjectURL(url);
}
