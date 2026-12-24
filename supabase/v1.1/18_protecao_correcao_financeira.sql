begin;

create or replace function public.agenda_guard_entry_update()
returns trigger language plpgsql security definer set search_path = '' as $$
declare target_day date; old_day date; financial_rpc boolean:=false; correction_rpc boolean:=false;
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
    correction_rpc :=
        private.agenda_has_correction_context(
            old.id,
            old.revision
        )
        and private.agenda_has_write_context(
            old.id,
            'correction',
            old.revision
        );

    if correction_rpc then

        if old.kind <> 'appointment'
           or new.kind <> 'appointment'
           or old.status <> 'completed'
           or new.status <> 'completed'
           or new.id is distinct from old.id
           or new.created_at is distinct from old.created_at
           or new.payment_method is distinct from old.payment_method
           or new.financial_notes is distinct from old.financial_notes
           or new.cancellation_reason is distinct from old.cancellation_reason
        then
            raise exception 'Invalid completed appointment correction'
                using errcode='23514';
        end if;

    end if;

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
    if exists(select 1 from public.daily_closings where closing_date in (target_day,old_day)) and not correction_rpc and not (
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

  if old.status='completed' and not correction_rpc and not (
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
      new.financial_notes is distinct from old.financial_notes) and not financial_rpc and not correction_rpc then
    raise exception 'use the financial operation for payment changes' using errcode='23514';
  end if;
  if correction_rpc then

    if not exists (
        select 1
        from private.agenda_correction_context c
        where c.transaction_id = txid_current()
          and c.backend_pid = pg_backend_pid()
          and c.entry_id = old.id
          and c.authorized_user = auth.uid()
          and c.expected_revision = old.revision
          and c.expected_net_cents =
              new.amount_cents::bigint - new.discount_cents
          and c.expected_received_cents = (
              select coalesce(sum(p.amount_cents),0)
              from public.appointment_payments p
              where p.entry_id = old.id
          )
          and (
              c.adjustment_confirmed
              or (
                  new.amount_cents is not distinct from old.amount_cents
                  and new.discount_cents is not distinct from old.discount_cents
                  and new.client_id is not distinct from old.client_id
                  and new.starts_at is not distinct from old.starts_at
                  and new.ends_at is not distinct from old.ends_at
                  and not exists (
                      select 1
                      from public.daily_closings d
                      where d.closing_date in (target_day,old_day)
                  )
              )
          )
    ) then
        raise exception 'Correction authorization mismatch'
            using errcode='23514';
    end if;

    if new.discount_cents < 0
       or new.discount_cents > new.amount_cents
    then
        raise exception 'Invalid corrected discount'
            using errcode='23514';
    end if;

    if new.paid is distinct from (
        (
            select coalesce(sum(p.amount_cents),0)
            from public.appointment_payments p
            where p.entry_id = old.id
        ) >= new.amount_cents::bigint - new.discount_cents
    ) then
        raise exception 'Incorrect corrected payment status'
            using errcode='23514';
    end if;

  end if;

  if new.amount_cents < coalesce((select sum(amount_cents) from public.appointment_payments where entry_id=old.id),0)+new.discount_cents then
    raise exception 'appointment amount cannot fall below recorded payments and discount' using errcode='23514';
  end if;
  return new;
end $$;
revoke all on function public.agenda_guard_entry_update() from public, anon, authenticated;

commit;