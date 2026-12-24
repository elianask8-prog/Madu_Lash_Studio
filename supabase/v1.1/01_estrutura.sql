begin;

-- Controle de revisoes dos atendimentos.
alter table public.calendar_entries
    add column revision bigint not null default 0,
    add constraint calendar_entries_revision_check
        check (revision >= 0);

-- Procedimentos vinculados ao atendimento.
create table public.appointment_items (
    id uuid primary key default gen_random_uuid(),

    entry_id uuid not null
        references public.calendar_entries(id)
        on delete restrict,

    procedure_id uuid
        references public.procedures(id)
        on delete restrict,

    position integer not null
        check (position between 1 and 20),

    procedure_name text not null
        check (length(btrim(procedure_name)) between 1 and 160),

    duration_minutes integer not null
        check (duration_minutes between 5 and 720),

    price_cents integer not null
        check (price_cents between 0 and 100000000),

    created_at timestamptz not null
        default clock_timestamp(),

    unique (entry_id, position)
);

-- Negacao de acesso por padrao.
alter table public.appointment_items
    enable row level security;

revoke all on public.appointment_items
    from public, anon, authenticated;

create policy appointment_items_admin_read
    on public.appointment_items
    for select
    to authenticated
    using (public.is_agenda_admin());

grant select on public.appointment_items
    to authenticated;

commit;