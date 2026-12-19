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
  assert.match(sw, /STATIC_PATHS/);
  assert.match(sw, /url\.origin !== self\.location\.origin/);
  assert.match(sw, /allowed\.has\(url\.pathname\)/);
  assert.doesNotMatch(sw, /calendar_entries|clients\?|procedures\?|config\.js/);
});
