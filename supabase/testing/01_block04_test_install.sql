-- Instalador inicial para um projeto novo e vazio. Execute no SQL Editor.
begin;

-- Desativa acesso implícito ao schema público; a API usa grants explícitos abaixo.
revoke all on schema public from public, anon, authenticated;
grant usage on schema public to authenticated;
alter default privileges in schema public revoke all on tables from public, anon, authenticated;
alter default privileges in schema public revoke execute on functions from public, anon, authenticated;

create schema if not exists private;
revoke all on schema private from public, anon, authenticated;

create table private.admin_allowlist (
  user_id uuid primary key references auth.users(id) on delete cascade
);
alter table private.admin_allowlist enable row level security;
revoke all on private.admin_allowlist from public, anon, authenticated;

create or replace function public.is_agenda_admin()
returns boolean language sql stable security definer
set search_path = ''
as $$ select exists (select 1 from private.admin_allowlist where user_id = (select auth.uid())) $$;
revoke all on function public.is_agenda_admin() from public, anon, authenticated;
grant execute on function public.is_agenda_admin() to authenticated;

create table public.clients (
  id uuid primary key default gen_random_uuid(),
  name text not null check (length(btrim(name)) between 1 and 120),
  phone text check (phone is null or length(phone) between 7 and 24),
  notes text check (notes is null or length(notes) <= 2000),
  active boolean not null default true,
  created_at timestamptz not null default now()
);

create table public.procedures (
  id uuid primary key default gen_random_uuid(),
  name text not null check (length(btrim(name)) between 1 and 100),
  duration_minutes integer not null check (duration_minutes between 5 and 720),
  price_cents integer not null default 0 check (price_cents between 0 and 100000000),
  color text not null default '#C07E83' check (color ~ '^#[0-9A-Fa-f]{6}$'),
  active boolean not null default true,
  created_at timestamptz not null default now()
);

create table public.calendar_entries (
  id uuid primary key default gen_random_uuid(),
  kind text not null check (kind in ('appointment','block')),
  client_id uuid references public.clients(id) on delete restrict,
  procedure_id uuid references public.procedures(id) on delete set null,
  title text not null check (length(btrim(title)) between 1 and 160),
  starts_at timestamptz not null,
  ends_at timestamptz not null,
  status text not null default 'scheduled' check (status in ('scheduled','confirmed','completed','cancelled','no_show')),
  notes text check (notes is null or length(notes) <= 3000),
  amount_cents integer check (amount_cents is null or amount_cents between 0 and 100000000),
  paid boolean not null default false,
  created_at timestamptz not null default now(),
  check (ends_at >= starts_at + interval '5 minutes'),
  check (
    (kind = 'appointment' and client_id is not null and amount_cents is not null and ends_at <= starts_at + interval '12 hours')
    or
    (kind = 'block' and client_id is null and procedure_id is null and amount_cents is null and not paid and status = 'scheduled' and ends_at <= starts_at + interval '2160 hours')
  )
);

-- Uma única restrição protege tanto atendimentos quanto bloqueios, inclusive em concorrência.
alter table public.calendar_entries add constraint calendar_entries_no_overlap
  exclude using gist (tstzrange(starts_at, ends_at, '[)') with &&)
  where (status <> 'cancelled');

alter table public.clients enable row level security;
alter table public.procedures enable row level security;
alter table public.calendar_entries enable row level security;
create policy clients_admin_only on public.clients for all to authenticated using (public.is_agenda_admin()) with check (public.is_agenda_admin());
create policy procedures_admin_only on public.procedures for all to authenticated using (public.is_agenda_admin()) with check (public.is_agenda_admin());
create policy calendar_entries_admin_only on public.calendar_entries for all to authenticated using (public.is_agenda_admin()) with check (public.is_agenda_admin());

revoke all on public.clients, public.procedures, public.calendar_entries from public, anon, authenticated;
grant select, insert, update, delete on public.clients, public.procedures, public.calendar_entries to authenticated;

-- Provisionamento manual: substitua pelo UUID do único usuário criado no Dashboard Auth.
insert into private.admin_allowlist(user_id) values ('6d145fcc-6bd8-46b4-a8b6-aed69a925494');

commit;
