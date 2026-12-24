begin;

alter table public.appointment_corrections
    add column request_data jsonb,
    add column response_data jsonb,
    add constraint correction_request_object
        check (
            request_data is null
            or jsonb_typeof(request_data) = 'object'
        ),
    add constraint correction_response_object
        check (
            response_data is null
            or jsonb_typeof(response_data) = 'object'
        ),
    add constraint correction_request_response_pair
        check (
            (request_data is null) =
            (response_data is null)
        );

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

    if v_net < v_received then
        raise exception 'Credit treatment requires separate validation'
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

commit;