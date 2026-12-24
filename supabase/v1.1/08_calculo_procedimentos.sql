begin;

create function private.agenda_catalog_items(
    p_procedures uuid[]
)
returns table (
    procedure_id uuid,
    "position" integer,
    procedure_name text,
    duration_minutes integer,
    price_cents integer
)
language plpgsql
security definer
set search_path = ''
as $$
declare
    v_count bigint;
    v_minutes bigint;
    v_cents bigint;
begin

    if public.is_agenda_admin() is distinct from true then
        raise exception 'Access denied'
            using errcode = '42501';
    end if;

    if p_procedures is null
       or coalesce(array_ndims(p_procedures), 0) <> 1
       or cardinality(p_procedures) not between 1 and 20
       or array_position(p_procedures, null::uuid) is not null
    then
        raise exception 'Invalid procedure selection'
            using errcode = '22023';
    end if;

    perform p.id
    from public.procedures p
    where p.id = any(p_procedures)
    order by p.id
    for share;

    select
        count(*),
        coalesce(sum(p.duration_minutes), 0),
        coalesce(sum(p.price_cents), 0)
    into v_count, v_minutes, v_cents
    from unnest(p_procedures) with ordinality as i(id, pos)
    join public.procedures p
        on p.id = i.id
    where p.active;

    if v_count <> cardinality(p_procedures) then
        raise exception 'Unavailable procedure'
            using errcode = '23514';
    end if;

    if v_minutes not between 5 and 720
       or v_cents not between 0 and 100000000
    then
        raise exception 'Appointment totals exceed limits'
            using errcode = '23514';
    end if;

    return query
    select
        p.id,
        i.pos::integer,
        p.name::text,
        p.duration_minutes,
        p.price_cents
    from unnest(p_procedures) with ordinality as i(id, pos)
    join public.procedures p
        on p.id = i.id
    where p.active
    order by i.pos;

end;
$$;

revoke all on function
    private.agenda_catalog_items(uuid[])
    from public, anon, authenticated;

commit;