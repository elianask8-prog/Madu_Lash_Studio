begin;

create function public.agenda_change_status(
    p_id uuid,
    p_revision bigint,
    p_status text,
    p_reason text default null
)
returns public.calendar_entries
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

    if p_status is null
       or p_status not in (
           'confirmed',
           'in_service',
           'cancelled',
           'no_show'
       )
       or char_length(coalesce(p_reason,'')) > 1000
    then
        raise exception 'Invalid status request'
            using errcode = '22023';
    end if;

    v_entry := private.agenda_lock_revision(
        p_id,
        p_revision
    );

    if v_entry.kind <> 'appointment'
       or v_entry.status in (
           'completed',
           'cancelled',
           'no_show'
       )
    then
        raise exception 'Appointment status is protected'
            using errcode = '23514';
    end if;

    if p_status = 'cancelled'
       and nullif(btrim(p_reason),'') is null
    then
        raise exception 'Cancellation reason required'
            using errcode = '23514';
    end if;

    update public.calendar_entries
    set
        status = p_status,
        cancellation_reason = case
            when p_status = 'cancelled'
            then nullif(btrim(p_reason),'')
            else null
        end
    where id = p_id
    returning * into v_entry;

    return v_entry;

end;
$$;


create function public.agenda_block(
    p_id uuid,
    p_revision bigint,
    p_start timestamptz,
    p_end timestamptz,
    p_title text,
    p_remove boolean default false
)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
    v_entry public.calendar_entries%rowtype;
    v_day date;
    v_old_day date;
    v_new_day date;
begin

    if public.is_agenda_admin() is distinct from true then
        raise exception 'Access denied'
            using errcode = '42501';
    end if;

    if p_id is null
       or p_remove is null
       or (p_revision is not null and p_revision < 0)
    then
        raise exception 'Invalid block request'
            using errcode = '22023';
    end if;

    if p_remove and p_revision is null then
        raise exception 'Revision required'
            using errcode = '22023';
    end if;

    if p_revision is not null then

        v_entry := private.agenda_lock_revision(
            p_id,
            p_revision
        );

        if v_entry.kind <> 'block' then
            raise exception 'Only blocks can be managed here'
                using errcode = '23514';
        end if;

        v_old_day := (
            v_entry.starts_at
            at time zone 'America/Sao_Paulo'
        )::date;

    end if;

    if not p_remove then

        if p_start is null
           or p_end is null
           or not isfinite(p_start)
           or not isfinite(p_end)
           or p_end-p_start < interval '5 minutes'
           or p_end-p_start > interval '2160 hours'
           or char_length(
               coalesce(btrim(p_title),'')
           ) not between 1 and 160
        then
            raise exception 'Invalid block details'
                using errcode = '22023';
        end if;

        v_new_day := (
            p_start at time zone 'America/Sao_Paulo'
        )::date;

    end if;

    for v_day in
        select distinct d
        from unnest(
            array[v_old_day,v_new_day]
        ) as days(d)
        where d is not null
        order by d
    loop

        perform pg_advisory_xact_lock(
            hashtextextended(
                'agenda-close-' || v_day::text,
                0
            )
        );

    end loop;

    if p_remove then

        delete from public.calendar_entries
        where id=p_id and kind='block';

        return jsonb_build_object(
            'entry_id',p_id,
            'removed',true
        );

    elsif p_revision is null then

        insert into public.calendar_entries(
            id,
            kind,
            title,
            starts_at,
            ends_at
        )
        values(
            p_id,
            'block',
            btrim(p_title),
            p_start,
            p_end
        )
        returning * into v_entry;

    else

        update public.calendar_entries
        set
            title=btrim(p_title),
            starts_at=p_start,
            ends_at=p_end
        where id=p_id and kind='block'
        returning * into v_entry;

    end if;

    return jsonb_build_object(
        'entry_id',v_entry.id,
        'revision',v_entry.revision,
        'kind',v_entry.kind,
        'title',v_entry.title,
        'starts_at',v_entry.starts_at,
        'ends_at',v_entry.ends_at,
        'removed',false
    );

end;
$$;


revoke all on function
    public.agenda_change_status(uuid,bigint,text,text)
    from public,anon,authenticated;

grant execute on function
    public.agenda_change_status(uuid,bigint,text,text)
    to authenticated;


revoke all on function
    public.agenda_block(
        uuid,bigint,timestamptz,timestamptz,text,boolean
    )
    from public,anon,authenticated;

grant execute on function
    public.agenda_block(
        uuid,bigint,timestamptz,timestamptz,text,boolean
    )
    to authenticated;


revoke insert,update,delete,truncate
    on public.calendar_entries
    from public,anon,authenticated;


commit;