begin;

-- Incrementar a revisao em cada alteracao efetiva.

create function private.agenda_increment_revision()
returns trigger
language plpgsql
set search_path = ''
as $$
begin

    if tg_op = 'INSERT' then
        new.revision := 0;
        return new;
    end if;

    if new.revision is distinct from old.revision then
        raise exception 'Direct revision change forbidden'
            using errcode = '23514';
    end if;

    if new is distinct from old then
        new.revision := old.revision + 1;
    end if;

    return new;

end;
$$;

revoke all on function
    private.agenda_increment_revision()
    from public, anon, authenticated;

create trigger zz_agenda_increment_revision
before insert or update
on public.calendar_entries
for each row
execute function private.agenda_increment_revision();

-- Validar a revisao esperada sob bloqueio.

create function private.agenda_lock_revision(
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

    if not public.is_agenda_admin() then
        raise exception 'Access denied'
            using errcode = '42501';
    end if;

    if p_entry_id is null
       or p_expected_revision is null
       or p_expected_revision < 0 then

        raise exception 'Invalid revision request'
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

    if v_entry.revision <> p_expected_revision then
        raise exception 'Appointment changed. Reload required'
            using errcode = '40001';
    end if;

    return v_entry;

end;
$$;

revoke all on function
    private.agenda_lock_revision(uuid, bigint)
    from public, anon, authenticated;

commit;