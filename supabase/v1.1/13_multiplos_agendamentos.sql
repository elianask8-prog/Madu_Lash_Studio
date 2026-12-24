begin;

create function public.agenda_create_appointments(
    p_client_id uuid,
    p_appointments jsonb
)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
    v_item jsonb;
    v_result jsonb := '[]'::jsonb;
    v_created jsonb;
    v_ids uuid[] := array[]::uuid[];
    v_id uuid;
    v_day date;
    v_start timestamptz;
begin

    if public.is_agenda_admin() is distinct from true then
        raise exception 'Access denied'
            using errcode = '42501';
    end if;

    if p_client_id is null
       or jsonb_typeof(p_appointments)
           is distinct from 'array'
    then
        raise exception 'Invalid appointment batch'
            using errcode = '22023';
    end if;

    if jsonb_array_length(p_appointments)
        not between 1 and 20
    then
        raise exception 'Invalid batch size'
            using errcode = '22023';
    end if;

    for v_item in
        select value
        from jsonb_array_elements(p_appointments)
    loop

        if jsonb_typeof(v_item)
            is distinct from 'object'
        then
            raise exception 'Invalid appointment'
                using errcode = '22023';
        end if;

        if (
            v_item
            - 'entry_id'
            - 'starts_at'
            - 'selection'
            - 'amount_cents'
            - 'duration_minutes'
            - 'notes'
        ) <> '{}'::jsonb
        then
            raise exception 'Unexpected appointment fields'
                using errcode = '22023';
        end if;

        if jsonb_typeof(v_item -> 'entry_id')
                is distinct from 'string'
           or jsonb_typeof(v_item -> 'starts_at')
                is distinct from 'string'
           or jsonb_typeof(v_item -> 'selection')
                is distinct from 'array'
           or jsonb_typeof(v_item -> 'amount_cents')
                is distinct from 'number'
           or jsonb_typeof(v_item -> 'duration_minutes')
                is distinct from 'number'
           or (
                v_item ? 'notes'
                and jsonb_typeof(v_item -> 'notes')
                    not in ('string', 'null')
           )
        then
            raise exception 'Invalid appointment fields'
                using errcode = '22023';
        end if;

        if coalesce(v_item ->> 'amount_cents', '')
                !~ '^[0-9]{1,9}$'
           or coalesce(v_item ->> 'duration_minutes', '')
                !~ '^[0-9]{1,3}$'
        then
            raise exception 'Invalid appointment totals'
                using errcode = '22023';
        end if;

        if (v_item ->> 'starts_at')
            !~ '(Z|[+-][0-9]{2}:[0-9]{2})$'
        then
            raise exception 'Explicit timezone required'
                using errcode = '22023';
        end if;

        v_id := (v_item ->> 'entry_id')::uuid;
        v_start := (v_item ->> 'starts_at')::timestamptz;

        if not isfinite(v_start) then
            raise exception 'Invalid appointment date'
                using errcode = '22023';
        end if;

        if v_id = any(v_ids) then
            raise exception 'Duplicate appointment identifier'
                using errcode = '23514';
        end if;

        v_ids := array_append(v_ids, v_id);

    end loop;

    for v_day in

        select distinct (
            (j.value ->> 'starts_at')::timestamptz
            at time zone 'America/Sao_Paulo'
        )::date

        from jsonb_array_elements(p_appointments) j

        order by 1

    loop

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
            raise exception 'Batch contains a closed day'
                using errcode = '23514';
        end if;

    end loop;

    for v_item in

        select value
        from jsonb_array_elements(p_appointments)
        order by
            (value ->> 'starts_at')::timestamptz,
            (value ->> 'entry_id')::uuid

    loop

        v_created := public.agenda_create_appointment(
            (v_item ->> 'entry_id')::uuid,
            p_client_id,
            (v_item ->> 'starts_at')::timestamptz,
            v_item -> 'selection',
            (v_item ->> 'amount_cents')::integer,
            (v_item ->> 'duration_minutes')::integer,
            v_item ->> 'notes'
        );

        v_result := v_result ||
            jsonb_build_array(v_created);

    end loop;

    return jsonb_build_object(
        'client_id', p_client_id,
        'created_count', jsonb_array_length(v_result),
        'appointments', v_result
    );

end;
$$;

revoke all on function
    public.agenda_create_appointments(uuid, jsonb)
    from public, anon, authenticated;

grant execute on function
    public.agenda_create_appointments(uuid, jsonb)
    to authenticated;

commit;