import { describe, expect, it } from 'vitest';
import { buildCsv, escapeCsvCell, parseQuestionsCsv, parseTeamsCsv } from './csv';

describe('csv helpers', () => {
  it('escapes formula injection prefixes and quotes', () => {
    expect(escapeCsvCell('=CMD()')).toBe("'=CMD()");
    expect(escapeCsvCell('+1+1')).toBe("'+1+1");
    expect(escapeCsvCell('-2*3')).toBe("'-2*3");
    expect(escapeCsvCell('@SUM(A1)')).toBe("'@SUM(A1)");
    expect(escapeCsvCell('Alpha, "Team"')).toBe('"Alpha, ""Team"""');
  });

  it('parses valid teams CSV', () => {
    const csv = 'team_name,members\nPhoenix,"A, B, C"\nVanguard,D E F';
    const res = parseTeamsCsv(csv);
    expect(res.errors).toEqual([]);
    expect(res.rows).toEqual([
      { team_name: 'Phoenix', members: 'A, B, C', college: '', phone: '' },
      { team_name: 'Vanguard', members: 'D E F', college: '', phone: '' },
    ]);
  });

  it('rejects incomplete questions CSV (< 15 rows)', () => {
    const csv =
      'question_no,question,option_a,option_b,option_c,option_d,correct_option,explanation\n' +
      '1,Q1,A1,B1,C1,D1,A,Exp1';
    const res = parseQuestionsCsv(csv);
    expect(res.errors.length).toBeGreaterThan(0);
  });

  it('builds CSV with CRLF', () => {
    const out = buildCsv(['a', 'b'], [['=1', 'ok']]);
    expect(out).toBe("a,b\r\n'=1,ok");
  });
});
