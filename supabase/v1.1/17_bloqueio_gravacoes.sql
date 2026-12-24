begin;

create function private.agenda_guard_v11_entry()
returns trigger
language plpgsql
security definer
set search_path = ''
as $$
declare
    v_authorized boolean := false;
begin

    if tg_op = 'INSERT' then

        if new.items_version = 1
           and not private.agenda_has_write_context(
               new.id, 'create', null
           )
        then
            raise exception 'Use the appointment creation operation'
                using errcode = '42501';
        end if;

        return new;

    end if;

    if old.items_version = 1
       and new.items_version <> 1
    then
        raise exception 'Appointment downgrade denied'
            using errcode = '23514';
    end if;

    if old.items_version = 0
       and new.items_version = 0
    then
        return new;
    end if;

    v_authorized :=
        private.agenda_has_write_context(
            old.id, 'edit', old.revision
        )
        or
        private.agenda_has_write_context(
            old.id, 'correction', old.revision
        );

    if (
        new.id is distinct from old.id
        or new.kind is distinct from old.kind
        or new.client_id is distinct from old.client_id
        or new.procedure_id is distinct from old.procedure_id
        or new.title is distinct from old.title
        or new.starts_at is distinct from old.starts_at
        or new.ends_at is distinct from old.ends_at
        or new.amount_cents is distinct from old.amount_cents
        or new.notes is distinct from old.notes
        or new.items_version is distinct from old.items_version
        or new.created_at is distinct from old.created_at
    ) and not v_authorized
    then
        raise exception 'Use the authorized appointment operation'
            using errcode = '42501';
    end if;

    return new;

end;
$$;

revoke all on function
    private.agenda_guard_v11_entry()
    from public, anon, authenticated;

create trigger aa_agenda_guard_v11_entry
before insert or update
on public.calendar_entries
for each row
execute function private.agenda_guard_v11_entry();


create function private.agenda_guard_v11_items()
returns trigger
language plpgsql
security definer
set search_path = ''
as $$
declare
    v_entry_id uuid;
    v_entry public.calendar_entries%rowtype;
    v_authorized boolean := false;
begin

    if tg_op = 'UPDATE' then
        raise exception 'Direct item update denied'
            using errcode = '42501';
    end if;

    if tg_op = 'DELETE' then
        v_entry_id := old.entry_id;
    else
        v_entry_id := new.entry_id;
    end if;

    select *
    into v_entry
    from public.calendar_entries
    where id = v_entry_id
    for update;

    if not found then
        raise exception 'Appointment not found'
            using errcode = 'P0002';
    end if;

    if v_entry.kind <> 'appointment'
       or v_entry.items_version <> 1
    then
        raise exception 'Invalid appointment item'
            using errcode = '23514';
    end if;

    if tg_op = 'INSERT'
       and v_entry.revision = 0
    then

        v_authorized :=
            private.agenda_has_write_context(
                v_entry_id, 'create', null
            );

    end if;

    if v_entry.revision > 0 then

        v_authorized :=
            private.agenda_has_write_context(
                v_entry_id,
                'edit',
                v_entry.revision - 1
            )
            or
            private.agenda_has_write_context(
                v_entry_id,
                'correction',
                v_entry.revision - 1
            );

    end if;

    if not v_authorized then
        raise exception 'Unauthorized item modification'
            using errcode = '42501';
    end if;

    if tg_op = 'DELETE' then
        return old;
    end if;

    return new;

end;
$$;

revoke all on function
    private.agenda_guard_v11_items()
    from public, anon, authenticated;

create trigger aa_agenda_guard_v11_items
before insert or update or delete
on public.appointment_items
for each row
execute function private.agenda_guard_v11_items();

commit;