begin;

create or replace function public.agenda_remove_client(
    p_client_id uuid,
    p_confirm boolean
)
returns text
language plpgsql
security definer
set search_path = ''
as $$
declare
    v_client public.clients%rowtype;
begin

    if public.is_agenda_admin() is distinct from true then
        raise exception 'Access denied'
            using errcode = '42501';
    end if;

    if p_confirm is distinct from true
       or p_client_id is null
    then
        raise exception 'Confirmation required'
            using errcode = '22023';
    end if;

    select *
    into v_client
    from public.clients
    where id = p_client_id
    for update;

    if not found then
        raise exception 'Client not found'
            using errcode = 'P0002';
    end if;

    if exists (
        select 1
        from public.calendar_entries
        where client_id = p_client_id
    ) or exists (
        select 1
        from public.appointment_corrections c
        where jsonb_path_exists(
            c.before_data,
            '$.**.client_id ? (@ == $client)',
            jsonb_build_object(
                'client', p_client_id::text
            )
        )
        or jsonb_path_exists(
            c.after_data,
            '$.**.client_id ? (@ == $client)',
            jsonb_build_object(
                'client', p_client_id::text
            )
        )
    ) then

        update public.clients
        set active = false
        where id = p_client_id;

        return 'archived';

    end if;

    begin

        delete from public.clients
        where id = p_client_id;

        return 'deleted';

    exception when foreign_key_violation then

        update public.clients
        set active = false
        where id = p_client_id;

        return 'archived';

    end;

end;
$$;

revoke delete on public.clients
    from public, anon, authenticated;

revoke all on function
    public.agenda_remove_client(uuid,boolean)
    from public, anon, authenticated;

grant execute on function
    public.agenda_remove_client(uuid,boolean)
    to authenticated;


create function public.agenda_create_client_appointments(
    p_client_id uuid,
    p_name text,
    p_phone text,
    p_client_notes text,
    p_appointments jsonb
)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
    v_result jsonb;
begin

    if public.is_agenda_admin() is distinct from true then
        raise exception 'Access denied'
            using errcode = '42501';
    end if;

    if p_client_id is null
       or p_name is null
       or char_length(btrim(p_name)) not between 1 and 120
       or p_phone is null
       or char_length(btrim(p_phone)) not between 7 and 24
       or char_length(coalesce(p_client_notes,'')) > 2000
    then
        raise exception 'Invalid client information'
            using errcode = '22023';
    end if;

    if jsonb_typeof(p_appointments)
        is distinct from 'array'
    then
        raise exception 'Invalid appointment list'
            using errcode = '22023';
    end if;

    if jsonb_array_length(p_appointments)
        not between 1 and 20
    then
        raise exception 'Invalid appointment count'
            using errcode = '22023';
    end if;

    insert into public.clients (
        id,
        name,
        phone,
        notes,
        active
    )
    values (
        p_client_id,
        btrim(p_name),
        btrim(p_phone),
        nullif(btrim(p_client_notes),''),
        true
    );

    v_result := public.agenda_create_appointments(
        p_client_id,
        p_appointments
    );

    return jsonb_build_object(
        'client_id', p_client_id,
        'client_created', true,
        'result', v_result
    );

end;
$$;

revoke all on function
    public.agenda_create_client_appointments(
        uuid,text,text,text,jsonb
    )
    from public, anon, authenticated;

grant execute on function
    public.agenda_create_client_appointments(
        uuid,text,text,text,jsonb
    )
    to authenticated;


create or replace function private.agenda_lock_revision(
    p_entry_id uuid,
    p_expected_revision bigint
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

    if p_entry_id is null
       or p_expected_revision is null
       or p_expected_revision < 0
    then
        raise exception 'Invalid revision information'
            using errcode = '22023';
    end if;

    select *
    into v_entry
    from public.calendar_entries
    where id = p_entry_id
    for update;

    if not found then
        raise exception 'Appointment not found'
            using errcode = 'P0002';
    end if;

    if v_entry.revision is distinct from p_expected_revision then
        raise exception 'Appointment changed by another operation'
            using errcode = '40001';
    end if;

    return v_entry;

end;
$$;

revoke all on function
    private.agenda_lock_revision(uuid,bigint)
    from public, anon, authenticated;

commit;