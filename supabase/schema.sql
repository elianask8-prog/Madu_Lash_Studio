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
insert into private.admin_allowlist(user_id) values ('c2e9aae3-e02c-42b3-b6f6-a5c77044c2e8');

commit;
-- Bloco 05. Aplicar uma vez em projeto existente pelo SQL Editor.
begin;

alter table public.calendar_entries
  drop constraint if exists calendar_entries_status_check;
alter table public.calendar_entries
  add constraint calendar_entries_status_check
  check (status in ('scheduled','confirmed','in_service','completed','cancelled','no_show'));
alter table public.calendar_entries
  add column if not exists cancellation_reason text check (cancellation_reason is null or length(cancellation_reason) <= 1000),
  add column if not exists discount_cents integer not null default 0 check (discount_cents between 0 and 100000000),
  add column if not exists payment_method text,
  add column if not exists financial_notes text check (financial_notes is null or length(financial_notes) <= 2000);
alter table public.calendar_entries drop constraint if exists calendar_entries_payment_method_check;
alter table public.calendar_entries add constraint calendar_entries_payment_method_check
  check (payment_method is null or payment_method in ('pix','cash','debit','credit','mixed','legacy'));

create table if not exists public.appointment_payment_batches (
  id uuid primary key,
  entry_id uuid not null references public.calendar_entries(id) on delete restrict,
  created_at timestamptz not null default now()
);
create table if not exists public.appointment_payments (
  id uuid primary key default gen_random_uuid(),
  batch_id uuid not null references public.appointment_payment_batches(id) on delete restrict,
  entry_id uuid not null references public.calendar_entries(id) on delete restrict,
  amount_cents integer not null check (amount_cents > 0 and amount_cents <= 100000000),
  method text not null check (method in ('pix','cash','debit','credit','legacy')),
  received_at timestamptz not null default clock_timestamp(),
  notes text check (notes is null or length(notes) <= 1000)
);
create index if not exists appointment_payments_entry_received_idx on public.appointment_payments(entry_id, received_at);
create index if not exists appointment_payments_received_entry_idx on public.appointment_payments(received_at, entry_id);

-- Importa recebimentos legados sem inventar a forma de pagamento informada.
insert into public.appointment_payment_batches(id,entry_id)
select id,id from public.calendar_entries where kind='appointment' and paid and amount_cents>0
on conflict (id) do nothing;
insert into public.appointment_payments(batch_id,entry_id,amount_cents,method,notes)
select e.id,e.id,e.amount_cents,'legacy','Registro anterior à implantação do detalhamento de pagamentos.'
from public.calendar_entries e where e.kind='appointment' and e.paid and e.amount_cents>0
  and not exists(select 1 from public.appointment_payments p where p.entry_id=e.id);
update public.calendar_entries set payment_method='legacy'
where kind='appointment' and paid and amount_cents>0 and payment_method is null;

create table if not exists public.agenda_settings (
  id boolean primary key default true check (id),
  closing_time time not null default '20:00',
  establishment_name text not null default 'Madu Lash Studio' check (length(btrim(establishment_name)) between 1 and 120),
  updated_at timestamptz not null default now()
);
insert into public.agenda_settings(id) values (true) on conflict (id) do nothing;

create or replace function public.agenda_protect_settings()
returns trigger language plpgsql set search_path = '' as $$
begin
  if tg_op='DELETE' then raise exception 'agenda settings cannot be deleted' using errcode='23514'; end if;
  return new;
end $$;
drop trigger if exists agenda_protect_settings on public.agenda_settings;
create trigger agenda_protect_settings before delete on public.agenda_settings
for each row execute function public.agenda_protect_settings();
revoke all on function public.agenda_protect_settings() from public, anon, authenticated;

create table if not exists public.message_templates (
  id text primary key check (id ~ '^[a-z0-9_-]{1,50}$'),
  label text not null check (length(btrim(label)) between 1 and 80),
  body text not null check (length(body) between 1 and 4000),
  is_default boolean not null default false,
  updated_at timestamptz not null default now()
);
insert into public.message_templates(id,label,body,is_default) values
 ('confirmacao','Confirmação de agendamento','Olá, {{nome}}! Seu horário para {{procedimento}} está confirmado para {{data}} às {{horario}}. Até lá! {{estabelecimento}}',true),
 ('lembrete','Lembrete de atendimento','Olá, {{nome}}! Passando para lembrar do seu atendimento de {{procedimento}} em {{data}} às {{horario}}. {{estabelecimento}}',true),
 ('cancelamento','Cancelamento','Olá, {{nome}}. Seu atendimento de {{procedimento}} em {{data}} às {{horario}} foi cancelado. Se quiser, podemos combinar outro horário. {{estabelecimento}}',true),
 ('reagendamento','Reagendamento','Olá, {{nome}}! Seu atendimento foi reagendado para {{data}} às {{horario}}. {{procedimento}} · {{estabelecimento}}',true),
 ('agradecimento','Agradecimento','Olá, {{nome}}! Obrigada pela visita e por escolher {{estabelecimento}}. Foi um prazer atender você!',true),
 ('manutencao','Lembrete de manutenção','Olá, {{nome}}! Já está na época de agendar sua manutenção. Será um prazer receber você novamente no {{estabelecimento}}.',true),
 ('personalizada','Mensagem personalizada','Olá, {{nome}}! {{estabelecimento}}',true)
on conflict (id) do nothing;

create or replace function public.agenda_protect_default_template()
returns trigger language plpgsql set search_path = '' as $$
begin
  if old.is_default then
    if tg_op='DELETE' then raise exception 'initial message templates cannot be deleted' using errcode='23514'; end if;
    if new.id is distinct from old.id or new.is_default is distinct from old.is_default then raise exception 'initial message templates cannot be converted' using errcode='23514'; end if;
  end if;
  if tg_op='DELETE' then return old; end if;
  return new;
end $$;
drop trigger if exists agenda_protect_default_template on public.message_templates;
create trigger agenda_protect_default_template before update or delete on public.message_templates
for each row execute function public.agenda_protect_default_template();
revoke all on function public.agenda_protect_default_template() from public, anon, authenticated;

create table if not exists public.daily_closings (
  closing_date date primary key,
  snapshot jsonb not null,
  closed_at timestamptz not null default clock_timestamp(),
  closed_by uuid default auth.uid(),
  closed_by_system boolean not null default false,
  check ((closed_by_system and closed_by is null) or (not closed_by_system and closed_by is not null))
);

create or replace function public.agenda_guard_entry_update()
returns trigger language plpgsql set search_path = '' as $$
declare target_day date; old_day date; financial_rpc boolean;
begin
  financial_rpc := current_setting('agenda.financial_rpc',true)='on';
  if tg_op='UPDATE' then
    if old.kind='appointment' and new.kind<>'appointment' then raise exception 'appointment kind cannot be changed' using errcode='23514'; end if;
  end if;
  if new.kind<>'appointment' then return new; end if;
  target_day := (new.starts_at at time zone 'America/Sao_Paulo')::date;
  if tg_op='UPDATE' then
    old_day := (old.starts_at at time zone 'America/Sao_Paulo')::date;
    perform pg_advisory_xact_lock(hashtextextended('agenda-close-'||least(target_day,old_day)::text,0));
    perform pg_advisory_xact_lock(hashtextextended('agenda-close-'||greatest(target_day,old_day)::text,0));
    if exists(select 1 from public.daily_closings where closing_date in (target_day,old_day)) and not (
      financial_rpc and old.status='completed' and new.status='completed'
      and new.kind is not distinct from old.kind
      and new.client_id is not distinct from old.client_id
      and new.procedure_id is not distinct from old.procedure_id
      and new.title is not distinct from old.title
      and new.starts_at is not distinct from old.starts_at
      and new.ends_at is not distinct from old.ends_at
      and new.notes is not distinct from old.notes
      and new.amount_cents is not distinct from old.amount_cents
      and new.discount_cents is not distinct from old.discount_cents
      and new.financial_notes is not distinct from old.financial_notes
      and new.cancellation_reason is not distinct from old.cancellation_reason
      and new.created_at is not distinct from old.created_at
    ) then raise exception 'closed day records cannot be changed' using errcode='23514'; end if;
  else
    perform pg_advisory_xact_lock(hashtextextended('agenda-close-'||target_day::text,0));
    if exists(select 1 from public.daily_closings where closing_date=target_day) then raise exception 'closed day records cannot be changed' using errcode='23514'; end if;
  end if;
  if tg_op='INSERT' then
    if new.status='completed' and current_setting('agenda.financial_rpc',true) is distinct from 'on' then raise exception 'use the financial completion operation' using errcode='23514'; end if;
    if new.status='cancelled' and nullif(trim(new.cancellation_reason),'') is null then raise exception 'cancellation reason is required' using errcode='23514'; end if;
    if new.paid or new.discount_cents<>0 or new.payment_method is not null or new.financial_notes is not null then raise exception 'use the financial operation to register money' using errcode='23514'; end if;
    return new;
  end if;
  if new.status is distinct from old.status then
    if old.status in ('completed','cancelled') then raise exception 'terminal appointment status cannot be changed' using errcode='23514'; end if;
    if new.status='completed' and current_setting('agenda.financial_rpc',true) is distinct from 'on' then
      raise exception 'use the financial completion operation' using errcode='23514';
    end if;
    if (old.status='scheduled' and new.status not in ('confirmed','in_service','completed','cancelled','no_show')) or
       (old.status='confirmed' and new.status not in ('in_service','completed','cancelled','no_show')) or
       (old.status='in_service' and new.status not in ('completed','cancelled','no_show')) or
       old.status not in ('scheduled','confirmed','in_service') then raise exception 'invalid appointment status transition' using errcode='23514'; end if;
  end if;
  if old.status='completed' and not (
    financial_rpc and new.status='completed'
    and new.kind is not distinct from old.kind
    and new.client_id is not distinct from old.client_id
    and new.procedure_id is not distinct from old.procedure_id
    and new.title is not distinct from old.title
    and new.starts_at is not distinct from old.starts_at
    and new.ends_at is not distinct from old.ends_at
    and new.notes is not distinct from old.notes
    and new.amount_cents is not distinct from old.amount_cents
    and new.discount_cents is not distinct from old.discount_cents
    and new.financial_notes is not distinct from old.financial_notes
    and new.cancellation_reason is not distinct from old.cancellation_reason
    and new.created_at is not distinct from old.created_at
  ) then raise exception 'completed appointment history is immutable' using errcode='23514'; end if;
  if new.status='cancelled' and nullif(trim(new.cancellation_reason),'') is null then raise exception 'cancellation reason is required' using errcode='23514'; end if;
  if (new.discount_cents is distinct from old.discount_cents or new.payment_method is distinct from old.payment_method or new.paid is distinct from old.paid or new.financial_notes is distinct from old.financial_notes)
     and not financial_rpc then
    raise exception 'use the financial operation for payment changes' using errcode='23514';
  end if;
  if new.amount_cents < coalesce((select sum(amount_cents) from public.appointment_payments where entry_id=old.id),0)+new.discount_cents then
    raise exception 'appointment amount cannot fall below recorded payments and discount' using errcode='23514';
  end if;
  return new;
end $$;
drop trigger if exists agenda_guard_entry_update on public.calendar_entries;
create trigger agenda_guard_entry_update before insert or update on public.calendar_entries
for each row execute function public.agenda_guard_entry_update();
revoke all on function public.agenda_guard_entry_update() from public, anon, authenticated;

create or replace function public.agenda_preserve_appointment_delete()
returns trigger language plpgsql set search_path = '' as $$
begin
  if old.kind='appointment' then raise exception 'appointment history is retained' using errcode='23514'; end if;
  return old;
end $$;
drop trigger if exists agenda_preserve_appointment_delete on public.calendar_entries;
create trigger agenda_preserve_appointment_delete before delete on public.calendar_entries
for each row execute function public.agenda_preserve_appointment_delete();
revoke all on function public.agenda_preserve_appointment_delete() from public, anon, authenticated;

alter table public.appointment_payment_batches enable row level security;
alter table public.appointment_payments enable row level security;
alter table public.agenda_settings enable row level security;
alter table public.message_templates enable row level security;
alter table public.daily_closings enable row level security;
create policy payment_batches_admin_only on public.appointment_payment_batches for select to authenticated using (public.is_agenda_admin());
create policy payments_admin_only on public.appointment_payments for select to authenticated using (public.is_agenda_admin());
create policy agenda_settings_admin_only on public.agenda_settings for all to authenticated using (public.is_agenda_admin()) with check (public.is_agenda_admin());
create policy message_templates_admin_only on public.message_templates for all to authenticated using (public.is_agenda_admin()) with check (public.is_agenda_admin());
create policy daily_closings_admin_only on public.daily_closings for select to authenticated using (public.is_agenda_admin());
revoke all on public.appointment_payment_batches, public.appointment_payments, public.agenda_settings, public.message_templates, public.daily_closings from public, anon, authenticated;
grant select on public.appointment_payment_batches, public.appointment_payments, public.daily_closings to authenticated;
grant select, insert, update, delete on public.agenda_settings, public.message_templates to authenticated;

create or replace function public.agenda_record_payments(p_entry_id uuid, p_operation_id uuid, p_payments jsonb, p_discount_cents integer default 0, p_notes text default null, p_finalize boolean default false)
returns jsonb language plpgsql security definer set search_path = '' as $$
declare e public.calendar_entries%rowtype; due integer; received integer; batch_total integer; methods text[]; item jsonb; method_name text; amount integer; discount_value integer;
begin
  if not public.is_agenda_admin() then raise exception 'not authorized' using errcode='42501'; end if;
  if p_operation_id is null or p_finalize is null or p_payments is null or jsonb_typeof(p_payments) <> 'array'
    or (p_finalize and p_discount_cents is null) then raise exception 'invalid payment request' using errcode='22023'; end if;
  select * into e from public.calendar_entries where id=p_entry_id and kind='appointment' for update;
  if not found then raise exception 'appointment not found' using errcode='P0002'; end if;
  if exists(select 1 from public.appointment_payment_batches where id=p_operation_id and entry_id=p_entry_id) then
    select coalesce(sum(amount_cents),0) into received from public.appointment_payments where entry_id=p_entry_id;
    return jsonb_build_object('duplicate',true,'received_cents',received);
  end if;
  if p_finalize and e.status in ('cancelled','no_show','completed') then raise exception 'appointment cannot be finalized from current status' using errcode='23514'; end if;
  if not p_finalize and e.status <> 'completed' then raise exception 'only completed appointments can receive later payments' using errcode='23514'; end if;
  if not p_finalize and jsonb_array_length(p_payments)=0 then raise exception 'include a payment amount' using errcode='23514'; end if;
  discount_value := case when p_finalize then p_discount_cents else e.discount_cents end;
  if discount_value < 0 or discount_value > e.amount_cents then raise exception 'invalid discount' using errcode='23514'; end if;
  due := e.amount_cents - discount_value;
  select coalesce(sum(amount_cents),0) into received from public.appointment_payments where entry_id=p_entry_id;
  select coalesce(sum((v->>'amount_cents')::integer),0) into batch_total from jsonb_array_elements(p_payments) v;
  if batch_total < 0 or batch_total > due-received then raise exception 'payments exceed amount due' using errcode='23514'; end if;
  insert into public.appointment_payment_batches(id,entry_id) values(p_operation_id,p_entry_id);
  if jsonb_array_length(p_payments)>0 then
    for item in select value from jsonb_array_elements(p_payments) loop
      method_name := item->>'method'; amount := (item->>'amount_cents')::integer;
      if method_name not in ('pix','cash','debit','credit') or amount <= 0 then raise exception 'invalid payment part' using errcode='23514'; end if;
      insert into public.appointment_payments(batch_id,entry_id,amount_cents,method,notes)
      values(p_operation_id,p_entry_id,amount,method_name,left(p_notes,1000));
    end loop;
  end if;
  select coalesce(sum(amount_cents),0), array_agg(distinct method) into received,methods from public.appointment_payments where entry_id=p_entry_id;
  perform set_config('agenda.financial_rpc','on',true);
  update public.calendar_entries set
    status=case when p_finalize then 'completed' else status end,
    discount_cents=case when p_finalize then p_discount_cents else discount_cents end,
    financial_notes=case when p_finalize then nullif(left(trim(p_notes),2000),'') else financial_notes end,
    payment_method=case when cardinality(methods)>1 then 'mixed' when cardinality(methods)=1 then methods[1] else null end,
    paid=(received >= due)
  where id=p_entry_id;
  perform set_config('agenda.financial_rpc','off',true);
  return jsonb_build_object('duplicate',false,'received_cents',received,'due_cents',due,'pending_cents',due-received);
end $$;
revoke all on function public.agenda_record_payments(uuid,uuid,jsonb,integer,text,boolean) from public, anon, authenticated;
grant execute on function public.agenda_record_payments(uuid,uuid,jsonb,integer,text,boolean) to authenticated;

create or replace function public.agenda_pending_closings()
returns table(closing_date date) language sql stable security definer set search_path = '' as $$
  with cfg as (select closing_time from public.agenda_settings where id=true), today_local as (select (now() at time zone 'America/Sao_Paulo')::date d, (now() at time zone 'America/Sao_Paulo')::time t)
  select distinct (e.starts_at at time zone 'America/Sao_Paulo')::date
  from public.calendar_entries e cross join today_local t cross join cfg c
  where public.is_agenda_admin() and e.kind='appointment'
    and ((e.starts_at at time zone 'America/Sao_Paulo')::date<t.d or
      ((e.starts_at at time zone 'America/Sao_Paulo')::date=t.d and t.t>=c.closing_time))
    and not exists(select 1 from public.daily_closings x where x.closing_date=(e.starts_at at time zone 'America/Sao_Paulo')::date)
  order by (e.starts_at at time zone 'America/Sao_Paulo')::date
$$;
revoke all on function public.agenda_pending_closings() from public, anon, authenticated;
grant execute on function public.agenda_pending_closings() to authenticated;

create or replace function public.agenda_close_day_internal(p_date date,p_skip_pending boolean default false,p_is_automatic boolean default false)
returns jsonb language plpgsql security definer set search_path = '' as $$
declare snapshot_value jsonb; finish time;
begin
  if p_date is null then raise exception 'closing date is required' using errcode='22023'; end if;
  perform pg_advisory_xact_lock(hashtextextended('agenda-close-'||p_date::text,0));
  select closing_time into finish from public.agenda_settings where id=true;
  if not found or finish is null then raise exception 'daily closing settings are not configured' using errcode='23514'; end if;
  if p_date > (now() at time zone 'America/Sao_Paulo')::date or
     (p_date = (now() at time zone 'America/Sao_Paulo')::date and (now() at time zone 'America/Sao_Paulo')::time < finish) then
    raise exception 'daily closing time has not arrived' using errcode='23514';
  end if;
  if exists(select 1 from public.daily_closings where closing_date=p_date) then
    if p_skip_pending then return null; end if;
    raise exception 'day already closed' using errcode='23505';
  end if;
  if exists(select 1 from public.calendar_entries e where e.kind='appointment' and (e.starts_at at time zone 'America/Sao_Paulo')::date=p_date and e.status in ('scheduled','confirmed','in_service')) then
    if p_skip_pending then return null; end if;
    raise exception 'appointments require review before closing' using errcode='23514';
  end if;
  select jsonb_build_object(
    'closing_date',p_date,
    'completed',count(*) filter(where e.status='completed'),
    'cancelled',count(*) filter(where e.status='cancelled'),
    'no_show',count(*) filter(where e.status='no_show'),
    'awaiting_review',count(*) filter(where e.status in ('scheduled','confirmed','in_service')),
    'received_cents',coalesce(sum(pay.total),0),
    'pending_cents',coalesce(sum(greatest(e.amount_cents-e.discount_cents,0)-coalesce(pay.total,0)) filter(where e.status='completed'),0),
    'by_method',coalesce((select jsonb_object_agg(q.method,q.total) from (select method,sum(amount_cents) total from public.appointment_payments where entry_id in (select id from public.calendar_entries where kind='appointment' and (starts_at at time zone 'America/Sao_Paulo')::date=p_date) group by method) q),'{}'::jsonb)
  ) into snapshot_value
  from public.calendar_entries e
  left join lateral (select sum(amount_cents) total from public.appointment_payments where entry_id=e.id) pay on true
  where e.kind='appointment' and (e.starts_at at time zone 'America/Sao_Paulo')::date=p_date;
  insert into public.daily_closings(closing_date,snapshot,closed_by,closed_by_system)
  values(p_date,coalesce(snapshot_value,'{}'::jsonb),case when p_is_automatic then null else auth.uid() end,p_is_automatic);
  return snapshot_value;
end $$;
revoke all on function public.agenda_close_day_internal(date,boolean,boolean) from public, anon, authenticated;

create or replace function public.agenda_close_day(p_date date)
returns jsonb language plpgsql security definer set search_path = '' as $$
begin
  if not public.is_agenda_admin() then raise exception 'not authorized' using errcode='42501'; end if;
  return public.agenda_close_day_internal(p_date,false,false);
end $$;
revoke all on function public.agenda_close_day(date) from public, anon, authenticated;
grant execute on function public.agenda_close_day(date) to authenticated;

create or replace function public.agenda_auto_close_due_days(p_only_date date default null)
returns integer language plpgsql security definer set search_path = '' as $$
declare candidate date; finish time; closed_count integer:=0; result jsonb;
begin
  select closing_time into finish from public.agenda_settings where id=true;
  if not found or finish is null then raise exception 'daily closing settings are not configured' using errcode='23514'; end if;
  for candidate in
    select distinct (e.starts_at at time zone 'America/Sao_Paulo')::date
    from public.calendar_entries e
    where e.kind='appointment'
      and (p_only_date is null or (e.starts_at at time zone 'America/Sao_Paulo')::date=p_only_date)
      and ((e.starts_at at time zone 'America/Sao_Paulo')::date < (now() at time zone 'America/Sao_Paulo')::date
        or ((e.starts_at at time zone 'America/Sao_Paulo')::date = (now() at time zone 'America/Sao_Paulo')::date
          and (now() at time zone 'America/Sao_Paulo')::time >= finish))
      and not exists(select 1 from public.daily_closings d where d.closing_date=(e.starts_at at time zone 'America/Sao_Paulo')::date)
      and not exists(select 1 from public.calendar_entries w where w.kind='appointment'
        and (w.starts_at at time zone 'America/Sao_Paulo')::date=(e.starts_at at time zone 'America/Sao_Paulo')::date
        and w.status in ('scheduled','confirmed','in_service'))
    order by (e.starts_at at time zone 'America/Sao_Paulo')::date
  loop
    result := public.agenda_close_day_internal(candidate,true,true);
    if result is not null then closed_count:=closed_count+1; end if;
  end loop;
  return closed_count;
end $$;
revoke all on function public.agenda_auto_close_due_days(date) from public, anon, authenticated;
grant execute on function public.agenda_auto_close_due_days(date) to postgres;

commit;


-- Correção incremental do Bloco 05. Aplicar depois de 202612180001_block05_operations.sql.
-- Não recria nem remove dados ou tabelas.
begin;

create table if not exists private.agenda_financial_context (
  transaction_id bigint not null,
  backend_pid integer not null,
  entry_id uuid not null references public.calendar_entries(id) on delete cascade,
  operation_id uuid not null,
  authorized_user uuid not null,
  primary key (transaction_id, backend_pid, entry_id)
);
alter table private.agenda_financial_context enable row level security;
revoke all on private.agenda_financial_context from public, anon, authenticated;

alter table public.appointment_payments
  add column if not exists received_at_is_estimated boolean not null default true;
update public.appointment_payments
set received_at_is_estimated=(method='legacy')
where received_at_is_estimated is distinct from (method='legacy');
alter table public.appointment_payments
  alter column received_at_is_estimated set default false;
create or replace function public.agenda_guard_entry_update()
returns trigger language plpgsql security definer set search_path = '' as $$
declare target_day date; old_day date; financial_rpc boolean:=false;
begin
  if tg_op='UPDATE' then
    financial_rpc := exists(
      select 1 from private.agenda_financial_context c
      where c.transaction_id=txid_current()
        and c.backend_pid=pg_backend_pid()
        and c.entry_id=old.id
        and c.authorized_user=auth.uid()
        and exists(select 1 from public.appointment_payment_batches b where b.id=c.operation_id and b.entry_id=c.entry_id)
    );
    if old.kind='appointment' and new.kind<>'appointment' then
      raise exception 'appointment kind cannot be changed' using errcode='23514';
    end if;
  end if;
  if new.kind<>'appointment' then return new; end if;
  target_day := (new.starts_at at time zone 'America/Sao_Paulo')::date;
  if tg_op='UPDATE' then
    old_day := (old.starts_at at time zone 'America/Sao_Paulo')::date;
    perform pg_advisory_xact_lock(hashtextextended('agenda-close-'||least(target_day,old_day)::text,0));
    perform pg_advisory_xact_lock(hashtextextended('agenda-close-'||greatest(target_day,old_day)::text,0));
    if exists(select 1 from public.daily_closings where closing_date in (target_day,old_day)) and not (
      financial_rpc and old.status='completed' and new.status='completed'
      and new.kind is not distinct from old.kind
      and new.client_id is not distinct from old.client_id
      and new.procedure_id is not distinct from old.procedure_id
      and new.title is not distinct from old.title
      and new.starts_at is not distinct from old.starts_at
      and new.ends_at is not distinct from old.ends_at
      and new.notes is not distinct from old.notes
      and new.amount_cents is not distinct from old.amount_cents
      and new.discount_cents is not distinct from old.discount_cents
      and new.financial_notes is not distinct from old.financial_notes
      and new.cancellation_reason is not distinct from old.cancellation_reason
      and new.created_at is not distinct from old.created_at
    ) then
      raise exception 'closed day records cannot be changed' using errcode='23514';
    end if;
  else
    perform pg_advisory_xact_lock(hashtextextended('agenda-close-'||target_day::text,0));
    if exists(select 1 from public.daily_closings where closing_date=target_day) then
      raise exception 'closed day records cannot be changed' using errcode='23514';
    end if;
  end if;

  if tg_op='INSERT' then
    if new.status='completed' and not financial_rpc then
      raise exception 'use the financial completion operation' using errcode='23514';
    end if;
    if new.status='cancelled' and nullif(trim(new.cancellation_reason),'') is null then
      raise exception 'cancellation reason is required' using errcode='23514';
    end if;
    if new.paid is true or new.discount_cents<>0 or new.payment_method is not null or new.financial_notes is not null then
      raise exception 'use the financial operation to register money' using errcode='23514';
    end if;
    return new;
  end if;

  if new.status is distinct from old.status then
    if old.status in ('completed','cancelled') then
      raise exception 'terminal appointment status cannot be changed' using errcode='23514';
    end if;
    if new.status='completed' and not financial_rpc then
      raise exception 'use the financial completion operation' using errcode='23514';
    end if;
    if (old.status='scheduled' and new.status not in ('confirmed','in_service','completed','cancelled','no_show')) or
       (old.status='confirmed' and new.status not in ('in_service','completed','cancelled','no_show')) or
       (old.status='in_service' and new.status not in ('completed','cancelled','no_show')) or
       old.status not in ('scheduled','confirmed','in_service') then
      raise exception 'invalid appointment status transition' using errcode='23514';
    end if;
  end if;

  if old.status='completed' and not (
    financial_rpc and new.status='completed'
    and new.kind is not distinct from old.kind
    and new.client_id is not distinct from old.client_id
    and new.procedure_id is not distinct from old.procedure_id
    and new.title is not distinct from old.title
    and new.starts_at is not distinct from old.starts_at
    and new.ends_at is not distinct from old.ends_at
    and new.notes is not distinct from old.notes
    and new.amount_cents is not distinct from old.amount_cents
    and new.discount_cents is not distinct from old.discount_cents
    and new.financial_notes is not distinct from old.financial_notes
    and new.cancellation_reason is not distinct from old.cancellation_reason
    and new.created_at is not distinct from old.created_at
  ) then
    raise exception 'completed appointment history is immutable' using errcode='23514';
  end if;
  if new.status='cancelled' and nullif(trim(new.cancellation_reason),'') is null then
    raise exception 'cancellation reason is required' using errcode='23514';
  end if;
  if (new.discount_cents is distinct from old.discount_cents or
      new.payment_method is distinct from old.payment_method or
      new.paid is distinct from old.paid or
      new.financial_notes is distinct from old.financial_notes) and not financial_rpc then
    raise exception 'use the financial operation for payment changes' using errcode='23514';
  end if;
  if new.amount_cents < coalesce((select sum(amount_cents) from public.appointment_payments where entry_id=old.id),0)+new.discount_cents then
    raise exception 'appointment amount cannot fall below recorded payments and discount' using errcode='23514';
  end if;
  return new;
end $$;
revoke all on function public.agenda_guard_entry_update() from public, anon, authenticated;

create or replace function public.agenda_record_payments(
  p_entry_id uuid,
  p_operation_id uuid,
  p_payments jsonb,
  p_discount_cents integer default 0,
  p_notes text default null,
  p_finalize boolean default false
)
returns jsonb language plpgsql security definer set search_path = '' as $$
declare
  e public.calendar_entries%rowtype;
  due bigint;
  received bigint;
  batch_total bigint:=0;
  methods text[];
  item jsonb;
  method_name text;
  amount_text text;
  amount integer;
  discount_value integer;
begin
  if not public.is_agenda_admin() then raise exception 'not authorized' using errcode='42501'; end if;
  if p_entry_id is null or p_operation_id is null or p_finalize is null or p_payments is null or
     jsonb_typeof(p_payments) is distinct from 'array' or (p_finalize and p_discount_cents is null) then
    raise exception 'invalid payment request' using errcode='22023';
  end if;
  select * into e from public.calendar_entries where id=p_entry_id and kind='appointment' for update;
  if not found then raise exception 'appointment not found' using errcode='P0002'; end if;
  if exists(select 1 from public.appointment_payment_batches where id=p_operation_id and entry_id=p_entry_id) then
    select coalesce(sum(amount_cents),0) into received from public.appointment_payments where entry_id=p_entry_id;
    return jsonb_build_object('duplicate',true,'received_cents',received);
  end if;
  if p_finalize and e.status in ('cancelled','no_show','completed') then
    raise exception 'appointment cannot be finalized from current status' using errcode='23514';
  end if;
  if not p_finalize and e.status<>'completed' then
    raise exception 'only completed appointments can receive later payments' using errcode='23514';
  end if;
  if not p_finalize and jsonb_array_length(p_payments)=0 then
    raise exception 'include a payment amount' using errcode='23514';
  end if;
  discount_value := case when p_finalize then p_discount_cents else e.discount_cents end;
  if discount_value is null or discount_value<0 or discount_value>e.amount_cents then
    raise exception 'invalid discount' using errcode='23514';
  end if;
  due := e.amount_cents-discount_value;
  select coalesce(sum(amount_cents),0) into received from public.appointment_payments where entry_id=p_entry_id;
  for item in select value from jsonb_array_elements(p_payments) as parts(value) loop
    if jsonb_typeof(item) is distinct from 'object' then
      raise exception 'invalid payment part' using errcode='22023';
    end if;
    method_name := item->>'method';
    amount_text := item->>'amount_cents';
    if method_name is null or method_name not in ('pix','cash','debit','credit') then
      raise exception 'invalid payment method' using errcode='22023';
    end if;
    if amount_text is null or amount_text !~ '^[0-9]{1,9}$' then
      raise exception 'invalid payment amount' using errcode='22023';
    end if;
    amount := amount_text::integer;
    if amount<1 or amount>100000000 then
      raise exception 'invalid payment amount' using errcode='23514';
    end if;
    batch_total := batch_total+amount;
  end loop;
  if batch_total>due-received then
    raise exception 'payments exceed amount due' using errcode='23514';
  end if;

  insert into public.appointment_payment_batches(id,entry_id) values(p_operation_id,p_entry_id);
  for item in select value from jsonb_array_elements(p_payments) as parts(value) loop
    insert into public.appointment_payments(batch_id,entry_id,amount_cents,method,received_at_is_estimated,notes)
    values(p_operation_id,p_entry_id,(item->>'amount_cents')::integer,item->>'method',false,left(p_notes,1000));
  end loop;
  select coalesce(sum(amount_cents),0),array_agg(distinct method)
    into received,methods from public.appointment_payments where entry_id=p_entry_id;

  insert into private.agenda_financial_context(transaction_id,backend_pid,entry_id,operation_id,authorized_user)
  values(txid_current(),pg_backend_pid(),p_entry_id,p_operation_id,auth.uid());
  update public.calendar_entries set
    status=case when p_finalize then 'completed' else status end,
    discount_cents=case when p_finalize then p_discount_cents else discount_cents end,
    financial_notes=case when p_finalize then nullif(left(trim(p_notes),2000),'') else financial_notes end,
    payment_method=case when cardinality(methods)>1 then 'mixed' when cardinality(methods)=1 then methods[1] else null end,
    paid=(received>=due)
  where id=p_entry_id;
  delete from private.agenda_financial_context
  where transaction_id=txid_current() and backend_pid=pg_backend_pid()
    and entry_id=p_entry_id and operation_id=p_operation_id and authorized_user=auth.uid();
  return jsonb_build_object('duplicate',false,'received_cents',received,'due_cents',due,'pending_cents',due-received);
end $$;
revoke all on function public.agenda_record_payments(uuid,uuid,jsonb,integer,text,boolean) from public, anon, authenticated;
grant execute on function public.agenda_record_payments(uuid,uuid,jsonb,integer,text,boolean) to authenticated;

create or replace function public.agenda_close_day_internal(p_date date,p_skip_pending boolean default false,p_is_automatic boolean default false)
returns jsonb language plpgsql security definer set search_path = '' as $$
declare snapshot_value jsonb; finish time;
begin
  if p_date is null then raise exception 'closing date is required' using errcode='22023'; end if;
  perform pg_advisory_xact_lock(hashtextextended('agenda-close-'||p_date::text,0));
  select closing_time into finish from public.agenda_settings where id=true;
  if not found or finish is null then raise exception 'daily closing settings are not configured' using errcode='23514'; end if;
  if p_date>(now() at time zone 'America/Sao_Paulo')::date or
     (p_date=(now() at time zone 'America/Sao_Paulo')::date and (now() at time zone 'America/Sao_Paulo')::time<finish) then
    raise exception 'daily closing time has not arrived' using errcode='23514';
  end if;
  if exists(select 1 from public.daily_closings where closing_date=p_date) then
    if p_skip_pending then return null; end if;
    raise exception 'day already closed' using errcode='23505';
  end if;
  if exists(select 1 from public.calendar_entries e where e.kind='appointment'
    and (e.starts_at at time zone 'America/Sao_Paulo')::date=p_date
    and e.status in ('scheduled','confirmed','in_service')) then
    if p_skip_pending then return null; end if;
    raise exception 'appointments require review before closing' using errcode='23514';
  end if;
  select jsonb_build_object(
    'closing_date',p_date,
    'completed',count(*) filter(where e.status='completed'),
    'cancelled',count(*) filter(where e.status='cancelled'),
    'no_show',count(*) filter(where e.status='no_show'),
    'awaiting_review',count(*) filter(where e.status in ('scheduled','confirmed','in_service')),
    'received_cents',coalesce(sum(pay.known_total),0),
    'legacy_received_cents',coalesce(sum(pay.legacy_total),0),
    'pending_cents',coalesce(sum(greatest(e.amount_cents-e.discount_cents,0)-pay.all_total) filter(where e.status='completed'),0),
    'by_method',coalesce((select jsonb_object_agg(q.method,q.total) from (
      select method,sum(amount_cents) total from public.appointment_payments
      where entry_id in (select id from public.calendar_entries where kind='appointment'
        and (starts_at at time zone 'America/Sao_Paulo')::date=p_date)
      group by method) q),'{}'::jsonb)
  ) into snapshot_value
  from public.calendar_entries e
  left join lateral (
    select coalesce(sum(amount_cents) filter(where not received_at_is_estimated),0) known_total,
      coalesce(sum(amount_cents) filter(where received_at_is_estimated),0) legacy_total,
      coalesce(sum(amount_cents),0) all_total
    from public.appointment_payments where entry_id=e.id
  ) pay on true
  where e.kind='appointment' and (e.starts_at at time zone 'America/Sao_Paulo')::date=p_date;
  insert into public.daily_closings(closing_date,snapshot,closed_by,closed_by_system)
  values(p_date,coalesce(snapshot_value,'{}'::jsonb),case when p_is_automatic then null else auth.uid() end,p_is_automatic);
  return snapshot_value;
end $$;
revoke all on function public.agenda_close_day_internal(date,boolean,boolean) from public, anon, authenticated;

-- Mantém acessível apenas os endpoints já previstos no Bloco 05.
revoke all on function public.agenda_close_day(date) from public, anon, authenticated;
grant execute on function public.agenda_close_day(date) to authenticated;
revoke all on function public.agenda_pending_closings() from public, anon, authenticated;
grant execute on function public.agenda_pending_closings() to authenticated;
revoke all on function public.agenda_auto_close_due_days(date) from public, anon, authenticated;
grant execute on function public.agenda_auto_close_due_days(date) to postgres;

commit;
