begin;

create or replace function public.agenda_create_appointment(
    p_entry_id uuid,
    p_client_id uuid,
    p_starts_at timestamptz,
    p_selection jsonb,
    p_expected_amount_cents integer,
    p_expected_duration_minutes integer,
    p_notes text default null
)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
    v_prepared jsonb;
    v_item jsonb;
    v_amount integer;
    v_duration integer;
    v_title text;
    v_procedure uuid;
    v_day date;
    v_entry public.calendar_entries%rowtype;
begin

    if public.is_agenda_admin() is distinct from true then
        raise exception 'Access denied'
            using errcode = '42501';
    end if;

    if p_entry_id is null
       or p_client_id is null
       or p_starts_at is null
       or not isfinite(p_starts_at)
       or p_expected_amount_cents is null
       or p_expected_duration_minutes is null
       or char_length(coalesce(p_notes, '')) > 3000
    then
        raise exception 'Invalid appointment request'
            using errcode = '22023';
    end if;

    v_day := (
        p_starts_at at time zone 'America/Sao_Paulo'
    )::date;

    perform pg_advisory_xact_lock(
        hashtextextended(
            'agenda-close-' || v_day::text,
            0
        )
    );

    if exists (
        select 1
        from public.daily_closings
        where closing_date = v_day
    ) then
        raise exception 'Closed day cannot receive appointments'
            using errcode = '23514';
    end if;

    perform c.id
    from public.clients c
    where c.id = p_client_id
      and c.active
    for share;

    if not found then
        raise exception 'Client unavailable'
            using errcode = '23514';
    end if;

    v_prepared := private.agenda_prepare_items(
        null,
        null,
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
        raise exception 'Catalog changed; review appointment'
            using errcode = '40001';
    end if;

    select left(
        string_agg(
            j.value ->> 'procedure_name',
            ' + '
            order by j.ordinality
        ),
        160
    )
    into v_title
    from jsonb_array_elements(
        v_prepared -> 'items'
    ) with ordinality as j(value, ordinality);

    v_procedure := (
        v_prepared -> 'items' -> 0 ->> 'procedure_id'
    )::uuid;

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
        'create',
        null
    );

    insert into public.calendar_entries (
        id,
        kind,
        client_id,
        procedure_id,
        title,
        starts_at,
        ends_at,
        status,
        notes,
        amount_cents,
        paid,
        items_version
    )
    values (
        p_entry_id,
        'appointment',
        p_client_id,
        v_procedure,
        v_title,
        p_starts_at,
        p_starts_at + make_interval(mins => v_duration),
        'scheduled',
        nullif(trim(p_notes), ''),
        v_amount,
        false,
        1
    )
    returning * into v_entry;

    for v_item in
        select value
        from jsonb_array_elements(
            v_prepared -> 'items'
        )
    loop

        insert into public.appointment_items (
            entry_id,
            procedure_id,
            position,
            procedure_name,
            duration_minutes,
            price_cents
        )
        values (
            v_entry.id,
            (v_item ->> 'procedure_id')::uuid,
            (v_item ->> 'position')::integer,
            v_item ->> 'procedure_name',
            (v_item ->> 'duration_minutes')::integer,
            (v_item ->> 'price_cents')::integer
        );

    end loop;

    perform private.agenda_check_items_integrity(
        v_entry.id
    );

    delete from private.agenda_write_context
    where transaction_id = txid_current()
      and backend_pid = pg_backend_pid()
      and entry_id = p_entry_id
      and authorized_user = auth.uid();

    if not found then
        raise exception 'Missing write authorization'
            using errcode = '23514';
    end if;

    return jsonb_build_object(
        'entry_id', v_entry.id,
        'revision', v_entry.revision,
        'amount_cents', v_amount,
        'duration_minutes', v_duration,
        'starts_at', v_entry.starts_at,
        'ends_at', v_entry.ends_at,
        'items', v_prepared -> 'items'
    );

end;
$$;

revoke all on function
    public.agenda_create_appointment(
        uuid, uuid, timestamptz, jsonb,
        integer, integer, text
    )
    from public, anon, authenticated;

grant execute on function
    public.agenda_create_appointment(
        uuid, uuid, timestamptz, jsonb,
        integer, integer, text
    )
    to authenticated;

create or replace function public.agenda_edit_appointment(
    p_entry_id uuid,
    p_expected_revision bigint,
    p_client_id uuid,
    p_starts_at timestamptz,
    p_selection jsonb,
    p_expected_amount_cents integer,
    p_expected_duration_minutes integer,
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
    v_item jsonb;
    v_amount integer;
    v_duration integer;
    v_title text;
    v_old_day date;
    v_new_day date;
begin

    if public.is_agenda_admin() is distinct from true then
        raise exception 'Access denied'
            using errcode = '42501';
    end if;

    if p_entry_id is null
       or p_expected_revision is null
       or p_expected_revision < 0
       or p_client_id is null
       or p_starts_at is null
       or not isfinite(p_starts_at)
       or p_expected_amount_cents is null
       or p_expected_duration_minutes is null
       or char_length(coalesce(p_notes, '')) > 3000
    then
        raise exception 'Invalid edit request'
            using errcode = '22023';
    end if;

    v_old := private.agenda_lock_revision(
        p_entry_id,
        p_expected_revision
    );

    if v_old.kind <> 'appointment'
       or v_old.status not in (
           'scheduled',
           'confirmed',
           'in_service'
       )
    then
        raise exception 'Appointment requires another operation'
            using errcode = '23514';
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
            least(v_old_day, v_new_day)::text,
            0
        )
    );

    perform pg_advisory_xact_lock(
        hashtextextended(
            'agenda-close-' ||
            greatest(v_old_day, v_new_day)::text,
            0
        )
    );

    if exists (
        select 1
        from public.daily_closings
        where closing_date in (v_old_day, v_new_day)
    ) then
        raise exception 'Closed day requires correction operation'
            using errcode = '23514';
    end if;

    perform c.id
    from public.clients c
    where c.id = p_client_id
      and (
          c.active
          or c.id = v_old.client_id
      )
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

    select left(
        string_agg(
            j.value ->> 'procedure_name',
            ' + '
            order by j.ordinality
        ),
        160
    )
    into v_title
    from jsonb_array_elements(
        v_prepared -> 'items'
    ) with ordinality as j(value, ordinality);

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
        'edit',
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
        notes = nullif(trim(p_notes), ''),
        items_version = 1
    where id = p_entry_id
    returning * into v_new;

    if v_new.revision <> p_expected_revision + 1 then
        raise exception 'Item-only edit requires revision protection'
            using errcode = '23514';
    end if;

    delete from public.appointment_items
    where entry_id = p_entry_id;

    for v_item in
        select value
        from jsonb_array_elements(
            v_prepared -> 'items'
        )
    loop

        insert into public.appointment_items(
            id,
            entry_id,
            procedure_id,
            position,
            procedure_name,
            duration_minutes,
            price_cents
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
            (v_item ->> 'price_cents')::integer
        );

    end loop;

    perform private.agenda_check_items_integrity(
        p_entry_id
    );

    delete from private.agenda_write_context
    where transaction_id = txid_current()
      and backend_pid = pg_backend_pid()
      and entry_id = p_entry_id
      and authorized_user = auth.uid();

    if not found then
        raise exception 'Missing write authorization'
            using errcode = '23514';
    end if;

    return jsonb_build_object(
        'entry_id', v_new.id,
        'revision', v_new.revision,
        'status', v_new.status,
        'amount_cents', v_amount,
        'duration_minutes', v_duration,
        'starts_at', v_new.starts_at,
        'ends_at', v_new.ends_at
    );

end;
$$;

revoke all on function
    public.agenda_edit_appointment(
        uuid, bigint, uuid, timestamptz,
        jsonb, integer, integer, text
    )
    from public, anon, authenticated;

grant execute on function
    public.agenda_edit_appointment(
        uuid, bigint, uuid, timestamptz,
        jsonb, integer, integer, text
    )
    to authenticated;

commit;