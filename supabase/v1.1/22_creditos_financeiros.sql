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

  if not correction_rpc and new.amount_cents < coalesce((select sum(amount_cents) from public.appointment_payments where entry_id=old.id),0)+new.discount_cents then
    raise exception 'appointment amount cannot fall below recorded payments and discount' using errcode='23514';
  end if;
  return new;
end $$;
revoke all on function public.agenda_guard_entry_update() from public, anon, authenticated;

create or replace function public.agenda_correct_completed(
    p_entry_id uuid,
    p_expected_revision bigint,
    p_operation_id uuid,
    p_client_id uuid,
    p_starts_at timestamptz,
    p_selection jsonb,
    p_expected_amount_cents integer,
    p_expected_duration_minutes integer,
    p_discount_cents integer,
    p_expected_received_cents bigint,
    p_reason text,
    p_confirm_adjustment boolean,
    p_notes text default null
)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
    v_old public.calendar_entries%rowtype;
    v_new public.calendar_entries%rowtype;
    v_prepared jsonb;
    v_request jsonb;
    v_response jsonb;
    v_existing public.appointment_corrections%rowtype;
    v_item jsonb;
    v_before jsonb;
    v_after jsonb;
    v_original_items jsonb;
    v_amount integer;
    v_duration integer;
    v_title text;
    v_received bigint;
    v_net bigint;
    v_old_day date;
    v_new_day date;
    v_old_closed boolean;
    v_new_closed boolean;
begin

    if public.is_agenda_admin() is distinct from true then
        raise exception 'Access denied'
            using errcode = '42501';
    end if;

    if p_entry_id is null
       or p_operation_id is null
       or p_expected_revision is null
       or p_expected_revision < 0
       or p_client_id is null
       or p_starts_at is null
       or not isfinite(p_starts_at)
       or p_expected_amount_cents is null
       or p_expected_duration_minutes is null
       or p_discount_cents is null
       or p_expected_received_cents is null
       or p_expected_received_cents < 0
       or p_confirm_adjustment is null
       or p_reason is null
       or length(btrim(p_reason)) not between 1 and 1000
       or length(coalesce(p_notes, '')) > 3000
    then
        raise exception 'Invalid correction request'
            using errcode = '22023';
    end if;

    v_request := jsonb_build_object(
        'entry_id', p_entry_id,
        'expected_revision', p_expected_revision,
        'operation_id', p_operation_id,
        'client_id', p_client_id,
        'starts_at_epoch', extract(epoch from p_starts_at),
        'selection', p_selection,
        'expected_amount_cents', p_expected_amount_cents,
        'expected_duration_minutes', p_expected_duration_minutes,
        'discount_cents', p_discount_cents,
        'expected_received_cents', p_expected_received_cents,
        'reason', btrim(p_reason),
        'confirm_adjustment', p_confirm_adjustment,
        'notes', nullif(trim(p_notes), '')
    );

    perform pg_advisory_xact_lock(
        hashtextextended(
            'agenda-correction-' || p_operation_id::text,
            0
        )
    );

    select *
    into v_existing
    from public.appointment_corrections
    where operation_id = p_operation_id;

    if found then

        if v_existing.corrected_by is distinct from auth.uid()
           or v_existing.entry_id is distinct from p_entry_id
           or v_existing.request_data is distinct from v_request
           or v_existing.response_data is null
        then
            raise exception 'Operation identifier already used'
                using errcode = '23505';
        end if;

        return v_existing.response_data ||
            jsonb_build_object('duplicate', true);

    end if;

    v_old := private.agenda_lock_revision(
        p_entry_id,
        p_expected_revision
    );

    if v_old.kind <> 'appointment'
       or v_old.status <> 'completed'
    then
        raise exception 'Only completed appointments can be corrected'
            using errcode = '23514';
    end if;

    if exists (
        select 1
        from public.appointment_corrections
        where operation_id = p_operation_id
    ) then
        raise exception 'Correction operation already registered'
            using errcode = '23505';
    end if;

    v_old_day := (
        v_old.starts_at at time zone 'America/Sao_Paulo'
    )::date;

    v_new_day := (
        p_starts_at at time zone 'America/Sao_Paulo'
    )::date;

    perform pg_advisory_xact_lock(
        hashtextextended(
            'agenda-close-' ||
            least(v_old_day, v_new_day)::text, 0
        )
    );

    perform pg_advisory_xact_lock(
        hashtextextended(
            'agenda-close-' ||
            greatest(v_old_day, v_new_day)::text, 0
        )
    );

    select exists (
        select 1
        from public.daily_closings
        where closing_date = v_old_day
    ) into v_old_closed;

    select exists (
        select 1
        from public.daily_closings
        where closing_date = v_new_day
    ) into v_new_closed;

    perform c.id
    from public.clients c
    where c.id = p_client_id
      and (c.active or c.id = v_old.client_id)
    for share;

    if not found then
        raise exception 'Client unavailable'
            using errcode = '23514';
    end if;

    v_prepared := private.agenda_prepare_items(
        p_entry_id,
        p_expected_revision,
        p_selection
    );

    v_amount :=
        (v_prepared ->> 'amount_cents')::integer;

    v_duration :=
        (v_prepared ->> 'duration_minutes')::integer;

    if v_amount is distinct from p_expected_amount_cents
       or v_duration is distinct from
          p_expected_duration_minutes
    then
        raise exception 'Appointment totals changed'
            using errcode = '40001';
    end if;

    if p_discount_cents < 0
       or p_discount_cents > v_amount
    then
        raise exception 'Invalid discount'
            using errcode = '23514';
    end if;

    v_net := v_amount::bigint - p_discount_cents;

    select coalesce(sum(amount_cents), 0)
    into v_received
    from public.appointment_payments
    where entry_id = p_entry_id;

    if v_received is distinct from
       p_expected_received_cents
    then
        raise exception 'Payments changed; review correction'
            using errcode = '40001';
    end if;

    if v_net < v_received
       and p_confirm_adjustment is distinct from true
    then
        raise exception 'Credit confirmation required'
            using errcode = '23514';
    end if;

    if (
        v_old_closed
        or v_new_closed
        or v_amount is distinct from v_old.amount_cents
        or p_discount_cents is distinct from v_old.discount_cents
        or p_client_id is distinct from v_old.client_id
        or p_starts_at is distinct from v_old.starts_at
        or (
            p_starts_at + make_interval(mins => v_duration)
        ) is distinct from v_old.ends_at
    ) and p_confirm_adjustment is distinct from true
    then
        raise exception 'Additional confirmation required'
            using errcode = '23514';
    end if;

    select jsonb_build_object(
        'entry', to_jsonb(v_old),
        'items', coalesce(
            jsonb_agg(to_jsonb(h) order by h.position),
            '[]'::jsonb
        )
    )
    into v_before
    from public.agenda_get_appointment_items(p_entry_id) h;

    select coalesce(
        jsonb_object_agg(
            i.id::text,
            to_jsonb(i.created_at)
        ),
        '{}'::jsonb
    )
    into v_original_items
    from public.appointment_items i
    where i.entry_id = p_entry_id;

    select left(
        string_agg(
            j.value ->> 'procedure_name',
            ' + ' order by j.ordinality
        ), 160
    )
    into v_title
    from jsonb_array_elements(
        v_prepared -> 'items'
    ) with ordinality as j(value, ordinality);

    insert into private.agenda_correction_context (
        transaction_id,
        backend_pid,
        entry_id,
        operation_id,
        authorized_user,
        expected_revision,
        adjustment_confirmed,
        expected_received_cents,
        expected_net_cents
    )
    values (
        txid_current(),
        pg_backend_pid(),
        p_entry_id,
        p_operation_id,
        auth.uid(),
        p_expected_revision,
        p_confirm_adjustment,
        v_received,
        v_net
    );

    insert into private.agenda_write_context (
        transaction_id,
        backend_pid,
        entry_id,
        authorized_user,
        operation,
        expected_revision
    )
    values (
        txid_current(),
        pg_backend_pid(),
        p_entry_id,
        auth.uid(),
        'correction',
        p_expected_revision
    );

    update public.calendar_entries
    set
        client_id = p_client_id,
        procedure_id = (
            v_prepared -> 'items' -> 0 ->> 'procedure_id'
        )::uuid,
        title = v_title,
        starts_at = p_starts_at,
        ends_at = p_starts_at +
            make_interval(mins => v_duration),
        amount_cents = v_amount,
        discount_cents = p_discount_cents,
        paid = (v_received >= v_net),
        notes = nullif(trim(p_notes), ''),
        items_version = 1
    where id = p_entry_id
    returning * into v_new;

    if v_new.status <> 'completed'
       or v_new.revision <> p_expected_revision + 1
    then
        raise exception 'Correction integrity failure'
            using errcode = '23514';
    end if;

    delete from public.appointment_items
    where entry_id = p_entry_id;

    for v_item in
        select value
        from jsonb_array_elements(v_prepared -> 'items')
    loop

        insert into public.appointment_items (
            id,
            entry_id,
            procedure_id,
            position,
            procedure_name,
            duration_minutes,
            price_cents,
            created_at
        )
        values (
            coalesce(
                (v_item ->> 'item_id')::uuid,
                gen_random_uuid()
            ),
            p_entry_id,
            (v_item ->> 'procedure_id')::uuid,
            (v_item ->> 'position')::integer,
            v_item ->> 'procedure_name',
            (v_item ->> 'duration_minutes')::integer,
            (v_item ->> 'price_cents')::integer,
            coalesce(
                (
                    v_original_items ->>
                    (v_item ->> 'item_id')
                )::timestamptz,
                clock_timestamp()
            )
        );

    end loop;

    perform private.agenda_check_items_integrity(
        p_entry_id
    );

    select jsonb_build_object(
        'entry', to_jsonb(v_new),
        'items', coalesce(
            jsonb_agg(to_jsonb(i) order by i.position),
            '[]'::jsonb
        )
    )
    into v_after
    from public.appointment_items i
    where i.entry_id = p_entry_id;

    v_response := jsonb_build_object(
        'entry_id', p_entry_id,
        'operation_id', p_operation_id,
        'revision', v_new.revision,
        'status', v_new.status,
        'amount_cents', v_amount,
        'discount_cents', p_discount_cents,
        'net_cents', v_net,
        'received_cents', v_received,
        'pending_cents', greatest(v_net - v_received, 0),
        'credit_cents', greatest(v_received - v_net, 0),
        'paid', v_new.paid,
        'duplicate', false
    );

    insert into public.appointment_corrections (
        operation_id,
        entry_id,
        revision_before,
        revision_after,
        corrected_by,
        reason,
        before_data,
        after_data,
        original_day,
        corrected_day,
        original_day_closed,
        corrected_day_closed,
        previous_net_cents,
        corrected_net_cents,
        received_cents,
        adjustment_confirmed,
        request_data,
        response_data
    )
    values (
        p_operation_id,
        p_entry_id,
        v_old.revision,
        v_new.revision,
        auth.uid(),
        btrim(p_reason),
        v_before,
        v_after,
        v_old_day,
        v_new_day,
        v_old_closed,
        v_new_closed,
        v_old.amount_cents::bigint - v_old.discount_cents,
        v_net,
        v_received,
        p_confirm_adjustment,
        v_request,
        v_response
    );

    delete from private.agenda_write_context
    where transaction_id = txid_current()
      and backend_pid = pg_backend_pid()
      and entry_id = p_entry_id
      and authorized_user = auth.uid()
      and operation = 'correction';

    if not found then
        raise exception 'Missing write context'
            using errcode = '23514';
    end if;

    delete from private.agenda_correction_context
    where transaction_id = txid_current()
      and backend_pid = pg_backend_pid()
      and entry_id = p_entry_id
      and operation_id = p_operation_id
      and authorized_user = auth.uid();

    if not found then
        raise exception 'Missing correction context'
            using errcode = '23514';
    end if;

    return v_response;

end;
$$;

revoke all on function public.agenda_correct_completed(
    uuid, bigint, uuid, uuid, timestamptz,
    jsonb, integer, integer, integer, bigint,
    text, boolean, text
) from public, anon, authenticated;

grant execute on function public.agenda_correct_completed(
    uuid, bigint, uuid, uuid, timestamptz,
    jsonb, integer, integer, integer, bigint,
    text, boolean, text
) to authenticated;

create function public.agenda_get_financial_balance(
    p_entry_id uuid
)
returns jsonb
language plpgsql
stable
security invoker
set search_path = ''
as $$
declare
    v_entry public.calendar_entries%rowtype;
    v_received bigint;
    v_net bigint;
begin

    if public.is_agenda_admin() is distinct from true then
        raise exception 'Access denied'
            using errcode = '42501';
    end if;

    select *
    into v_entry
    from public.calendar_entries
    where id = p_entry_id
      and kind = 'appointment';

    if not found then
        raise exception 'Appointment not found'
            using errcode = 'P0002';
    end if;

    select coalesce(sum(amount_cents), 0)
    into v_received
    from public.appointment_payments
    where entry_id = p_entry_id;

    v_net := greatest(
        v_entry.amount_cents::bigint -
        v_entry.discount_cents,
        0
    );

    return jsonb_build_object(
        'entry_id', v_entry.id,
        'revision', v_entry.revision,
        'status', v_entry.status,
        'amount_cents', v_entry.amount_cents,
        'discount_cents', v_entry.discount_cents,
        'net_cents', v_net,
        'received_cents', v_received,
        'pending_cents', greatest(v_net - v_received, 0),
        'credit_cents', greatest(v_received - v_net, 0),
        'paid', v_entry.paid
    );

end;
$$;

revoke all on function
    public.agenda_get_financial_balance(uuid)
    from public, anon, authenticated;

grant execute on function
    public.agenda_get_financial_balance(uuid)
    to authenticated;

commit;