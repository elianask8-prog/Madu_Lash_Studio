begin;

-- Identificar atendimentos com procedimentos detalhados.

alter table public.calendar_entries
    add column items_version smallint not null default 0,
    add constraint calendar_entries_items_version_check
        check (items_version in (0, 1)),
    add constraint calendar_entries_items_kind_check
        check (
            items_version = 0
            or kind = 'appointment'
        );

-- Conferir a integridade ao final da transacao.

create function private.agenda_check_items_integrity(
    p_entry_id uuid
)
returns void
language plpgsql
security definer
set search_path = ''
as $$
declare
    v_version smallint;
    v_count bigint;
begin

    select items_version
    into v_version
    from public.calendar_entries
    where id = p_entry_id
    for update;

    if not found then
        return;
    end if;

    select count(*)
    into v_count
    from public.appointment_items
    where entry_id = p_entry_id;

    if v_version = 1 and v_count = 0 then
        raise exception 'Detailed appointment requires items'
            using errcode = '23514';
    end if;

    if v_version = 0 and v_count > 0 then
        raise exception 'Invalid appointment items version'
            using errcode = '23514';
    end if;

    if v_count > 0 then
        perform private.agenda_validate_items(p_entry_id);
    end if;

end;
$$;

create function private.agenda_check_entry_items_trigger()
returns trigger
language plpgsql
security definer
set search_path = ''
as $$
begin

    perform private.agenda_check_items_integrity(new.id);

    return null;

end;
$$;

create function private.agenda_check_item_trigger()
returns trigger
language plpgsql
security definer
set search_path = ''
as $$
begin

    if tg_op in ('UPDATE', 'DELETE') then
        perform private.agenda_check_items_integrity(old.entry_id);
    end if;

    if tg_op in ('INSERT', 'UPDATE') then
        perform private.agenda_check_items_integrity(new.entry_id);
    end if;

    return null;

end;
$$;

revoke all on function
    private.agenda_check_items_integrity(uuid)
    from public, anon, authenticated;

revoke all on function
    private.agenda_check_entry_items_trigger()
    from public, anon, authenticated;

revoke all on function
    private.agenda_check_item_trigger()
    from public, anon, authenticated;

create constraint trigger agenda_entry_items_integrity
after insert or update
on public.calendar_entries
deferrable initially deferred
for each row
execute function private.agenda_check_entry_items_trigger();

create constraint trigger agenda_item_integrity
after insert or update or delete
on public.appointment_items
deferrable initially deferred
for each row
execute function private.agenda_check_item_trigger();

commit;