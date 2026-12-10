#!/usr/bin/env node
/**
 * Post-deploy smoke test for THE INSTINCT // ROUND 1
 * Usage: node scripts/smoke.mjs https://your-app.vercel.app
 */

const baseUrl = process.argv[2]?.replace(/\/+$/, '');
if (!baseUrl) {
  console.error('Usage: node scripts/smoke.mjs <deployed-url>');
  process.exit(1);
}

const results = [];
const record = (name, ok, detail) => {
  results.push({ name, status: ok ? 'PASS' : 'FAIL', detail });
};

async function checkRoute(path) {
  const res = await fetch(`${baseUrl}${path}`, { redirect: 'follow' });
  const text = await res.text();
  return { res, text };
}

try {
  const root = await checkRoute('/');
  record('Route / loads 200', root.res.status === 200, `HTTP ${root.res.status}`);

  const headers = root.res.headers;
  const requiredHeaders = [
    'content-security-policy',
    'x-content-type-options',
    'referrer-policy',
    'x-frame-options',
    'x-robots-tag',
  ];
  for (const h of requiredHeaders) {
    const val = headers.get(h);
    record(`Header ${h}`, Boolean(val), val || 'missing');
  }

  record(
    'Noindex meta tag present',
    root.text.includes('noindex'),
    root.text.includes('noindex') ? 'present' : 'missing'
  );

  const admin = await checkRoute('/admin');
  record('Route /admin SPA rewrite', admin.res.status === 200, `HTTP ${admin.res.status}`);

  const screen = await checkRoute('/screen');
  record('Route /screen SPA rewrite', screen.res.status === 200, `HTTP ${screen.res.status}`);

  // Inspect main JS bundle referenced in index.html
  const scriptMatch = root.text.match(/src="(\/assets\/[^"]+\.js)"/);
  if (scriptMatch) {
    const jsRes = await fetch(`${baseUrl}${scriptMatch[1]}`);
    const jsText = await jsRes.text();
    const hasMock = jsText.includes('MOCK MODE ACTIVE') || jsText.includes('mockBackend');
    const hasServiceRole = jsText.includes('service_role');
    const hasKeysTable = jsText.includes('question_keys');
    record('No mock mode in prod bundle', !hasMock, hasMock ? 'FOUND MOCK' : 'clean');
    record('No service_role in prod bundle', !hasServiceRole, hasServiceRole ? 'FOUND SECRET' : 'clean');
    record('No question_keys in prod bundle', !hasKeysTable, hasKeysTable ? 'FOUND LEAK' : 'clean');
  } else {
    record('Main JS bundle check', false, 'Could not find /assets/*.js script tag');
  }
} catch (err) {
  record('Smoke execution', false, err instanceof Error ? err.message : String(err));
}

console.table(results);
const failed = results.filter((r) => r.status === 'FAIL');
process.exit(failed.length > 0 ? 1 : 0);
