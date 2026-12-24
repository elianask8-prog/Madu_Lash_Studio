begin;

create or replace function private.agenda_prepare_items(
    p_entry_id uuid,
    p_expected_revision bigint,
    p_selection jsonb
)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
    v_historical jsonb := '[]'::jsonb;
    v_result jsonb := '[]'::jsonb;
    v_used integer[] := array[]::integer[];
    v_selection jsonb;
    v_item jsonb;
    v_source text;
    v_position integer;
    v_procedure uuid;
    v_new_ids uuid[];
    v_minutes bigint := 0;
    v_cents bigint := 0;
    v_index integer := 0;
begin

    if public.is_agenda_admin() is distinct from true then
        raise exception 'Access denied'
            using errcode = '42501';
    end if;

    if jsonb_typeof(p_selection) is distinct from 'array' then
        raise exception 'Invalid item selection'
            using errcode = '22023';
    end if;

    if jsonb_array_length(p_selection) not between 1 and 20 then
        raise exception 'Invalid number of items'
            using errcode = '22023';
    end if;

    if p_entry_id is not null then

        select coalesce(
            jsonb_agg(to_jsonb(h) order by h.position),
            '[]'::jsonb
        )
        into v_historical
        from private.agenda_historical_items(
            p_entry_id,
            p_expected_revision
        ) h;

    elsif p_expected_revision is not null then

        raise exception 'Unexpected revision'
            using errcode = '22023';

    end if;

    for v_selection in
        select value
        from jsonb_array_elements(p_selection)
    loop

        if jsonb_typeof(v_selection) <> 'object' then
            raise exception 'Invalid item'
                using errcode = '22023';
        end if;

        if v_selection ? 'price_cents' then

            if jsonb_typeof(
                v_selection -> 'price_cents'
            ) is distinct from 'number'
               or coalesce(
                   v_selection ->> 'price_cents', ''
               ) !~ '^(0|[1-9][0-9]{0,8})$'
            then
                raise exception 'Invalid custom price'
                    using errcode = '22023';
            end if;

            if (v_selection ->> 'price_cents')::bigint
                not between 0 and 100000000
            then
                raise exception 'Custom price exceeds limits'
                    using errcode = '23514';
            end if;

        end if;

        if v_selection ? 'duration_minutes' then

            if jsonb_typeof(
                v_selection -> 'duration_minutes'
            ) is distinct from 'number'
               or coalesce(
                   v_selection ->> 'duration_minutes', ''
               ) !~ '^[1-9][0-9]{0,2}$'
            then
                raise exception 'Invalid custom duration'
                    using errcode = '22023';
            end if;

            if (v_selection ->> 'duration_minutes')::integer
                not between 5 and 720
            then
                raise exception 'Custom duration exceeds limits'
                    using errcode = '23514';
            end if;

        end if;

        v_source := v_selection ->> 'source';

        if v_source = 'historical' then

            if (v_selection - 'source' - 'position' - 'price_cents' - 'duration_minutes')
                <> '{}'::jsonb
               or jsonb_typeof(v_selection -> 'position')
                   is distinct from 'number'
               or coalesce(v_selection ->> 'position', '')
                   !~ '^([1-9]|1[0-9]|20)$'
            then
                raise exception 'Invalid historical reference'
                    using errcode = '22023';
            end if;

        elsif v_source = 'catalog' then

            if (v_selection - 'source' - 'procedure_id' - 'price_cents' - 'duration_minutes')
                <> '{}'::jsonb
               or jsonb_typeof(v_selection -> 'procedure_id')
                   is distinct from 'string'
            then
                raise exception 'Invalid catalog reference'
                    using errcode = '22023';
            end if;

            v_procedure :=
                (v_selection ->> 'procedure_id')::uuid;

        else

            raise exception 'Invalid item source'
                using errcode = '22023';

        end if;

    end loop;

    select array_agg(distinct
        (j.value ->> 'procedure_id')::uuid
    )
    into v_new_ids
    from jsonb_array_elements(p_selection) j
    where j.value ->> 'source' = 'catalog';

    perform p.id
    from public.procedures p
    where p.id = any(v_new_ids)
    order by p.id
    for share;

    for v_selection in
        select value
        from jsonb_array_elements(p_selection)
    loop

        v_index := v_index + 1;
        v_source := v_selection ->> 'source';
        v_item := null;

        if v_source = 'historical' then

            v_position :=
                (v_selection ->> 'position')::integer;

            if v_position = any(v_used) then
                raise exception 'Historical item duplicated'
                    using errcode = '23514';
            end if;

            select h.value
            into v_item
            from jsonb_array_elements(v_historical) h
            where (h.value ->> 'position')::integer
                = v_position;

            if not found then
                raise exception 'Historical item not found'
                    using errcode = '23514';
            end if;

            v_used := array_append(v_used, v_position);

        else

            v_procedure :=
                (v_selection ->> 'procedure_id')::uuid;

            select jsonb_build_object(
                'item_id', null,
                'procedure_id', c.procedure_id,
                'procedure_name', c.procedure_name,
                'duration_minutes', c.duration_minutes,
                'price_cents', c.price_cents,
                'legacy', false
            )
            into strict v_item
            from private.agenda_catalog_items(
                array[v_procedure]
            ) c;

        end if;

        if v_selection ? 'price_cents' then

            v_item := v_item || jsonb_build_object(
                'price_cents',
                (v_selection ->> 'price_cents')::integer
            );

        end if;

        if v_selection ? 'duration_minutes' then

            v_item := v_item || jsonb_build_object(
                'duration_minutes',
                (v_selection ->> 'duration_minutes')::integer
            );

        end if;

        v_item := v_item || jsonb_build_object(
            'position', v_index
        );

        v_minutes := v_minutes +
            (v_item ->> 'duration_minutes')::integer;

        v_cents := v_cents +
            (v_item ->> 'price_cents')::integer;

        v_result := v_result ||
            jsonb_build_array(v_item);

    end loop;

    if v_minutes not between 5 and 720
       or v_cents not between 0 and 100000000
    then
        raise exception 'Appointment totals exceed limits'
            using errcode = '23514';
    end if;

    return jsonb_build_object(
        'items', v_result,
        'duration_minutes', v_minutes,
        'amount_cents', v_cents
    );

end;
$$;

revoke all on function
    private.agenda_prepare_items(uuid, bigint, jsonb)
    from public, anon, authenticated;

commit;