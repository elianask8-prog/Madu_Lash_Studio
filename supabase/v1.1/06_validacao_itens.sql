begin;

create function private.agenda_validate_items(
    p_entry_id uuid
)
returns void
language plpgsql
security definer
set search_path = ''
as $$
declare
    v_entry public.calendar_entries%rowtype;
    v_count bigint;
    v_price bigint;
    v_duration bigint;
    v_first integer;
    v_last integer;
begin

    select *
    into v_entry
    from public.calendar_entries
    where id = p_entry_id
    for update;

    if not found then
        raise exception 'Appointment not found'
            using errcode = 'P0002';
    end if;

    select
        count(*),
        coalesce(sum(price_cents), 0),
        coalesce(sum(duration_minutes), 0),
        min(position),
        max(position)
    into
        v_count,
        v_price,
        v_duration,
        v_first,
        v_last
    from public.appointment_items
    where entry_id = p_entry_id;

    -- Preservar registros antigos sem itens detalhados.

    if v_count = 0 then
        return;
    end if;

    if v_entry.kind <> 'appointment' then
        raise exception 'Invalid appointment type'
            using errcode = '23514';
    end if;

    if v_count > 20 then
        raise exception 'Too many procedures'
            using errcode = '23514';
    end if;

    if v_first <> 1 or v_last <> v_count then
        raise exception 'Invalid procedure sequence'
            using errcode = '23514';
    end if;

    if v_price > 100000000 then
        raise exception 'Invalid total price'
            using errcode = '23514';
    end if;

    if v_duration < 5 or v_duration > 720 then
        raise exception 'Invalid total duration'
            using errcode = '23514';
    end if;

    if v_price <> v_entry.amount_cents then
        raise exception 'Inconsistent appointment price'
            using errcode = '23514';
    end if;

    if v_entry.ends_at - v_entry.starts_at
       <> v_duration * interval '1 minute' then

        raise exception 'Inconsistent appointment duration'
            using errcode = '23514';

    end if;

end;
$$;

revoke all on function
    private.agenda_validate_items(uuid)
    from public, anon, authenticated;

commit;