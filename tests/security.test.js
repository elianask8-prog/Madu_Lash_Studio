const test = require('node:test');
const assert = require('node:assert/strict');
const fs = require('node:fs');
const path = require('node:path');

const read = (name) => fs.readFileSync(path.join(__dirname, '..', name), 'utf8');

test('private agenda uses only a public Supabase key', () => {
  const html = read('admin/index.html');
  const config = read('admin/config.js');
  const projectUrl = /supabaseUrl:\s*"([^"]+)"/.exec(config)?.[1];
  const publicKey = /anonKey:\s*"([^"]+)"/.exec(config)?.[1];
  assert.match(html, /noindex,nofollow/);
  assert.ok(projectUrl);
  assert.ok(publicKey);
  assert.equal(new URL(projectUrl).origin, projectUrl);
  assert.match(publicKey, /^(sb_publishable_[A-Za-z0-9_-]+|eyJ[A-Za-z0-9_-]+\.[A-Za-z0-9_-]+\.[A-Za-z0-9_-]+)$/);
  assert.doesNotMatch(config, /service_role\s*[:=]|sb_secret_[A-Za-z0-9_-]+/);
  assert.ok(html.includes(`connect-src 'self' ${projectUrl}`));
});

test('SQL restricts private tables and prevents overlapping entries', () => {
  const sql = read('supabase/schema.sql');
  assert.match(sql, /alter table private\.admin_allowlist enable row level security/);
  for (const table of ['clients', 'procedures', 'calendar_entries']) {
    assert.match(sql, new RegExp(`alter table public\\.${table} enable row level security`));
  }
  assert.match(sql, /exclude using gist[\s\S]*tstzrange[\s\S]*&&/);
  assert.match(sql, /private\.admin_allowlist/);
  assert.ok(sql.includes("color ~ '^#[0-9A-Fa-f]{6}$'"));
  assert.match(sql, /revoke all on public\.clients, public\.procedures, public\.calendar_entries from public, anon, authenticated/);
  assert.match(sql, /grant select, insert, update, delete on public\.clients, public\.procedures, public\.calendar_entries to authenticated/);
  assert.match(sql, /grant usage on schema public to authenticated/);
});

test('client requires HTTPS, admin authorization and scoped sessions', () => {
  const js = read('admin/app.js');
  assert.match(js, /url\.protocol !== "https:"/);
  assert.match(js, /validAdmin\(data\.access_token\)/);
  assert.match(js, /refresh_token/);
  assert.match(js, /auth\/v1\/logout\?scope=local/);
  assert.match(js, /sessionStorage\.setItem/);
  assert.doesNotMatch(js, /localStorage|innerHTML|console\.(log|error)/);
  assert.match(js, /credentials: "omit"/);
  assert.match(read('admin/index.html'), /Content-Security-Policy/);
  assert.doesNotMatch(read('admin/index.html'), /unsafe-inline|\*\.supabase\.co/);
});

test('PWA limits cache to static shell assets', () => {
  const sw = read('admin/sw.js');
  const html = read('admin/index.html');
  const manifest = JSON.parse(read('admin/manifest.webmanifest'));
  assert.match(sw, /STATIC_PATHS/);
  assert.match(sw, /url\.origin !== self\.location\.origin/);
  assert.match(sw, /allowed\.has\(url\.pathname\)/);
  assert.doesNotMatch(sw, /calendar_entries|clients\?|procedures\?|config\.js/);
  assert.match(sw, /skipWaiting\(\)/);
  assert.match(sw, /madu-admin-shell-v5/);
  assert.match(html, /rel="manifest" href="\.\/manifest\.webmanifest"/);
  assert.match(html, /apple-mobile-web-app-capable" content="yes"/);
  assert.match(html, /rel="apple-touch-icon" sizes="180x180" href="\.\/apple-touch-icon\.png"/);
  assert.equal(manifest.display, 'standalone');
  assert.equal(manifest.scope, './');
  assert.equal(manifest.start_url, './index.html');
  assert.ok(manifest.icons.some(icon => icon.sizes === '192x192' && icon.type === 'image/png'));
  assert.ok(manifest.icons.some(icon => icon.sizes === '512x512' && icon.type === 'image/png'));
  for (const icon of ['icon-192.png', 'icon-512.png', 'apple-touch-icon.png']) assert.ok(fs.statSync(path.join(__dirname, '..', 'admin', icon)).size > 1000);
});

test('Block 05 keeps operations private and records money atomically', () => {
  const migration = read('supabase/migrations/202612180001_block05_operations.sql');
  const correction = read('supabase/migrations/202612190001_block05_security_integrity.sql');
  const schema = read('supabase/schema.sql');
  assert.ok(schema.trimEnd().endsWith(correction.trimEnd()));
  assert.equal(read('supabase/testing/03_block05_operations.sql'), migration);
  assert.equal(read('supabase/testing/05_block05_security_integrity.sql'), correction);
  assert.match(schema, /c2e9aae3-e02c-42b3-b6f6-a5c77044c2e8/);
  assert.match(read('supabase/testing/01_block04_test_install.sql'), /6d145fcc-6bd8-46b4-a8b6-aed69a925494/);
  assert.doesNotMatch(read('supabase/testing/01_block04_test_install.sql'), /c2e9aae3-e02c-42b3-b6f6-a5c77044c2e8/);
  for (const table of ['appointment_payment_batches', 'appointment_payments', 'agenda_settings', 'message_templates', 'daily_closings']) {
    assert.match(migration, new RegExp(`alter table public\\.${table} enable row level security`));
  }
  assert.match(migration, /agenda_record_payments[\s\S]*for update[\s\S]*appointment_payment_batches/);
  assert.match(migration, /hashtextextended\('agenda-close-'/);
  assert.match(migration, /on conflict \(id\) do nothing/);
  assert.match(migration, /received_at timestamptz not null default clock_timestamp\(\)/);
  assert.match(migration, /payment_method in \('pix','cash','debit','credit','mixed','legacy'\)/);
  assert.match(migration, /agenda_protect_settings/);
  assert.match(migration, /completed appointment history is immutable/);
  assert.match(migration, /agenda_close_day_internal/);
  assert.match(migration, /agenda_auto_close_due_days/);
  assert.match(migration, /closed_by_system boolean not null default false/);
  assert.match(migration, /closed_by_system\)/);
  assert.match(migration, /w\.status in \('scheduled','confirmed','in_service'\)/);
  assert.match(migration, /grant execute on function public\.agenda_auto_close_due_days\(date\) to postgres/);
  assert.match(correction, /create table if not exists private\.agenda_financial_context/);
  assert.match(correction, /financial_rpc := exists\(/);
  assert.doesNotMatch(correction, /current_setting\('agenda\.financial_rpc'/);
  assert.match(correction, /received_at_is_estimated/);
  assert.match(correction, /legacy_received_cents/);
  assert.match(correction, /revoke all on function public\.agenda_record_payments[\s\S]*grant execute on function public\.agenda_record_payments/);
  assert.match(correction, /security definer set search_path = ''/);
  assert.match(read('tests/block05_integrity_checks.sql'), /rollback;/i);
  assert.match(read('tests/block05_integrity_checks.sql'), /CLIENTE FICTÍCIA BLOCO 05/);
  const integrity = read('tests/block05_integrity_checks.sql');
  assert.match(integrity, /recebimento posterior alterou o fechamento original/);
  assert.match(integrity, /alterou cliente após conclusão/);
  assert.match(integrity, /alterou procedimento após conclusão/);
  assert.match(integrity, /alterou valor após conclusão/);
  assert.match(integrity, /fechamento automático alterou atendimento ou pagamento/);
  assert.match(integrity, /quitação posterior não marcou atendimento como quitado/);
  const testCopy = read('supabase/testing/04_block05_integrity_checks.sql');
  assert.match(testCopy, /6d145fcc-6bd8-46b4-a8b6-aed69a925494/);
  assert.doesNotMatch(testCopy, /c2e9aae3-e02c-42b3-b6f6-a5c77044c2e8/);
  assert.match(testCopy, / is distinct from /i);
  const correctionTests = read('supabase/testing/06_block05_security_integrity_checks.sql');
  for (const marker of ['agenda.financial_rpc','amount_cents":1000','Desconto integral','received_at_is_estimated','agenda_auto_close_due_days','deadlock','f3000000-0000-4000-8000-000000000012','contexto financeiro residual']) assert.ok(correctionTests.includes(marker));
  const canonicalCorrectionTests = read('tests/block05_security_integrity_checks.sql');
  assert.equal(canonicalCorrectionTests.replaceAll('c2e9aae3-e02c-42b3-b6f6-a5c77044c2e8','6d145fcc-6bd8-46b4-a8b6-aed69a925494'),correctionTests);
  assert.match(read('supabase/testing/02a_block04_legacy_fixture.sql'), /paid\)/);
});

test('finance period reports receipts by their real receipt date', () => {
  const js = read('admin/app.js');
  assert.match(js, /received_at=gte\./);
  assert.match(js, /received_at=lt\./);
  assert.match(js, /received_at_is_estimated=eq\.false/);
  assert.match(js, /financeReceivedCents/);
  assert.match(js, /entry_id=in\.\(/);
  assert.match(js, /data original desconhecida \(legado\)/);
});

test('WhatsApp opens only from an explicit preview and uses session-only data', () => {
  const js = read('admin/app.js');
  const html = read('admin/index.html');
  assert.match(js, /function normalizePhone/);
  assert.match(js, /window\.open\(url,"_blank","noopener,noreferrer"\)/);
  assert.match(js, /messageForm\.elements\.preview\.value/);
  assert.match(html, /id="message-dialog"/);
  assert.match(html, /id="completion-dialog"/);
  assert.match(js, /rpc\/agenda_record_payments/);
  assert.match(js, /rpc\/agenda_pending_closings/);
});
