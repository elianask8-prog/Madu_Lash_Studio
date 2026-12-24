begin;

create table private.agenda_write_context (
    transaction_id bigint not null,
    backend_pid integer not null,
    entry_id uuid not null,
    authorized_user uuid not null,
    operation text not null
        check (
            operation in (
                'create',
                'edit',
                'correction'
            )
        ),
    expected_revision bigint
        check (expected_revision >= 0),
    primary key (
        transaction_id,
        backend_pid,
        entry_id
    ),
    check (
        (operation = 'create'
            and expected_revision is null)
        or
        (operation in ('edit', 'correction')
            and expected_revision is not null)
    )
);

alter table private.agenda_write_context
    enable row level security;

revoke all on private.agenda_write_context
    from public, anon, authenticated;

create function private.agenda_has_write_context(
    p_entry_id uuid,
    p_operation text,
    p_revision bigint
)
returns boolean
language sql
security definer
set search_path = ''
as $$
    select
        public.is_agenda_admin() is true
        and exists (
            select 1
            from private.agenda_write_context c
            where c.transaction_id = txid_current()
              and c.backend_pid = pg_backend_pid()
              and c.entry_id = p_entry_id
              and c.authorized_user = auth.uid()
              and c.operation = p_operation
              and c.expected_revision
                  is not distinct from p_revision
        );
$$;

revoke all on function
    private.agenda_has_write_context(
        uuid, text, bigint
    )
    from public, anon, authenticated;

create or replace function
    private.agenda_increment_revision()
returns trigger
language plpgsql
security definer
set search_path = ''
as $$
begin

    if tg_op = 'INSERT' then
        new.revision := 0;
        return new;
    end if;

    if new.revision is distinct from old.revision then

        raise exception 'Direct revision change denied'
            using errcode = '23514';

    end if;

    if private.agenda_has_write_context(
        old.id,
        'edit',
        old.revision
    ) or private.agenda_has_write_context(
        old.id,
        'correction',
        old.revision
    ) then

        new.revision := old.revision + 1;

    elsif new is distinct from old then

        new.revision := old.revision + 1;

    end if;

    return new;

end;
$$;

revoke all on function
    private.agenda_increment_revision()
    from public, anon, authenticated;

commit;