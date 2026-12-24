begin;

create table public.appointment_corrections (
    id uuid primary key default gen_random_uuid(),

    operation_id uuid not null unique,

    entry_id uuid not null
        references public.calendar_entries(id)
        on delete restrict,

    revision_before bigint not null
        check (revision_before >= 0),

    revision_after bigint not null,

    corrected_by uuid not null,

    corrected_at timestamptz not null
        default clock_timestamp(),

    reason text not null
        check (length(btrim(reason)) between 1 and 1000),

    before_data jsonb not null
        check (jsonb_typeof(before_data) = 'object'),

    after_data jsonb not null
        check (jsonb_typeof(after_data) = 'object'),

    original_day date not null,

    corrected_day date not null,

    original_day_closed boolean not null,

    corrected_day_closed boolean not null,

    previous_net_cents bigint not null
        check (previous_net_cents >= 0),

    corrected_net_cents bigint not null
        check (corrected_net_cents >= 0),

    received_cents bigint not null
        check (received_cents >= 0),

    adjustment_confirmed boolean not null,

    check (revision_after = revision_before + 1),

    unique (entry_id, revision_after)
);

alter table public.appointment_corrections
    enable row level security;

revoke all on public.appointment_corrections
    from public, anon, authenticated;

create policy appointment_corrections_admin_read
    on public.appointment_corrections
    for select
    to authenticated
    using (public.is_agenda_admin());

grant select on public.appointment_corrections
    to authenticated;

-- Impedir alteracao ou exclusao do historico.

create function private.agenda_protect_corrections()
returns trigger
language plpgsql
set search_path = ''
as $$
begin
    raise exception 'Correction history is immutable'
        using errcode = '23514';
end;
$$;

revoke all on function private.agenda_protect_corrections()
    from public, anon, authenticated;

create trigger appointment_corrections_immutable
before update or delete
on public.appointment_corrections
for each row
execute function private.agenda_protect_corrections();

commit;