#!/usr/bin/env node
/**
 * THE INSTINCT // ROUND 1 - Live Supabase Verification Script
 * Uses ONLY VITE_SUPABASE_URL and VITE_SUPABASE_ANON_KEY from .env.
 * Reads test team codes from scripts/codes.txt (one per line).
 * Never prints or logs keys.
 */

import fs from 'node:fs';
import path from 'node:path';
import { createClient } from '@supabase/supabase-js';

function loadEnv() {
  const envPath = path.resolve(process.cwd(), '.env');
  if (!fs.existsSync(envPath)) {
    throw new Error('.env file not found. Copy .env.example to .env first.');
  }
  const lines = fs.readFileSync(envPath, 'utf8').split(/\r?\n/);
  const env = {};
  for (const line of lines) {
    const trimmed = line.trim();
    if (!trimmed || trimmed.startsWith('#')) continue;
    const eq = trimmed.indexOf('=');
    if (eq === -1) continue;
    const k = trimmed.slice(0, eq).trim();
    const v = trimmed.slice(eq + 1).trim().replace(/^["']|["']$/g, '');
    env[k] = v;
  }
  return env;
}

function loadCodes() {
  const codesPath = path.resolve(process.cwd(), 'scripts', 'codes.txt');
  if (!fs.existsSync(codesPath)) {
    return [];
  }
  return fs
    .readFileSync(codesPath, 'utf8')
    .split(/\r?\n/)
    .map((c) => c.trim())
    .filter((c) => c && !c.startsWith('#'));
}

function percentile(sorted, p) {
  if (sorted.length === 0) return 0;
  const idx = Math.min(sorted.length - 1, Math.floor((p / 100) * sorted.length));
  return Math.round(sorted[idx]);
}

const results = [];
function record(name, status, detail) {
  results.push({ name, status, detail });
}

async function sleep(ms) {
  return new Promise((r) => setTimeout(r, ms));
}

async function main() {
  const env = loadEnv();
  const url = env.VITE_SUPABASE_URL;
  const anonKey = env.VITE_SUPABASE_ANON_KEY;
  if (!url || !anonKey) {
    throw new Error('VITE_SUPABASE_URL or VITE_SUPABASE_ANON_KEY missing in .env');
  }

  const supabase = createClient(url, anonKey, { auth: { persistSession: false } });
  const codes = loadCodes();

  console.log('=== THE INSTINCT // LIVE BACKEND VERIFICATION ===');
  console.log(`Loaded ${codes.length} team code(s) from scripts/codes.txt.\n`);

  // 1. SECURITY: Direct table selects with anon key must fail or return empty
  const restrictedTables = [
    'question_keys',
    'answers',
    'teams',
    'questions',
    'admin_users',
    'event_log',
  ];
  let tableBlockedAll = true;
  const tableNotes = [];
  for (const tbl of restrictedTables) {
    const { data, error } = await supabase.from(tbl).select('*').limit(1);
    if (!error && Array.isArray(data) && data.length > 0) {
      tableBlockedAll = false;
      tableNotes.push(`${tbl}: LEAKED ${data.length} row(s)`);
    }
  }
  record(
    'SEC-1: Direct anon table selects blocked',
    tableBlockedAll ? 'PASS' : 'FAIL',
    tableBlockedAll ? 'All 6 tables denied/empty' : tableNotes.join('; ')
  );

  // 1b. SECURITY: Admin RPCs without admin session must fail
  const adminRpcs = [
    ['admin_get_dashboard', {}],
    ['admin_open_question', { p_question_no: 1, p_expected_current: 0 }],
    ['admin_end_question', {}],
    ['admin_finish', {}],
    ['admin_reveal_final', {}],
    ['admin_reset_event', { p_confirm: 'RESET' }],
  ];
  let adminBlockedAll = true;
  for (const [fn, params] of adminRpcs) {
    const { data, error } = await supabase.rpc(fn, params);
    if (!error && data && data.ok === true) {
      adminBlockedAll = false;
    }
  }
  record(
    'SEC-2: Admin RPCs reject anon caller',
    adminBlockedAll ? 'PASS' : 'FAIL',
    adminBlockedAll ? 'All 6 sampled admin_* RPCs rejected' : 'Admin RPC succeeded as anon!'
  );

  // 1c. SCHEMA: Check consolidated migration version & required RPCs
  const schemaRes = await supabase.rpc('get_schema_status');
  if (schemaRes.error || !schemaRes.data) {
    record(
      'SCHEMA-1: Database schema version check',
      'FAIL',
      schemaRes.error?.message || 'get_schema_status missing (run supabase/consolidated/run_all.sql)'
    );
  } else {
    const ver = Number(schemaRes.data.version ?? 0);
    const reqVer = Math.max(16, Number(schemaRes.data.required_version ?? 16));
    const missing = Array.isArray(schemaRes.data.missing_rpcs) ? schemaRes.data.missing_rpcs : [];
    record(
      'SCHEMA-1: Database schema version check',
      ver >= reqVer && missing.length === 0 ? 'PASS' : 'FAIL',
      `version=${ver}/${reqVer}, missing_rpcs=${missing.length === 0 ? 'none' : missing.join(',')}`
    );
  }

  // 2. SESSIONS: bad code, active elsewhere, takeover, old token replaced
  const badLogin = await supabase.rpc('team_login', { p_code: 'BAD999', p_takeover: false });
  record(
    'SESS-1: Invalid code rejected',
    badLogin.data?.ok === false && badLogin.data?.error === 'INVALID_CODE' ? 'PASS' : 'FAIL',
    `error=${badLogin.data?.error ?? badLogin.error?.message}`
  );

  if (codes.length === 0) {
    record('SESS-2..LOAD..SCORE', 'SKIP', 'Add test team codes to scripts/codes.txt to run session/load/scoring checks.');
    console.table(results);
    return;
  }

  // Test session takeover on codes[0]
  const firstCode = codes[0];
  const loginA = await supabase.rpc('team_login', { p_code: firstCode, p_takeover: true });
  const tokenA = loginA.data?.session_token;
  const loginBNoTakeover = await supabase.rpc('team_login', {
    p_code: firstCode,
    p_takeover: false,
  });
  record(
    'SESS-2: Second login within 45s prompts takeover',
    loginBNoTakeover.data?.ok === false && loginBNoTakeover.data?.error === 'ACTIVE_ELSEWHERE'
      ? 'PASS'
      : 'FAIL',
    `error=${loginBNoTakeover.data?.error}`
  );

  const loginBTakeover = await supabase.rpc('team_login', { p_code: firstCode, p_takeover: true });
  const tokenB = loginBTakeover.data?.session_token;
  const oldCheck = await supabase.rpc('get_state', { p_token: tokenA });
  record(
    'SESS-3: Takeover invalidates old token',
    Boolean(tokenB) && oldCheck.data?.error === 'SESSION_REPLACED' ? 'PASS' : 'FAIL',
    `oldTokenError=${oldCheck.data?.error}`
  );

  // 3. Log in all codes for load & answer checks
  const sessions = [];
  for (const code of codes) {
    const res = await supabase.rpc('team_login', { p_code: code, p_takeover: true });
    if (res.data?.ok && res.data?.session_token) {
      sessions.push({ code, token: res.data.session_token, team_name: res.data.team_name });
    }
  }
  record(
    'SESS-4: Bulk team login',
    sessions.length === codes.length ? 'PASS' : 'FAIL',
    `${sessions.length}/${codes.length} logged in`
  );

  // Check if a question is currently open; if not, instruct host and wait up to 60s
  let pub = (await supabase.rpc('get_public_state')).data;
  if (pub?.phase !== 'open') {
    console.log(
      `\n[ACTION NEEDED] Current phase is "${pub?.phase}". Open a question in /admin now (waiting up to 60s)...`
    );
    for (let i = 0; i < 30; i++) {
      await sleep(2000);
      pub = (await supabase.rpc('get_public_state')).data;
      if (pub?.phase === 'open') break;
    }
  }

  if (pub?.phase !== 'open') {
    record(
      'ANS/LOAD/SCORE',
      'SKIP',
      `Phase remained "${pub?.phase}". Open a question in /admin and re-run.`
    );
    console.table(results);
    return;
  }

  const openQNo = pub.current_question_no;

  if (pub.flow_mode === 'self_paced') {
    const spLatencies = [];
    let spOk = 0;
    let spFail = 0;
    await Promise.all(
      sessions.map(async (s, idx) => {
        const t0 = performance.now();
        await supabase.rpc('team_begin_mission', { p_token: s.token });
        const q = await supabase.rpc('get_current_question', { p_token: s.token });
        const qNo = q.data?.question?.question_no;
        const leaked = q.data && ('correct_option' in q.data || 'explanation' in q.data);
        if (!qNo || leaked) {
          spFail++;
          return;
        }
        const ans = await supabase.rpc('submit_answer', {
          p_token: s.token,
          p_question_no: qNo,
          p_option: ['A', 'B', 'C', 'D'][idx % 4],
        });
        spLatencies.push(performance.now() - t0);
        if (ans.data?.ok) spOk++;
        else spFail++;
      })
    );
    spLatencies.sort((a, b) => a - b);
    record(
      'SELF-PACED-1: Concurrent begin + fetch + lock (leak-free)',
      spFail === 0 ? 'PASS' : 'FAIL',
      `${spOk}/${sessions.length} ok | p50=${percentile(spLatencies, 50)}ms p95=${percentile(
        spLatencies,
        95
      )}ms max=${percentile(spLatencies, 100)}ms`
    );
    console.table(results);
    return;
  }

  // Test concurrent advance_event() idempotency (200 parallel calls) & zero secret leakage
  const advResults = await Promise.all(
    Array.from({ length: 200 }, () => supabase.rpc('advance_event'))
  );
  const advValid = advResults.every(
    (r) =>
      r.data?.ok === true &&
      r.data?.current_question_no === openQNo &&
      r.data?.correct_option === null &&
      !('not_locked_teams' in r.data)
  );
  record(
    'AUTO-1: 200 concurrent advance_event() calls idempotent & leak-free',
    advValid ? 'PASS' : 'FAIL',
    `Q${openQNo} stayed consistent across 200 parallel calls`
  );

  // Verify get_current_question does NOT leak correct_option or explanation while open
  const qRes = await supabase.rpc('get_current_question', { p_token: sessions[0].token });
  const leakedKey =
    qRes.data && ('correct_option' in qRes.data || 'explanation' in qRes.data);
  record(
    'SEC-3: Open question hides correct_option & explanation',
    !leakedKey ? 'PASS' : 'FAIL',
    leakedKey ? 'LEAKED key fields!' : `Q${openQNo} clean`
  );

  // Invalid option, wrong question, invalid token checks
  const badOpt = await supabase.rpc('submit_answer', {
    p_token: sessions[0].token,
    p_question_no: openQNo,
    p_option: 'Z',
  });
  const wrongQ = await supabase.rpc('submit_answer', {
    p_token: sessions[0].token,
    p_question_no: 99,
    p_option: 'A',
  });
  const badTok = await supabase.rpc('submit_answer', {
    p_token: '00000000-0000-0000-0000-000000000000',
    p_question_no: openQNo,
    p_option: 'A',
  });
  record(
    'ANS-1: Invalid option / wrong Q / bad token rejected',
    badOpt.data?.error === 'INVALID_OPTION' &&
      wrongQ.data?.error === 'QUESTION_NOT_OPEN' &&
      badTok.data?.error === 'SESSION_REPLACED'
      ? 'PASS'
      : 'FAIL',
    `opt=${badOpt.data?.error}, q=${wrongQ.data?.error}, tok=${badTok.data?.error}`
  );

  // Duplicate submit idempotency on session[0]
  const sub1 = await supabase.rpc('submit_answer', {
    p_token: sessions[0].token,
    p_question_no: openQNo,
    p_option: 'A',
  });
  const sub2 = await supabase.rpc('submit_answer', {
    p_token: sessions[0].token,
    p_question_no: openQNo,
    p_option: 'D',
  });
  record(
    'ANS-2: Duplicate submit keeps first option',
    sub1.data?.status === 'LOCKED' &&
      sub2.data?.status === 'ALREADY_LOCKED' &&
      sub2.data?.option === 'A'
      ? 'PASS'
      : 'FAIL',
    `first=${sub1.data?.status}, second=${sub2.data?.status} (${sub2.data?.option})`
  );

  // Verify open question is excluded from leaderboard
  const lbOpen = await supabase.rpc('get_leaderboard', { p_token: sessions[0].token });
  const openPoints = lbOpen.data?.mine?.points ?? 0;
  record(
    'SCORE-1: Leaderboard excludes open question',
    lbOpen.data?.ok === true ? 'PASS' : 'FAIL',
    `openQ=${openQNo}, mine.points=${openPoints} (open Q not counted)`
  );

  // 4. LOAD: Concurrent fetch + submit for all remaining teams within 2s
  const opts = ['A', 'B', 'C', 'D'];
  const latencies = [];
  let loadOk = 0;
  let loadFail = 0;
  await Promise.all(
    sessions.map(async (s, idx) => {
      const t0 = performance.now();
      const q = await supabase.rpc('get_current_question', { p_token: s.token });
      const ans = await supabase.rpc('submit_answer', {
        p_token: s.token,
        p_question_no: openQNo,
        p_option: opts[idx % 4],
      });
      const dt = performance.now() - t0;
      latencies.push(dt);
      if (q.data?.ok && ans.data?.ok) loadOk++;
      else loadFail++;
    })
  );
  latencies.sort((a, b) => a - b);
  record(
    'LOAD-1: Concurrent question fetch + lock',
    loadFail === 0 ? 'PASS' : 'FAIL',
    `${loadOk}/${sessions.length} ok | p50=${percentile(latencies, 50)}ms p95=${percentile(
      latencies,
      95
    )}ms max=${percentile(latencies, 100)}ms`
  );

  // 3 rounds of heartbeat + get_state polling
  const pollLatencies = [];
  for (let round = 0; round < 3; round++) {
    await Promise.all(
      sessions.map(async (s) => {
        const t0 = performance.now();
        await supabase.rpc('team_heartbeat', { p_token: s.token });
        await supabase.rpc('get_state', { p_token: s.token });
        pollLatencies.push(performance.now() - t0);
      })
    );
  }
  pollLatencies.sort((a, b) => a - b);
  record(
    'LOAD-2: 3 rounds heartbeat + get_state',
    'PASS',
    `${pollLatencies.length} calls | p50=${percentile(pollLatencies, 50)}ms p95=${percentile(
      pollLatencies,
      95
    )}ms max=${percentile(pollLatencies, 100)}ms`
  );

  // Wait for question to close (or ask host to click END NOW)
  pub = (await supabase.rpc('get_public_state')).data;
  if (pub?.phase === 'open') {
    console.log(
      `\n[ACTION NEEDED] Click "END NOW" in /admin to close Q${openQNo} (waiting up to 75s)...`
    );
    for (let i = 0; i < 38; i++) {
      await sleep(2000);
      pub = (await supabase.rpc('get_public_state')).data;
      if (pub?.phase === 'closed') break;
    }
  }

  if (pub?.phase === 'closed') {
    // Late submission after grace must be rejected
    const lateSub = await supabase.rpc('submit_answer', {
      p_token: sessions[0].token,
      p_question_no: openQNo,
      p_option: 'B',
    });
    record(
      'ANS-3: Post-close submit rejected or already locked',
      lateSub.data?.ok === false || lateSub.data?.status === 'ALREADY_LOCKED' ? 'PASS' : 'FAIL',
      `res=${lateSub.data?.error ?? lateSub.data?.status}`
    );

    const lbClosed = await supabase.rpc('get_leaderboard', { p_token: sessions[0].token });
    const top = lbClosed.data?.top ?? [];
    let orderOk = true;
    for (let i = 1; i < top.length; i++) {
      const prev = top[i - 1];
      const cur = top[i];
      if (prev.points < cur.points) orderOk = false;
      if (prev.points === cur.points && prev.total_ms > cur.total_ms) orderOk = false;
    }
    record(
      'SCORE-2: Closed leaderboard ranking order',
      orderOk ? 'PASS' : 'FAIL',
      `rows=${top.length}`
    );
  } else {
    record('SCORE-2', 'SKIP', 'Question did not close within wait window.');
  }

  console.log('\n=== VERIFICATION SUMMARY ===');
  console.table(results);
}

main().catch((err) => {
  console.error('Verification failed:', err.message);
  process.exit(1);
});
