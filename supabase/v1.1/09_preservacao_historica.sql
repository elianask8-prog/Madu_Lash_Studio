begin;

create function private.agenda_historical_items(
    p_entry_id uuid,
    p_expected_revision bigint
)
returns table (
    item_id uuid,
    procedure_id uuid,
    "position" integer,
    procedure_name text,
    duration_minutes integer,
    price_cents integer,
    legacy boolean
)
language plpgsql
security definer
set search_path = ''
as $$
declare
    v_entry public.calendar_entries%rowtype;
begin

    if public.is_agenda_admin() is distinct from true then
        raise exception 'Access denied'
            using errcode = '42501';
    end if;

    if p_entry_id is null
       or p_expected_revision is null
       or p_expected_revision < 0
    then
        raise exception 'Invalid appointment revision'
            using errcode = '22023';
    end if;

    select e.*
    into v_entry
    from public.calendar_entries e
    where e.id = p_entry_id
      and e.kind = 'appointment'
    for update;

    if not found then
        raise exception 'Appointment not found'
            using errcode = 'P0002';
    end if;

    if v_entry.revision <> p_expected_revision then
        raise exception 'Appointment changed; reload required'
            using errcode = '40001';
    end if;

    perform private.agenda_check_items_integrity(
        p_entry_id
    );

    if v_entry.items_version = 0 then

        if extract(epoch from
            (v_entry.ends_at - v_entry.starts_at)
        ) % 60 <> 0 then
            raise exception 'Legacy duration requires manual review'
                using errcode = '23514';
        end if;

    end if;

    return query
    select
        i.item_id,
        i.procedure_id,
        i.position,
        i.procedure_name,
        i.duration_minutes,
        i.price_cents,
        i.legacy
    from public.agenda_get_appointment_items(
        p_entry_id
    ) i
    order by i.position;

end;
$$;

revoke all on function
    private.agenda_historical_items(uuid, bigint)
    from public, anon, authenticated;

commit;