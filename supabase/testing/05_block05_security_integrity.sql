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
