begin;

create table private.agenda_correction_context (
    transaction_id bigint not null,
    backend_pid integer not null,
    entry_id uuid not null
        references public.calendar_entries(id)
        on delete restrict,
    operation_id uuid not null,
    authorized_user uuid not null,
    expected_revision bigint not null
        check (expected_revision >= 0),
    adjustment_confirmed boolean not null,
    expected_received_cents bigint not null
        check (expected_received_cents >= 0),
    expected_net_cents bigint not null
        check (expected_net_cents >= 0),
    primary key (
        transaction_id,
        backend_pid,
        entry_id
    ),
    unique (operation_id)
);

alter table private.agenda_correction_context
    enable row level security;

revoke all on private.agenda_correction_context
    from public, anon, authenticated;

create function private.agenda_has_correction_context(
    p_entry_id uuid,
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
            from private.agenda_correction_context c
            where c.transaction_id = txid_current()
              and c.backend_pid = pg_backend_pid()
              and c.entry_id = p_entry_id
              and c.authorized_user = auth.uid()
              and c.expected_revision = p_revision
        );
$$;

revoke all on function
    private.agenda_has_correction_context(uuid, bigint)
    from public, anon, authenticated;

commit;