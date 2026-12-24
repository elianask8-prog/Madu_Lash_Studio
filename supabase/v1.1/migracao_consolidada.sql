-- MADU LASH STUDIO V1.1
-- RASCUNHO LOCAL - NAO EXECUTAR EM PRODUCAO
begin;

-- Componente: 01_estrutura.sql
-- SHA256: b1c622872bef67accb076b5bffb85a13896c91b178d92d4aaeea9dae926afde7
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

-- Componente: 02_auditoria.sql
-- SHA256: e02757456e9282131b516bf26877d7f575eb19c89a3d5a9dcab8cada9fa5bf4b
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

-- Componente: 03_clientes.sql
-- SHA256: 7c5124bd2b413acb94f37c2c6a99f7c90b7b162b9586b8abdfb20b23d990d20f
-- Impedir exclusao direta pela API.

revoke delete on public.clients
    from public, anon, authenticated;

-- Operacao administrativa controlada.

create function public.agenda_remove_client(
    p_client_id uuid,
    p_confirm boolean
)
returns text
language plpgsql
security definer
set search_path = ''
as $$
begin

    if not public.is_agenda_admin() then
        raise exception 'Access denied'
            using errcode = '42501';
    end if;

    if p_confirm is distinct from true then
        raise exception 'Confirmation required'
            using errcode = '23514';
    end if;

    if p_client_id is null then
        raise exception 'Invalid client'
            using errcode = '22023';
    end if;

    -- Bloquear o cadastro durante a verificacao.

    perform 1
    from public.clients
    where id = p_client_id
    for update;

    if not found then
        raise exception 'Client not found'
            using errcode = 'P0002';
    end if;

    -- Preservar clientes com historico.

    if exists (
        select 1
        from public.calendar_entries
        where client_id = p_client_id
    ) then

        update public.clients
        set active = false
        where id = p_client_id;

        return 'archived';

    end if;

    -- Excluir somente clientes sem vinculos.

    begin

        delete from public.clients
        where id = p_client_id;

        return 'deleted';

    exception
        when foreign_key_violation then

            update public.clients
            set active = false
            where id = p_client_id;

            return 'archived';

    end;

end;
$$;

revoke all on function
    public.agenda_remove_client(uuid, boolean)
    from public, anon, authenticated;

grant execute on function
    public.agenda_remove_client(uuid, boolean)
    to authenticated;

-- Componente: 04_revisoes.sql
-- SHA256: b231e716250cd93f5617381de3b6fb0f43fc7ee0a2cae9d9ab1bf89bcf27071a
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

-- Componente: 05_compatibilidade.sql
-- SHA256: d958d80ea257ad42c3f7faf92bdc8184176f608b604aab0eb9a2d20a129ea275
create function public.agenda_get_appointment_items(
    p_entry_id uuid
)
returns table (
    item_id uuid,
    procedure_id uuid,
    "position" integer,
    procedure_name text,
    duration_minutes integer,
    price_cents integer,
    legacy boolean
)
language plpgsql
stable
security invoker
set search_path = ''
as $$
begin

    if public.is_agenda_admin() is distinct from true then
        raise exception 'Access denied'
            using errcode = '42501';
    end if;

    return query

    select
        i.id,
        i.procedure_id,
        i.position,
        i.procedure_name,
        i.duration_minutes,
        i.price_cents,
        false
    from public.appointment_items i
    join public.calendar_entries e
        on e.id = i.entry_id
    where i.entry_id = p_entry_id
      and e.kind = 'appointment'

    union all

    select
        null::uuid,
        e.procedure_id,
        1::integer,
        e.title::text,
        (
            extract(epoch from
                (e.ends_at - e.starts_at)
            ) / 60
        )::integer,
        e.amount_cents,
        true
    from public.calendar_entries e
    where e.id = p_entry_id
      and e.kind = 'appointment'
      and not exists (
          select 1
          from public.appointment_items i
          where i.entry_id = e.id
      )

    order by 3;

end;
$$;

revoke all on function
    public.agenda_get_appointment_items(uuid)
    from public, anon, authenticated;

grant execute on function
    public.agenda_get_appointment_items(uuid)
    to authenticated;

-- Componente: 06_validacao_itens.sql
-- SHA256: cff084ab7fc751caa29f43c4cdaa92fae27671142882b2cf4d4532d86c6d8570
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

-- Componente: 07_integridade_itens.sql
-- SHA256: a9bff8bd40b6009f51c53e397451cd38c6a06e21a730b2ec8e259f1e054feba9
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

-- Componente: 08_calculo_procedimentos.sql
-- SHA256: d9b573e5763f05e0960ff2cf94948cdc3273c85775c874edcfcb44e2bb3dc848
create function private.agenda_catalog_items(
    p_procedures uuid[]
)
returns table (
    procedure_id uuid,
    "position" integer,
    procedure_name text,
    duration_minutes integer,
    price_cents integer
)
language plpgsql
security definer
set search_path = ''
as $$
declare
    v_count bigint;
    v_minutes bigint;
    v_cents bigint;
begin

    if public.is_agenda_admin() is distinct from true then
        raise exception 'Access denied'
            using errcode = '42501';
    end if;

    if p_procedures is null
       or coalesce(array_ndims(p_procedures), 0) <> 1
       or cardinality(p_procedures) not between 1 and 20
       or array_position(p_procedures, null::uuid) is not null
    then
        raise exception 'Invalid procedure selection'
            using errcode = '22023';
    end if;

    perform p.id
    from public.procedures p
    where p.id = any(p_procedures)
    order by p.id
    for share;

    select
        count(*),
        coalesce(sum(p.duration_minutes), 0),
        coalesce(sum(p.price_cents), 0)
    into v_count, v_minutes, v_cents
    from unnest(p_procedures) with ordinality as i(id, pos)
    join public.procedures p
        on p.id = i.id
    where p.active;

    if v_count <> cardinality(p_procedures) then
        raise exception 'Unavailable procedure'
            using errcode = '23514';
    end if;

    if v_minutes not between 5 and 720
       or v_cents not between 0 and 100000000
    then
        raise exception 'Appointment totals exceed limits'
            using errcode = '23514';
    end if;

    return query
    select
        p.id,
        i.pos::integer,
        p.name::text,
        p.duration_minutes,
        p.price_cents
    from unnest(p_procedures) with ordinality as i(id, pos)
    join public.procedures p
        on p.id = i.id
    where p.active
    order by i.pos;

end;
$$;

revoke all on function
    private.agenda_catalog_items(uuid[])
    from public, anon, authenticated;

-- Componente: 09_preservacao_historica.sql
-- SHA256: 2429b915e7abce7ad442a5d1f54ac2642e7f657fb534faf692673c5e4d8a9b5a
create function private.agenda_historical_items(
    p_entry_id uuid,
    p_expected_revision bigint
)
returns table (
    item_id uuid,
    procedure_id uuid,
    "position" integer,
    procedure_name text,
    duration_minutes integer,
    price_cents integer,
    legacy boolean
)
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
        raise exception 'Invalid appointment revision'
            using errcode = '22023';
    end if;

    select e.*
    into v_entry
    from public.calendar_entries e
    where e.id = p_entry_id
      and e.kind = 'appointment'
    for update;

    if not found then
        raise exception 'Appointment not found'
            using errcode = 'P0002';
    end if;

    if v_entry.revision <> p_expected_revision then
        raise exception 'Appointment changed; reload required'
            using errcode = '40001';
    end if;

    perform private.agenda_check_items_integrity(
        p_entry_id
    );

    if v_entry.items_version = 0 then

        if extract(epoch from
            (v_entry.ends_at - v_entry.starts_at)
        ) % 60 <> 0 then
            raise exception 'Legacy duration requires manual review'
                using errcode = '23514';
        end if;

    end if;

    return query
    select
        i.item_id,
        i.procedure_id,
        i.position,
        i.procedure_name,
        i.duration_minutes,
        i.price_cents,
        i.legacy
    from public.agenda_get_appointment_items(
        p_entry_id
    ) i
    order by i.position;

end;
$$;

revoke all on function
    private.agenda_historical_items(uuid, bigint)
    from public, anon, authenticated;

-- Componente: 10_composicao_itens.sql
-- SHA256: d50129763d7afb9777d7529cb0f785e97096e78b7303b62cb05bed028ad5bd11
create function private.agenda_prepare_items(
    p_entry_id uuid,
    p_expected_revision bigint,
    p_selection jsonb
)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
    v_historical jsonb := '[]'::jsonb;
    v_result jsonb := '[]'::jsonb;
    v_used integer[] := array[]::integer[];
    v_selection jsonb;
    v_item jsonb;
    v_source text;
    v_position integer;
    v_procedure uuid;
    v_new_ids uuid[];
    v_minutes bigint := 0;
    v_cents bigint := 0;
    v_index integer := 0;
begin

    if public.is_agenda_admin() is distinct from true then
        raise exception 'Access denied'
            using errcode = '42501';
    end if;

    if jsonb_typeof(p_selection) is distinct from 'array' then
        raise exception 'Invalid item selection'
            using errcode = '22023';
    end if;

    if jsonb_array_length(p_selection) not between 1 and 20 then
        raise exception 'Invalid number of items'
            using errcode = '22023';
    end if;

    if p_entry_id is not null then

        select coalesce(
            jsonb_agg(to_jsonb(h) order by h.position),
            '[]'::jsonb
        )
        into v_historical
        from private.agenda_historical_items(
            p_entry_id,
            p_expected_revision
        ) h;

    elsif p_expected_revision is not null then

        raise exception 'Unexpected revision'
            using errcode = '22023';

    end if;

    for v_selection in
        select value
        from jsonb_array_elements(p_selection)
    loop

        if jsonb_typeof(v_selection) <> 'object' then
            raise exception 'Invalid item'
                using errcode = '22023';
        end if;

        v_source := v_selection ->> 'source';

        if v_source = 'historical' then

            if (v_selection - 'source' - 'position')
                <> '{}'::jsonb
               or jsonb_typeof(v_selection -> 'position')
                   is distinct from 'number'
               or coalesce(v_selection ->> 'position', '')
                   !~ '^([1-9]|1[0-9]|20)$'
            then
                raise exception 'Invalid historical reference'
                    using errcode = '22023';
            end if;

        elsif v_source = 'catalog' then

            if (v_selection - 'source' - 'procedure_id')
                <> '{}'::jsonb
               or jsonb_typeof(v_selection -> 'procedure_id')
                   is distinct from 'string'
            then
                raise exception 'Invalid catalog reference'
                    using errcode = '22023';
            end if;

            v_procedure :=
                (v_selection ->> 'procedure_id')::uuid;

        else

            raise exception 'Invalid item source'
                using errcode = '22023';

        end if;

    end loop;

    select array_agg(distinct
        (j.value ->> 'procedure_id')::uuid
    )
    into v_new_ids
    from jsonb_array_elements(p_selection) j
    where j.value ->> 'source' = 'catalog';

    perform p.id
    from public.procedures p
    where p.id = any(v_new_ids)
    order by p.id
    for share;

    for v_selection in
        select value
        from jsonb_array_elements(p_selection)
    loop

        v_index := v_index + 1;
        v_source := v_selection ->> 'source';
        v_item := null;

        if v_source = 'historical' then

            v_position :=
                (v_selection ->> 'position')::integer;

            if v_position = any(v_used) then
                raise exception 'Historical item duplicated'
                    using errcode = '23514';
            end if;

            select h.value
            into v_item
            from jsonb_array_elements(v_historical) h
            where (h.value ->> 'position')::integer
                = v_position;

            if not found then
                raise exception 'Historical item not found'
                    using errcode = '23514';
            end if;

            v_used := array_append(v_used, v_position);

        else

            v_procedure :=
                (v_selection ->> 'procedure_id')::uuid;

            select jsonb_build_object(
                'item_id', null,
                'procedure_id', c.procedure_id,
                'procedure_name', c.procedure_name,
                'duration_minutes', c.duration_minutes,
                'price_cents', c.price_cents,
                'legacy', false
            )
            into strict v_item
            from private.agenda_catalog_items(
                array[v_procedure]
            ) c;

        end if;

        v_item := v_item || jsonb_build_object(
            'position', v_index
        );

        v_minutes := v_minutes +
            (v_item ->> 'duration_minutes')::integer;

        v_cents := v_cents +
            (v_item ->> 'price_cents')::integer;

        v_result := v_result ||
            jsonb_build_array(v_item);

    end loop;

    if v_minutes not between 5 and 720
       or v_cents not between 0 and 100000000
    then
        raise exception 'Appointment totals exceed limits'
            using errcode = '23514';
    end if;

    return jsonb_build_object(
        'items', v_result,
        'duration_minutes', v_minutes,
        'amount_cents', v_cents
    );

end;
$$;

revoke all on function
    private.agenda_prepare_items(uuid, bigint, jsonb)
    from public, anon, authenticated;

-- Componente: 11_contexto_correcao.sql
-- SHA256: e6bfee3e66839ec5c76684b3795c1b3280d7c7e6a492267b99c7d6f0137c6180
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

-- Componente: 12_criar_agendamento.sql
-- SHA256: 8ad2303670584ac83fd27332c69ba796fe6db77b9f6b8232e06e3f75cd464008
create function public.agenda_create_appointment(
    p_entry_id uuid,
    p_client_id uuid,
    p_starts_at timestamptz,
    p_selection jsonb,
    p_expected_amount_cents integer,
    p_expected_duration_minutes integer,
    p_notes text default null
)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
    v_prepared jsonb;
    v_item jsonb;
    v_amount integer;
    v_duration integer;
    v_title text;
    v_procedure uuid;
    v_day date;
    v_entry public.calendar_entries%rowtype;
begin

    if public.is_agenda_admin() is distinct from true then
        raise exception 'Access denied'
            using errcode = '42501';
    end if;

    if p_entry_id is null
       or p_client_id is null
       or p_starts_at is null
       or not isfinite(p_starts_at)
       or p_expected_amount_cents is null
       or p_expected_duration_minutes is null
       or char_length(coalesce(p_notes, '')) > 3000
    then
        raise exception 'Invalid appointment request'
            using errcode = '22023';
    end if;

    v_day := (
        p_starts_at at time zone 'America/Sao_Paulo'
    )::date;

    perform pg_advisory_xact_lock(
        hashtextextended(
            'agenda-close-' || v_day::text,
            0
        )
    );

    if exists (
        select 1
        from public.daily_closings
        where closing_date = v_day
    ) then
        raise exception 'Closed day cannot receive appointments'
            using errcode = '23514';
    end if;

    perform c.id
    from public.clients c
    where c.id = p_client_id
      and c.active
    for share;

    if not found then
        raise exception 'Client unavailable'
            using errcode = '23514';
    end if;

    v_prepared := private.agenda_prepare_items(
        null,
        null,
        p_selection
    );

    v_amount :=
        (v_prepared ->> 'amount_cents')::integer;

    v_duration :=
        (v_prepared ->> 'duration_minutes')::integer;

    if v_amount is distinct from p_expected_amount_cents
       or v_duration is distinct from
           p_expected_duration_minutes
    then
        raise exception 'Catalog changed; review appointment'
            using errcode = '40001';
    end if;

    select left(
        string_agg(
            j.value ->> 'procedure_name',
            ' + '
            order by j.ordinality
        ),
        160
    )
    into v_title
    from jsonb_array_elements(
        v_prepared -> 'items'
    ) with ordinality as j(value, ordinality);

    v_procedure := (
        v_prepared -> 'items' -> 0 ->> 'procedure_id'
    )::uuid;

    insert into public.calendar_entries (
        id,
        kind,
        client_id,
        procedure_id,
        title,
        starts_at,
        ends_at,
        status,
        notes,
        amount_cents,
        paid,
        items_version
    )
    values (
        p_entry_id,
        'appointment',
        p_client_id,
        v_procedure,
        v_title,
        p_starts_at,
        p_starts_at + make_interval(mins => v_duration),
        'scheduled',
        nullif(trim(p_notes), ''),
        v_amount,
        false,
        1
    )
    returning * into v_entry;

    for v_item in
        select value
        from jsonb_array_elements(
            v_prepared -> 'items'
        )
    loop

        insert into public.appointment_items (
            entry_id,
            procedure_id,
            position,
            procedure_name,
            duration_minutes,
            price_cents
        )
        values (
            v_entry.id,
            (v_item ->> 'procedure_id')::uuid,
            (v_item ->> 'position')::integer,
            v_item ->> 'procedure_name',
            (v_item ->> 'duration_minutes')::integer,
            (v_item ->> 'price_cents')::integer
        );

    end loop;

    perform private.agenda_check_items_integrity(
        v_entry.id
    );

    return jsonb_build_object(
        'entry_id', v_entry.id,
        'revision', v_entry.revision,
        'amount_cents', v_amount,
        'duration_minutes', v_duration,
        'starts_at', v_entry.starts_at,
        'ends_at', v_entry.ends_at,
        'items', v_prepared -> 'items'
    );

end;
$$;

revoke all on function
    public.agenda_create_appointment(
        uuid, uuid, timestamptz, jsonb,
        integer, integer, text
    )
    from public, anon, authenticated;

grant execute on function
    public.agenda_create_appointment(
        uuid, uuid, timestamptz, jsonb,
        integer, integer, text
    )
    to authenticated;

-- Componente: 13_multiplos_agendamentos.sql
-- SHA256: 04e9c222d204b2afd303ad3ee4ff2f8301b8cc312c8510289c09f1bda5fcfacf
create function public.agenda_create_appointments(
    p_client_id uuid,
    p_appointments jsonb
)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
    v_item jsonb;
    v_result jsonb := '[]'::jsonb;
    v_created jsonb;
    v_ids uuid[] := array[]::uuid[];
    v_id uuid;
    v_day date;
    v_start timestamptz;
begin

    if public.is_agenda_admin() is distinct from true then
        raise exception 'Access denied'
            using errcode = '42501';
    end if;

    if p_client_id is null
       or jsonb_typeof(p_appointments)
           is distinct from 'array'
    then
        raise exception 'Invalid appointment batch'
            using errcode = '22023';
    end if;

    if jsonb_array_length(p_appointments)
        not between 1 and 20
    then
        raise exception 'Invalid batch size'
            using errcode = '22023';
    end if;

    for v_item in
        select value
        from jsonb_array_elements(p_appointments)
    loop

        if jsonb_typeof(v_item)
            is distinct from 'object'
        then
            raise exception 'Invalid appointment'
                using errcode = '22023';
        end if;

        if (
            v_item
            - 'entry_id'
            - 'starts_at'
            - 'selection'
            - 'amount_cents'
            - 'duration_minutes'
            - 'notes'
        ) <> '{}'::jsonb
        then
            raise exception 'Unexpected appointment fields'
                using errcode = '22023';
        end if;

        if jsonb_typeof(v_item -> 'entry_id')
                is distinct from 'string'
           or jsonb_typeof(v_item -> 'starts_at')
                is distinct from 'string'
           or jsonb_typeof(v_item -> 'selection')
                is distinct from 'array'
           or jsonb_typeof(v_item -> 'amount_cents')
                is distinct from 'number'
           or jsonb_typeof(v_item -> 'duration_minutes')
                is distinct from 'number'
           or (
                v_item ? 'notes'
                and jsonb_typeof(v_item -> 'notes')
                    not in ('string', 'null')
           )
        then
            raise exception 'Invalid appointment fields'
                using errcode = '22023';
        end if;

        if coalesce(v_item ->> 'amount_cents', '')
                !~ '^[0-9]{1,9}$'
           or coalesce(v_item ->> 'duration_minutes', '')
                !~ '^[0-9]{1,3}$'
        then
            raise exception 'Invalid appointment totals'
                using errcode = '22023';
        end if;

        if (v_item ->> 'starts_at')
            !~ '(Z|[+-][0-9]{2}:[0-9]{2})$'
        then
            raise exception 'Explicit timezone required'
                using errcode = '22023';
        end if;

        v_id := (v_item ->> 'entry_id')::uuid;
        v_start := (v_item ->> 'starts_at')::timestamptz;

        if not isfinite(v_start) then
            raise exception 'Invalid appointment date'
                using errcode = '22023';
        end if;

        if v_id = any(v_ids) then
            raise exception 'Duplicate appointment identifier'
                using errcode = '23514';
        end if;

        v_ids := array_append(v_ids, v_id);

    end loop;

    for v_day in

        select distinct (
            (j.value ->> 'starts_at')::timestamptz
            at time zone 'America/Sao_Paulo'
        )::date

        from jsonb_array_elements(p_appointments) j

        order by 1

    loop

        perform pg_advisory_xact_lock(
            hashtextextended(
                'agenda-close-' || v_day::text,
                0
            )
        );

        if exists (
            select 1
            from public.daily_closings
            where closing_date = v_day
        ) then
            raise exception 'Batch contains a closed day'
                using errcode = '23514';
        end if;

    end loop;

    for v_item in

        select value
        from jsonb_array_elements(p_appointments)
        order by
            (value ->> 'starts_at')::timestamptz,
            (value ->> 'entry_id')::uuid

    loop

        v_created := public.agenda_create_appointment(
            (v_item ->> 'entry_id')::uuid,
            p_client_id,
            (v_item ->> 'starts_at')::timestamptz,
            v_item -> 'selection',
            (v_item ->> 'amount_cents')::integer,
            (v_item ->> 'duration_minutes')::integer,
            v_item ->> 'notes'
        );

        v_result := v_result ||
            jsonb_build_array(v_created);

    end loop;

    return jsonb_build_object(
        'client_id', p_client_id,
        'created_count', jsonb_array_length(v_result),
        'appointments', v_result
    );

end;
$$;

revoke all on function
    public.agenda_create_appointments(uuid, jsonb)
    from public, anon, authenticated;

grant execute on function
    public.agenda_create_appointments(uuid, jsonb)
    to authenticated;

-- Componente: 14_editar_agendamento.sql
-- SHA256: ead4ad85b6b92c8acfe5b72a5ce50ebf4b6bfabe57fe6e0f5d8b42ef6e102073
create function public.agenda_edit_appointment(
    p_entry_id uuid,
    p_expected_revision bigint,
    p_client_id uuid,
    p_starts_at timestamptz,
    p_selection jsonb,
    p_expected_amount_cents integer,
    p_expected_duration_minutes integer,
    p_notes text default null
)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
    v_old public.calendar_entries%rowtype;
    v_new public.calendar_entries%rowtype;
    v_prepared jsonb;
    v_item jsonb;
    v_amount integer;
    v_duration integer;
    v_title text;
    v_old_day date;
    v_new_day date;
begin

    if public.is_agenda_admin() is distinct from true then
        raise exception 'Access denied'
            using errcode = '42501';
    end if;

    if p_entry_id is null
       or p_expected_revision is null
       or p_expected_revision < 0
       or p_client_id is null
       or p_starts_at is null
       or not isfinite(p_starts_at)
       or p_expected_amount_cents is null
       or p_expected_duration_minutes is null
       or char_length(coalesce(p_notes, '')) > 3000
    then
        raise exception 'Invalid edit request'
            using errcode = '22023';
    end if;

    v_old := private.agenda_lock_revision(
        p_entry_id,
        p_expected_revision
    );

    if v_old.kind <> 'appointment'
       or v_old.status not in (
           'scheduled',
           'confirmed',
           'in_service'
       )
    then
        raise exception 'Appointment requires another operation'
            using errcode = '23514';
    end if;

    v_old_day := (
        v_old.starts_at at time zone 'America/Sao_Paulo'
    )::date;

    v_new_day := (
        p_starts_at at time zone 'America/Sao_Paulo'
    )::date;

    perform pg_advisory_xact_lock(
        hashtextextended(
            'agenda-close-' ||
            least(v_old_day, v_new_day)::text,
            0
        )
    );

    perform pg_advisory_xact_lock(
        hashtextextended(
            'agenda-close-' ||
            greatest(v_old_day, v_new_day)::text,
            0
        )
    );

    if exists (
        select 1
        from public.daily_closings
        where closing_date in (v_old_day, v_new_day)
    ) then
        raise exception 'Closed day requires correction operation'
            using errcode = '23514';
    end if;

    perform c.id
    from public.clients c
    where c.id = p_client_id
      and (
          c.active
          or c.id = v_old.client_id
      )
    for share;

    if not found then
        raise exception 'Client unavailable'
            using errcode = '23514';
    end if;

    v_prepared := private.agenda_prepare_items(
        p_entry_id,
        p_expected_revision,
        p_selection
    );

    v_amount :=
        (v_prepared ->> 'amount_cents')::integer;

    v_duration :=
        (v_prepared ->> 'duration_minutes')::integer;

    if v_amount is distinct from p_expected_amount_cents
       or v_duration is distinct from
           p_expected_duration_minutes
    then
        raise exception 'Appointment totals changed'
            using errcode = '40001';
    end if;

    select left(
        string_agg(
            j.value ->> 'procedure_name',
            ' + '
            order by j.ordinality
        ),
        160
    )
    into v_title
    from jsonb_array_elements(
        v_prepared -> 'items'
    ) with ordinality as j(value, ordinality);

    update public.calendar_entries
    set
        client_id = p_client_id,
        procedure_id = (
            v_prepared -> 'items' -> 0 ->> 'procedure_id'
        )::uuid,
        title = v_title,
        starts_at = p_starts_at,
        ends_at = p_starts_at +
            make_interval(mins => v_duration),
        amount_cents = v_amount,
        notes = nullif(trim(p_notes), ''),
        items_version = 1
    where id = p_entry_id
    returning * into v_new;

    if v_new.revision <> p_expected_revision + 1 then
        raise exception 'Item-only edit requires revision protection'
            using errcode = '23514';
    end if;

    delete from public.appointment_items
    where entry_id = p_entry_id;

    for v_item in
        select value
        from jsonb_array_elements(
            v_prepared -> 'items'
        )
    loop

        insert into public.appointment_items(
            id,
            entry_id,
            procedure_id,
            position,
            procedure_name,
            duration_minutes,
            price_cents
        )
        values (
            coalesce(
                (v_item ->> 'item_id')::uuid,
                gen_random_uuid()
            ),
            p_entry_id,
            (v_item ->> 'procedure_id')::uuid,
            (v_item ->> 'position')::integer,
            v_item ->> 'procedure_name',
            (v_item ->> 'duration_minutes')::integer,
            (v_item ->> 'price_cents')::integer
        );

    end loop;

    perform private.agenda_check_items_integrity(
        p_entry_id
    );

    return jsonb_build_object(
        'entry_id', v_new.id,
        'revision', v_new.revision,
        'status', v_new.status,
        'amount_cents', v_amount,
        'duration_minutes', v_duration,
        'starts_at', v_new.starts_at,
        'ends_at', v_new.ends_at
    );

end;
$$;

revoke all on function
    public.agenda_edit_appointment(
        uuid, bigint, uuid, timestamptz,
        jsonb, integer, integer, text
    )
    from public, anon, authenticated;

grant execute on function
    public.agenda_edit_appointment(
        uuid, bigint, uuid, timestamptz,
        jsonb, integer, integer, text
    )
    to authenticated;

-- Componente: 15_protecao_gravacao.sql
-- SHA256: dc51ca10863662b8fea04cf560b003ce2c50ab5753c65c04fd769e8c8459c585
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

-- Componente: 16_integracao_gravacao.sql
-- SHA256: bf883af0fba3c9eb09277d52971eeb9da55f4cf96b1fd19717267ce69d94bf14
create or replace function public.agenda_create_appointment(
    p_entry_id uuid,
    p_client_id uuid,
    p_starts_at timestamptz,
    p_selection jsonb,
    p_expected_amount_cents integer,
    p_expected_duration_minutes integer,
    p_notes text default null
)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
    v_prepared jsonb;
    v_item jsonb;
    v_amount integer;
    v_duration integer;
    v_title text;
    v_procedure uuid;
    v_day date;
    v_entry public.calendar_entries%rowtype;
begin

    if public.is_agenda_admin() is distinct from true then
        raise exception 'Access denied'
            using errcode = '42501';
    end if;

    if p_entry_id is null
       or p_client_id is null
       or p_starts_at is null
       or not isfinite(p_starts_at)
       or p_expected_amount_cents is null
       or p_expected_duration_minutes is null
       or char_length(coalesce(p_notes, '')) > 3000
    then
        raise exception 'Invalid appointment request'
            using errcode = '22023';
    end if;

    v_day := (
        p_starts_at at time zone 'America/Sao_Paulo'
    )::date;

    perform pg_advisory_xact_lock(
        hashtextextended(
            'agenda-close-' || v_day::text,
            0
        )
    );

    if exists (
        select 1
        from public.daily_closings
        where closing_date = v_day
    ) then
        raise exception 'Closed day cannot receive appointments'
            using errcode = '23514';
    end if;

    perform c.id
    from public.clients c
    where c.id = p_client_id
      and c.active
    for share;

    if not found then
        raise exception 'Client unavailable'
            using errcode = '23514';
    end if;

    v_prepared := private.agenda_prepare_items(
        null,
        null,
        p_selection
    );

    v_amount :=
        (v_prepared ->> 'amount_cents')::integer;

    v_duration :=
        (v_prepared ->> 'duration_minutes')::integer;

    if v_amount is distinct from p_expected_amount_cents
       or v_duration is distinct from
           p_expected_duration_minutes
    then
        raise exception 'Catalog changed; review appointment'
            using errcode = '40001';
    end if;

    select left(
        string_agg(
            j.value ->> 'procedure_name',
            ' + '
            order by j.ordinality
        ),
        160
    )
    into v_title
    from jsonb_array_elements(
        v_prepared -> 'items'
    ) with ordinality as j(value, ordinality);

    v_procedure := (
        v_prepared -> 'items' -> 0 ->> 'procedure_id'
    )::uuid;

    insert into private.agenda_write_context (
        transaction_id,
        backend_pid,
        entry_id,
        authorized_user,
        operation,
        expected_revision
    )
    values (
        txid_current(),
        pg_backend_pid(),
        p_entry_id,
        auth.uid(),
        'create',
        null
    );

    insert into public.calendar_entries (
        id,
        kind,
        client_id,
        procedure_id,
        title,
        starts_at,
        ends_at,
        status,
        notes,
        amount_cents,
        paid,
        items_version
    )
    values (
        p_entry_id,
        'appointment',
        p_client_id,
        v_procedure,
        v_title,
        p_starts_at,
        p_starts_at + make_interval(mins => v_duration),
        'scheduled',
        nullif(trim(p_notes), ''),
        v_amount,
        false,
        1
    )
    returning * into v_entry;

    for v_item in
        select value
        from jsonb_array_elements(
            v_prepared -> 'items'
        )
    loop

        insert into public.appointment_items (
            entry_id,
            procedure_id,
            position,
            procedure_name,
            duration_minutes,
            price_cents
        )
        values (
            v_entry.id,
            (v_item ->> 'procedure_id')::uuid,
            (v_item ->> 'position')::integer,
            v_item ->> 'procedure_name',
            (v_item ->> 'duration_minutes')::integer,
            (v_item ->> 'price_cents')::integer
        );

    end loop;

    perform private.agenda_check_items_integrity(
        v_entry.id
    );

    delete from private.agenda_write_context
    where transaction_id = txid_current()
      and backend_pid = pg_backend_pid()
      and entry_id = p_entry_id
      and authorized_user = auth.uid();

    if not found then
        raise exception 'Missing write authorization'
            using errcode = '23514';
    end if;

    return jsonb_build_object(
        'entry_id', v_entry.id,
        'revision', v_entry.revision,
        'amount_cents', v_amount,
        'duration_minutes', v_duration,
        'starts_at', v_entry.starts_at,
        'ends_at', v_entry.ends_at,
        'items', v_prepared -> 'items'
    );

end;
$$;

revoke all on function
    public.agenda_create_appointment(
        uuid, uuid, timestamptz, jsonb,
        integer, integer, text
    )
    from public, anon, authenticated;

grant execute on function
    public.agenda_create_appointment(
        uuid, uuid, timestamptz, jsonb,
        integer, integer, text
    )
    to authenticated;

create or replace function public.agenda_edit_appointment(
    p_entry_id uuid,
    p_expected_revision bigint,
    p_client_id uuid,
    p_starts_at timestamptz,
    p_selection jsonb,
    p_expected_amount_cents integer,
    p_expected_duration_minutes integer,
    p_notes text default null
)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
    v_old public.calendar_entries%rowtype;
    v_new public.calendar_entries%rowtype;
    v_prepared jsonb;
    v_item jsonb;
    v_amount integer;
    v_duration integer;
    v_title text;
    v_old_day date;
    v_new_day date;
begin

    if public.is_agenda_admin() is distinct from true then
        raise exception 'Access denied'
            using errcode = '42501';
    end if;

    if p_entry_id is null
       or p_expected_revision is null
       or p_expected_revision < 0
       or p_client_id is null
       or p_starts_at is null
       or not isfinite(p_starts_at)
       or p_expected_amount_cents is null
       or p_expected_duration_minutes is null
       or char_length(coalesce(p_notes, '')) > 3000
    then
        raise exception 'Invalid edit request'
            using errcode = '22023';
    end if;

    v_old := private.agenda_lock_revision(
        p_entry_id,
        p_expected_revision
    );

    if v_old.kind <> 'appointment'
       or v_old.status not in (
           'scheduled',
           'confirmed',
           'in_service'
       )
    then
        raise exception 'Appointment requires another operation'
            using errcode = '23514';
    end if;

    v_old_day := (
        v_old.starts_at at time zone 'America/Sao_Paulo'
    )::date;

    v_new_day := (
        p_starts_at at time zone 'America/Sao_Paulo'
    )::date;

    perform pg_advisory_xact_lock(
        hashtextextended(
            'agenda-close-' ||
            least(v_old_day, v_new_day)::text,
            0
        )
    );

    perform pg_advisory_xact_lock(
        hashtextextended(
            'agenda-close-' ||
            greatest(v_old_day, v_new_day)::text,
            0
        )
    );

    if exists (
        select 1
        from public.daily_closings
        where closing_date in (v_old_day, v_new_day)
    ) then
        raise exception 'Closed day requires correction operation'
            using errcode = '23514';
    end if;

    perform c.id
    from public.clients c
    where c.id = p_client_id
      and (
          c.active
          or c.id = v_old.client_id
      )
    for share;

    if not found then
        raise exception 'Client unavailable'
            using errcode = '23514';
    end if;

    v_prepared := private.agenda_prepare_items(
        p_entry_id,
        p_expected_revision,
        p_selection
    );

    v_amount :=
        (v_prepared ->> 'amount_cents')::integer;

    v_duration :=
        (v_prepared ->> 'duration_minutes')::integer;

    if v_amount is distinct from p_expected_amount_cents
       or v_duration is distinct from
           p_expected_duration_minutes
    then
        raise exception 'Appointment totals changed'
            using errcode = '40001';
    end if;

    select left(
        string_agg(
            j.value ->> 'procedure_name',
            ' + '
            order by j.ordinality
        ),
        160
    )
    into v_title
    from jsonb_array_elements(
        v_prepared -> 'items'
    ) with ordinality as j(value, ordinality);

    insert into private.agenda_write_context (
        transaction_id,
        backend_pid,
        entry_id,
        authorized_user,
        operation,
        expected_revision
    )
    values (
        txid_current(),
        pg_backend_pid(),
        p_entry_id,
        auth.uid(),
        'edit',
        p_expected_revision
    );

    update public.calendar_entries
    set
        client_id = p_client_id,
        procedure_id = (
            v_prepared -> 'items' -> 0 ->> 'procedure_id'
        )::uuid,
        title = v_title,
        starts_at = p_starts_at,
        ends_at = p_starts_at +
            make_interval(mins => v_duration),
        amount_cents = v_amount,
        notes = nullif(trim(p_notes), ''),
        items_version = 1
    where id = p_entry_id
    returning * into v_new;

    if v_new.revision <> p_expected_revision + 1 then
        raise exception 'Item-only edit requires revision protection'
            using errcode = '23514';
    end if;

    delete from public.appointment_items
    where entry_id = p_entry_id;

    for v_item in
        select value
        from jsonb_array_elements(
            v_prepared -> 'items'
        )
    loop

        insert into public.appointment_items(
            id,
            entry_id,
            procedure_id,
            position,
            procedure_name,
            duration_minutes,
            price_cents
        )
        values (
            coalesce(
                (v_item ->> 'item_id')::uuid,
                gen_random_uuid()
            ),
            p_entry_id,
            (v_item ->> 'procedure_id')::uuid,
            (v_item ->> 'position')::integer,
            v_item ->> 'procedure_name',
            (v_item ->> 'duration_minutes')::integer,
            (v_item ->> 'price_cents')::integer
        );

    end loop;

    perform private.agenda_check_items_integrity(
        p_entry_id
    );

    delete from private.agenda_write_context
    where transaction_id = txid_current()
      and backend_pid = pg_backend_pid()
      and entry_id = p_entry_id
      and authorized_user = auth.uid();

    if not found then
        raise exception 'Missing write authorization'
            using errcode = '23514';
    end if;

    return jsonb_build_object(
        'entry_id', v_new.id,
        'revision', v_new.revision,
        'status', v_new.status,
        'amount_cents', v_amount,
        'duration_minutes', v_duration,
        'starts_at', v_new.starts_at,
        'ends_at', v_new.ends_at
    );

end;
$$;

revoke all on function
    public.agenda_edit_appointment(
        uuid, bigint, uuid, timestamptz,
        jsonb, integer, integer, text
    )
    from public, anon, authenticated;

grant execute on function
    public.agenda_edit_appointment(
        uuid, bigint, uuid, timestamptz,
        jsonb, integer, integer, text
    )
    to authenticated;

-- Componente: 17_bloqueio_gravacoes.sql
-- SHA256: f15aef6773da3077b1acdce6db6687182b062cc8b794f13937b9902926614242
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

-- Componente: 18_protecao_correcao_financeira.sql
-- SHA256: 85a08353610f4267b0b92f37fcd7c71c697a9b8c9f3a41e8e82f63171d63e76e
create or replace function public.agenda_guard_entry_update()
returns trigger language plpgsql security definer set search_path = '' as $$
declare target_day date; old_day date; financial_rpc boolean:=false; correction_rpc boolean:=false;
begin
  if tg_op='UPDATE' then
    financial_rpc := exists(
      select 1 from private.agenda_financial_context c
      where c.transaction_id=txid_current()
        and c.backend_pid=pg_backend_pid()
        and c.entry_id=old.id
        and c.authorized_user=auth.uid()
        and exists(select 1 from public.appointment_payment_batches b where b.id=c.operation_id and b.entry_id=c.entry_id)
    );
    correction_rpc :=
        private.agenda_has_correction_context(
            old.id,
            old.revision
        )
        and private.agenda_has_write_context(
            old.id,
            'correction',
            old.revision
        );

    if correction_rpc then

        if old.kind <> 'appointment'
           or new.kind <> 'appointment'
           or old.status <> 'completed'
           or new.status <> 'completed'
           or new.id is distinct from old.id
           or new.created_at is distinct from old.created_at
           or new.payment_method is distinct from old.payment_method
           or new.financial_notes is distinct from old.financial_notes
           or new.cancellation_reason is distinct from old.cancellation_reason
        then
            raise exception 'Invalid completed appointment correction'
                using errcode='23514';
        end if;

    end if;

    if old.kind='appointment' and new.kind<>'appointment' then
      raise exception 'appointment kind cannot be changed' using errcode='23514';
    end if;
  end if;
  if new.kind<>'appointment' then return new; end if;
  target_day := (new.starts_at at time zone 'America/Sao_Paulo')::date;
  if tg_op='UPDATE' then
    old_day := (old.starts_at at time zone 'America/Sao_Paulo')::date;
    perform pg_advisory_xact_lock(hashtextextended('agenda-close-'||least(target_day,old_day)::text,0));
    perform pg_advisory_xact_lock(hashtextextended('agenda-close-'||greatest(target_day,old_day)::text,0));
    if exists(select 1 from public.daily_closings where closing_date in (target_day,old_day)) and not correction_rpc and not (
      financial_rpc and old.status='completed' and new.status='completed'
      and new.kind is not distinct from old.kind
      and new.client_id is not distinct from old.client_id
      and new.procedure_id is not distinct from old.procedure_id
      and new.title is not distinct from old.title
      and new.starts_at is not distinct from old.starts_at
      and new.ends_at is not distinct from old.ends_at
      and new.notes is not distinct from old.notes
      and new.amount_cents is not distinct from old.amount_cents
      and new.discount_cents is not distinct from old.discount_cents
      and new.financial_notes is not distinct from old.financial_notes
      and new.cancellation_reason is not distinct from old.cancellation_reason
      and new.created_at is not distinct from old.created_at
    ) then
      raise exception 'closed day records cannot be changed' using errcode='23514';
    end if;
  else
    perform pg_advisory_xact_lock(hashtextextended('agenda-close-'||target_day::text,0));
    if exists(select 1 from public.daily_closings where closing_date=target_day) then
      raise exception 'closed day records cannot be changed' using errcode='23514';
    end if;
  end if;

  if tg_op='INSERT' then
    if new.status='completed' and not financial_rpc then
      raise exception 'use the financial completion operation' using errcode='23514';
    end if;
    if new.status='cancelled' and nullif(trim(new.cancellation_reason),'') is null then
      raise exception 'cancellation reason is required' using errcode='23514';
    end if;
    if new.paid is true or new.discount_cents<>0 or new.payment_method is not null or new.financial_notes is not null then
      raise exception 'use the financial operation to register money' using errcode='23514';
    end if;
    return new;
  end if;

  if new.status is distinct from old.status then
    if old.status in ('completed','cancelled') then
      raise exception 'terminal appointment status cannot be changed' using errcode='23514';
    end if;
    if new.status='completed' and not financial_rpc then
      raise exception 'use the financial completion operation' using errcode='23514';
    end if;
    if (old.status='scheduled' and new.status not in ('confirmed','in_service','completed','cancelled','no_show')) or
       (old.status='confirmed' and new.status not in ('in_service','completed','cancelled','no_show')) or
       (old.status='in_service' and new.status not in ('completed','cancelled','no_show')) or
       old.status not in ('scheduled','confirmed','in_service') then
      raise exception 'invalid appointment status transition' using errcode='23514';
    end if;
  end if;

  if old.status='completed' and not correction_rpc and not (
    financial_rpc and new.status='completed'
    and new.kind is not distinct from old.kind
    and new.client_id is not distinct from old.client_id
    and new.procedure_id is not distinct from old.procedure_id
    and new.title is not distinct from old.title
    and new.starts_at is not distinct from old.starts_at
    and new.ends_at is not distinct from old.ends_at
    and new.notes is not distinct from old.notes
    and new.amount_cents is not distinct from old.amount_cents
    and new.discount_cents is not distinct from old.discount_cents
    and new.financial_notes is not distinct from old.financial_notes
    and new.cancellation_reason is not distinct from old.cancellation_reason
    and new.created_at is not distinct from old.created_at
  ) then
    raise exception 'completed appointment history is immutable' using errcode='23514';
  end if;
  if new.status='cancelled' and nullif(trim(new.cancellation_reason),'') is null then
    raise exception 'cancellation reason is required' using errcode='23514';
  end if;
  if (new.discount_cents is distinct from old.discount_cents or
      new.payment_method is distinct from old.payment_method or
      new.paid is distinct from old.paid or
      new.financial_notes is distinct from old.financial_notes) and not financial_rpc and not correction_rpc then
    raise exception 'use the financial operation for payment changes' using errcode='23514';
  end if;
  if correction_rpc then

    if not exists (
        select 1
        from private.agenda_correction_context c
        where c.transaction_id = txid_current()
          and c.backend_pid = pg_backend_pid()
          and c.entry_id = old.id
          and c.authorized_user = auth.uid()
          and c.expected_revision = old.revision
          and c.expected_net_cents =
              new.amount_cents::bigint - new.discount_cents
          and c.expected_received_cents = (
              select coalesce(sum(p.amount_cents),0)
              from public.appointment_payments p
              where p.entry_id = old.id
          )
          and (
              c.adjustment_confirmed
              or (
                  new.amount_cents is not distinct from old.amount_cents
                  and new.discount_cents is not distinct from old.discount_cents
                  and new.client_id is not distinct from old.client_id
                  and new.starts_at is not distinct from old.starts_at
                  and new.ends_at is not distinct from old.ends_at
                  and not exists (
                      select 1
                      from public.daily_closings d
                      where d.closing_date in (target_day,old_day)
                  )
              )
          )
    ) then
        raise exception 'Correction authorization mismatch'
            using errcode='23514';
    end if;

    if new.discount_cents < 0
       or new.discount_cents > new.amount_cents
    then
        raise exception 'Invalid corrected discount'
            using errcode='23514';
    end if;

    if new.paid is distinct from (
        (
            select coalesce(sum(p.amount_cents),0)
            from public.appointment_payments p
            where p.entry_id = old.id
        ) >= new.amount_cents::bigint - new.discount_cents
    ) then
        raise exception 'Incorrect corrected payment status'
            using errcode='23514';
    end if;

  end if;

  if new.amount_cents < coalesce((select sum(amount_cents) from public.appointment_payments where entry_id=old.id),0)+new.discount_cents then
    raise exception 'appointment amount cannot fall below recorded payments and discount' using errcode='23514';
  end if;
  return new;
end $$;
revoke all on function public.agenda_guard_entry_update() from public, anon, authenticated;

-- Componente: 19_preservacao_registros.sql
-- SHA256: 0733b033591be9b5c0466d28e0b167f3f5e6db9c6ee1c5089f04a461a987309b
create or replace function public.agenda_edit_appointment(
    p_entry_id uuid,
    p_expected_revision bigint,
    p_client_id uuid,
    p_starts_at timestamptz,
    p_selection jsonb,
    p_expected_amount_cents integer,
    p_expected_duration_minutes integer,
    p_notes text default null
)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
    v_old public.calendar_entries%rowtype;
    v_new public.calendar_entries%rowtype;
    v_prepared jsonb;
    v_original_items jsonb;
    v_item jsonb;
    v_amount integer;
    v_duration integer;
    v_title text;
    v_old_day date;
    v_new_day date;
begin

    if public.is_agenda_admin() is distinct from true then
        raise exception 'Access denied'
            using errcode = '42501';
    end if;

    if p_entry_id is null
       or p_expected_revision is null
       or p_expected_revision < 0
       or p_client_id is null
       or p_starts_at is null
       or not isfinite(p_starts_at)
       or p_expected_amount_cents is null
       or p_expected_duration_minutes is null
       or char_length(coalesce(p_notes, '')) > 3000
    then
        raise exception 'Invalid edit request'
            using errcode = '22023';
    end if;

    v_old := private.agenda_lock_revision(
        p_entry_id,
        p_expected_revision
    );

    if v_old.kind <> 'appointment'
       or v_old.status not in (
           'scheduled',
           'confirmed',
           'in_service'
       )
    then
        raise exception 'Appointment requires another operation'
            using errcode = '23514';
    end if;

    v_old_day := (
        v_old.starts_at at time zone 'America/Sao_Paulo'
    )::date;

    v_new_day := (
        p_starts_at at time zone 'America/Sao_Paulo'
    )::date;

    perform pg_advisory_xact_lock(
        hashtextextended(
            'agenda-close-' ||
            least(v_old_day, v_new_day)::text,
            0
        )
    );

    perform pg_advisory_xact_lock(
        hashtextextended(
            'agenda-close-' ||
            greatest(v_old_day, v_new_day)::text,
            0
        )
    );

    if exists (
        select 1
        from public.daily_closings
        where closing_date in (v_old_day, v_new_day)
    ) then
        raise exception 'Closed day requires correction operation'
            using errcode = '23514';
    end if;

    perform c.id
    from public.clients c
    where c.id = p_client_id
      and (
          c.active
          or c.id = v_old.client_id
      )
    for share;

    if not found then
        raise exception 'Client unavailable'
            using errcode = '23514';
    end if;

    v_prepared := private.agenda_prepare_items(
        p_entry_id,
        p_expected_revision,
        p_selection
    );

    v_amount :=
        (v_prepared ->> 'amount_cents')::integer;

    v_duration :=
        (v_prepared ->> 'duration_minutes')::integer;

    if v_amount is distinct from p_expected_amount_cents
       or v_duration is distinct from
           p_expected_duration_minutes
    then
        raise exception 'Appointment totals changed'
            using errcode = '40001';
    end if;

    select left(
        string_agg(
            j.value ->> 'procedure_name',
            ' + '
            order by j.ordinality
        ),
        160
    )
    into v_title
    from jsonb_array_elements(
        v_prepared -> 'items'
    ) with ordinality as j(value, ordinality);

    insert into private.agenda_write_context (
        transaction_id,
        backend_pid,
        entry_id,
        authorized_user,
        operation,
        expected_revision
    )
    values (
        txid_current(),
        pg_backend_pid(),
        p_entry_id,
        auth.uid(),
        'edit',
        p_expected_revision
    );

    update public.calendar_entries
    set
        client_id = p_client_id,
        procedure_id = (
            v_prepared -> 'items' -> 0 ->> 'procedure_id'
        )::uuid,
        title = v_title,
        starts_at = p_starts_at,
        ends_at = p_starts_at +
            make_interval(mins => v_duration),
        amount_cents = v_amount,
        notes = nullif(trim(p_notes), ''),
        items_version = 1
    where id = p_entry_id
    returning * into v_new;

    if v_new.revision <> p_expected_revision + 1 then
        raise exception 'Item-only edit requires revision protection'
            using errcode = '23514';
    end if;

    select coalesce(
        jsonb_object_agg(
            i.id::text,
            to_jsonb(i.created_at)
        ),
        '{}'::jsonb
    )
    into v_original_items
    from public.appointment_items i
    where i.entry_id = p_entry_id;

    delete from public.appointment_items
    where entry_id = p_entry_id;

    for v_item in
        select value
        from jsonb_array_elements(
            v_prepared -> 'items'
        )
    loop

        insert into public.appointment_items(
            id,
            entry_id,
            procedure_id,
            position,
            procedure_name,
            duration_minutes,
            price_cents,
            created_at
        )
        values (
            coalesce(
                (v_item ->> 'item_id')::uuid,
                gen_random_uuid()
            ),
            p_entry_id,
            (v_item ->> 'procedure_id')::uuid,
            (v_item ->> 'position')::integer,
            v_item ->> 'procedure_name',
            (v_item ->> 'duration_minutes')::integer,
            (v_item ->> 'price_cents')::integer,
            coalesce(
                (
                    v_original_items ->>
                    (v_item ->> 'item_id')
                )::timestamptz,
                clock_timestamp()
            )
        );

    end loop;

    perform private.agenda_check_items_integrity(
        p_entry_id
    );

    delete from private.agenda_write_context
    where transaction_id = txid_current()
      and backend_pid = pg_backend_pid()
      and entry_id = p_entry_id
      and authorized_user = auth.uid();

    if not found then
        raise exception 'Missing write authorization'
            using errcode = '23514';
    end if;

    return jsonb_build_object(
        'entry_id', v_new.id,
        'revision', v_new.revision,
        'status', v_new.status,
        'amount_cents', v_amount,
        'duration_minutes', v_duration,
        'starts_at', v_new.starts_at,
        'ends_at', v_new.ends_at
    );

end;
$$;

revoke all on function
    public.agenda_edit_appointment(
        uuid, bigint, uuid, timestamptz,
        jsonb, integer, integer, text
    )
    from public, anon, authenticated;

grant execute on function
    public.agenda_edit_appointment(
        uuid, bigint, uuid, timestamptz,
        jsonb, integer, integer, text
    )
    to authenticated;

-- Componente: 20_corrigir_finalizados.sql
-- SHA256: 4650bf55f75eed82343a0e37c991ad26d679963b2488d908c6c3858cf04d6ac0
create function public.agenda_correct_completed(
    p_entry_id uuid,
    p_expected_revision bigint,
    p_operation_id uuid,
    p_client_id uuid,
    p_starts_at timestamptz,
    p_selection jsonb,
    p_expected_amount_cents integer,
    p_expected_duration_minutes integer,
    p_discount_cents integer,
    p_expected_received_cents bigint,
    p_reason text,
    p_confirm_adjustment boolean,
    p_notes text default null
)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
    v_old public.calendar_entries%rowtype;
    v_new public.calendar_entries%rowtype;
    v_prepared jsonb;
    v_item jsonb;
    v_before jsonb;
    v_after jsonb;
    v_original_items jsonb;
    v_amount integer;
    v_duration integer;
    v_title text;
    v_received bigint;
    v_net bigint;
    v_old_day date;
    v_new_day date;
    v_old_closed boolean;
    v_new_closed boolean;
begin

    if public.is_agenda_admin() is distinct from true then
        raise exception 'Access denied'
            using errcode = '42501';
    end if;

    if p_entry_id is null
       or p_operation_id is null
       or p_expected_revision is null
       or p_expected_revision < 0
       or p_client_id is null
       or p_starts_at is null
       or not isfinite(p_starts_at)
       or p_expected_amount_cents is null
       or p_expected_duration_minutes is null
       or p_discount_cents is null
       or p_expected_received_cents is null
       or p_expected_received_cents < 0
       or p_confirm_adjustment is null
       or p_reason is null
       or length(btrim(p_reason)) not between 1 and 1000
       or length(coalesce(p_notes, '')) > 3000
    then
        raise exception 'Invalid correction request'
            using errcode = '22023';
    end if;

    v_old := private.agenda_lock_revision(
        p_entry_id,
        p_expected_revision
    );

    if v_old.kind <> 'appointment'
       or v_old.status <> 'completed'
    then
        raise exception 'Only completed appointments can be corrected'
            using errcode = '23514';
    end if;

    if exists (
        select 1
        from public.appointment_corrections
        where operation_id = p_operation_id
    ) then
        raise exception 'Correction operation already registered'
            using errcode = '23505';
    end if;

    v_old_day := (
        v_old.starts_at at time zone 'America/Sao_Paulo'
    )::date;

    v_new_day := (
        p_starts_at at time zone 'America/Sao_Paulo'
    )::date;

    perform pg_advisory_xact_lock(
        hashtextextended(
            'agenda-close-' ||
            least(v_old_day, v_new_day)::text, 0
        )
    );

    perform pg_advisory_xact_lock(
        hashtextextended(
            'agenda-close-' ||
            greatest(v_old_day, v_new_day)::text, 0
        )
    );

    select exists (
        select 1
        from public.daily_closings
        where closing_date = v_old_day
    ) into v_old_closed;

    select exists (
        select 1
        from public.daily_closings
        where closing_date = v_new_day
    ) into v_new_closed;

    perform c.id
    from public.clients c
    where c.id = p_client_id
      and (c.active or c.id = v_old.client_id)
    for share;

    if not found then
        raise exception 'Client unavailable'
            using errcode = '23514';
    end if;

    v_prepared := private.agenda_prepare_items(
        p_entry_id,
        p_expected_revision,
        p_selection
    );

    v_amount :=
        (v_prepared ->> 'amount_cents')::integer;

    v_duration :=
        (v_prepared ->> 'duration_minutes')::integer;

    if v_amount is distinct from p_expected_amount_cents
       or v_duration is distinct from
          p_expected_duration_minutes
    then
        raise exception 'Appointment totals changed'
            using errcode = '40001';
    end if;

    if p_discount_cents < 0
       or p_discount_cents > v_amount
    then
        raise exception 'Invalid discount'
            using errcode = '23514';
    end if;

    v_net := v_amount::bigint - p_discount_cents;

    select coalesce(sum(amount_cents), 0)
    into v_received
    from public.appointment_payments
    where entry_id = p_entry_id;

    if v_received is distinct from
       p_expected_received_cents
    then
        raise exception 'Payments changed; review correction'
            using errcode = '40001';
    end if;

    if v_net < v_received then
        raise exception 'Credit treatment requires separate validation'
            using errcode = '23514';
    end if;

    if (
        v_old_closed
        or v_new_closed
        or v_amount is distinct from v_old.amount_cents
        or p_discount_cents is distinct from v_old.discount_cents
        or p_client_id is distinct from v_old.client_id
        or p_starts_at is distinct from v_old.starts_at
        or (
            p_starts_at + make_interval(mins => v_duration)
        ) is distinct from v_old.ends_at
    ) and p_confirm_adjustment is distinct from true
    then
        raise exception 'Additional confirmation required'
            using errcode = '23514';
    end if;

    select jsonb_build_object(
        'entry', to_jsonb(v_old),
        'items', coalesce(
            jsonb_agg(to_jsonb(h) order by h.position),
            '[]'::jsonb
        )
    )
    into v_before
    from public.agenda_get_appointment_items(p_entry_id) h;

    select coalesce(
        jsonb_object_agg(
            i.id::text,
            to_jsonb(i.created_at)
        ),
        '{}'::jsonb
    )
    into v_original_items
    from public.appointment_items i
    where i.entry_id = p_entry_id;

    select left(
        string_agg(
            j.value ->> 'procedure_name',
            ' + ' order by j.ordinality
        ), 160
    )
    into v_title
    from jsonb_array_elements(
        v_prepared -> 'items'
    ) with ordinality as j(value, ordinality);

    insert into private.agenda_correction_context (
        transaction_id,
        backend_pid,
        entry_id,
        operation_id,
        authorized_user,
        expected_revision,
        adjustment_confirmed,
        expected_received_cents,
        expected_net_cents
    )
    values (
        txid_current(),
        pg_backend_pid(),
        p_entry_id,
        p_operation_id,
        auth.uid(),
        p_expected_revision,
        p_confirm_adjustment,
        v_received,
        v_net
    );

    insert into private.agenda_write_context (
        transaction_id,
        backend_pid,
        entry_id,
        authorized_user,
        operation,
        expected_revision
    )
    values (
        txid_current(),
        pg_backend_pid(),
        p_entry_id,
        auth.uid(),
        'correction',
        p_expected_revision
    );

    update public.calendar_entries
    set
        client_id = p_client_id,
        procedure_id = (
            v_prepared -> 'items' -> 0 ->> 'procedure_id'
        )::uuid,
        title = v_title,
        starts_at = p_starts_at,
        ends_at = p_starts_at +
            make_interval(mins => v_duration),
        amount_cents = v_amount,
        discount_cents = p_discount_cents,
        paid = (v_received >= v_net),
        notes = nullif(trim(p_notes), ''),
        items_version = 1
    where id = p_entry_id
    returning * into v_new;

    if v_new.status <> 'completed'
       or v_new.revision <> p_expected_revision + 1
    then
        raise exception 'Correction integrity failure'
            using errcode = '23514';
    end if;

    delete from public.appointment_items
    where entry_id = p_entry_id;

    for v_item in
        select value
        from jsonb_array_elements(v_prepared -> 'items')
    loop

        insert into public.appointment_items (
            id,
            entry_id,
            procedure_id,
            position,
            procedure_name,
            duration_minutes,
            price_cents,
            created_at
        )
        values (
            coalesce(
                (v_item ->> 'item_id')::uuid,
                gen_random_uuid()
            ),
            p_entry_id,
            (v_item ->> 'procedure_id')::uuid,
            (v_item ->> 'position')::integer,
            v_item ->> 'procedure_name',
            (v_item ->> 'duration_minutes')::integer,
            (v_item ->> 'price_cents')::integer,
            coalesce(
                (
                    v_original_items ->>
                    (v_item ->> 'item_id')
                )::timestamptz,
                clock_timestamp()
            )
        );

    end loop;

    perform private.agenda_check_items_integrity(
        p_entry_id
    );

    select jsonb_build_object(
        'entry', to_jsonb(v_new),
        'items', coalesce(
            jsonb_agg(to_jsonb(i) order by i.position),
            '[]'::jsonb
        )
    )
    into v_after
    from public.appointment_items i
    where i.entry_id = p_entry_id;

    insert into public.appointment_corrections (
        operation_id,
        entry_id,
        revision_before,
        revision_after,
        corrected_by,
        reason,
        before_data,
        after_data,
        original_day,
        corrected_day,
        original_day_closed,
        corrected_day_closed,
        previous_net_cents,
        corrected_net_cents,
        received_cents,
        adjustment_confirmed
    )
    values (
        p_operation_id,
        p_entry_id,
        v_old.revision,
        v_new.revision,
        auth.uid(),
        btrim(p_reason),
        v_before,
        v_after,
        v_old_day,
        v_new_day,
        v_old_closed,
        v_new_closed,
        v_old.amount_cents::bigint - v_old.discount_cents,
        v_net,
        v_received,
        p_confirm_adjustment
    );

    delete from private.agenda_write_context
    where transaction_id = txid_current()
      and backend_pid = pg_backend_pid()
      and entry_id = p_entry_id
      and authorized_user = auth.uid()
      and operation = 'correction';

    if not found then
        raise exception 'Missing write context'
            using errcode = '23514';
    end if;

    delete from private.agenda_correction_context
    where transaction_id = txid_current()
      and backend_pid = pg_backend_pid()
      and entry_id = p_entry_id
      and operation_id = p_operation_id
      and authorized_user = auth.uid();

    if not found then
        raise exception 'Missing correction context'
            using errcode = '23514';
    end if;

    return jsonb_build_object(
        'entry_id', p_entry_id,
        'operation_id', p_operation_id,
        'revision', v_new.revision,
        'status', v_new.status,
        'amount_cents', v_amount,
        'discount_cents', p_discount_cents,
        'net_cents', v_net,
        'received_cents', v_received,
        'pending_cents', greatest(v_net - v_received, 0),
        'paid', v_new.paid
    );

end;
$$;

revoke all on function public.agenda_correct_completed(
    uuid, bigint, uuid, uuid, timestamptz,
    jsonb, integer, integer, integer, bigint,
    text, boolean, text
) from public, anon, authenticated;

grant execute on function public.agenda_correct_completed(
    uuid, bigint, uuid, uuid, timestamptz,
    jsonb, integer, integer, integer, bigint,
    text, boolean, text
) to authenticated;

-- Componente: 21_idempotencia_correcoes.sql
-- SHA256: d21cb3f6b7f6acc7f4360eeb00519af2303ce23706e2cd5bca913452c8280463
alter table public.appointment_corrections
    add column request_data jsonb,
    add column response_data jsonb,
    add constraint correction_request_object
        check (
            request_data is null
            or jsonb_typeof(request_data) = 'object'
        ),
    add constraint correction_response_object
        check (
            response_data is null
            or jsonb_typeof(response_data) = 'object'
        ),
    add constraint correction_request_response_pair
        check (
            (request_data is null) =
            (response_data is null)
        );

create or replace function public.agenda_correct_completed(
    p_entry_id uuid,
    p_expected_revision bigint,
    p_operation_id uuid,
    p_client_id uuid,
    p_starts_at timestamptz,
    p_selection jsonb,
    p_expected_amount_cents integer,
    p_expected_duration_minutes integer,
    p_discount_cents integer,
    p_expected_received_cents bigint,
    p_reason text,
    p_confirm_adjustment boolean,
    p_notes text default null
)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
    v_old public.calendar_entries%rowtype;
    v_new public.calendar_entries%rowtype;
    v_prepared jsonb;
    v_request jsonb;
    v_response jsonb;
    v_existing public.appointment_corrections%rowtype;
    v_item jsonb;
    v_before jsonb;
    v_after jsonb;
    v_original_items jsonb;
    v_amount integer;
    v_duration integer;
    v_title text;
    v_received bigint;
    v_net bigint;
    v_old_day date;
    v_new_day date;
    v_old_closed boolean;
    v_new_closed boolean;
begin

    if public.is_agenda_admin() is distinct from true then
        raise exception 'Access denied'
            using errcode = '42501';
    end if;

    if p_entry_id is null
       or p_operation_id is null
       or p_expected_revision is null
       or p_expected_revision < 0
       or p_client_id is null
       or p_starts_at is null
       or not isfinite(p_starts_at)
       or p_expected_amount_cents is null
       or p_expected_duration_minutes is null
       or p_discount_cents is null
       or p_expected_received_cents is null
       or p_expected_received_cents < 0
       or p_confirm_adjustment is null
       or p_reason is null
       or length(btrim(p_reason)) not between 1 and 1000
       or length(coalesce(p_notes, '')) > 3000
    then
        raise exception 'Invalid correction request'
            using errcode = '22023';
    end if;

    v_request := jsonb_build_object(
        'entry_id', p_entry_id,
        'expected_revision', p_expected_revision,
        'operation_id', p_operation_id,
        'client_id', p_client_id,
        'starts_at_epoch', extract(epoch from p_starts_at),
        'selection', p_selection,
        'expected_amount_cents', p_expected_amount_cents,
        'expected_duration_minutes', p_expected_duration_minutes,
        'discount_cents', p_discount_cents,
        'expected_received_cents', p_expected_received_cents,
        'reason', btrim(p_reason),
        'confirm_adjustment', p_confirm_adjustment,
        'notes', nullif(trim(p_notes), '')
    );

    perform pg_advisory_xact_lock(
        hashtextextended(
            'agenda-correction-' || p_operation_id::text,
            0
        )
    );

    select *
    into v_existing
    from public.appointment_corrections
    where operation_id = p_operation_id;

    if found then

        if v_existing.corrected_by is distinct from auth.uid()
           or v_existing.entry_id is distinct from p_entry_id
           or v_existing.request_data is distinct from v_request
           or v_existing.response_data is null
        then
            raise exception 'Operation identifier already used'
                using errcode = '23505';
        end if;

        return v_existing.response_data ||
            jsonb_build_object('duplicate', true);

    end if;

    v_old := private.agenda_lock_revision(
        p_entry_id,
        p_expected_revision
    );

    if v_old.kind <> 'appointment'
       or v_old.status <> 'completed'
    then
        raise exception 'Only completed appointments can be corrected'
            using errcode = '23514';
    end if;

    if exists (
        select 1
        from public.appointment_corrections
        where operation_id = p_operation_id
    ) then
        raise exception 'Correction operation already registered'
            using errcode = '23505';
    end if;

    v_old_day := (
        v_old.starts_at at time zone 'America/Sao_Paulo'
    )::date;

    v_new_day := (
        p_starts_at at time zone 'America/Sao_Paulo'
    )::date;

    perform pg_advisory_xact_lock(
        hashtextextended(
            'agenda-close-' ||
            least(v_old_day, v_new_day)::text, 0
        )
    );

    perform pg_advisory_xact_lock(
        hashtextextended(
            'agenda-close-' ||
            greatest(v_old_day, v_new_day)::text, 0
        )
    );

    select exists (
        select 1
        from public.daily_closings
        where closing_date = v_old_day
    ) into v_old_closed;

    select exists (
        select 1
        from public.daily_closings
        where closing_date = v_new_day
    ) into v_new_closed;

    perform c.id
    from public.clients c
    where c.id = p_client_id
      and (c.active or c.id = v_old.client_id)
    for share;

    if not found then
        raise exception 'Client unavailable'
            using errcode = '23514';
    end if;

    v_prepared := private.agenda_prepare_items(
        p_entry_id,
        p_expected_revision,
        p_selection
    );

    v_amount :=
        (v_prepared ->> 'amount_cents')::integer;

    v_duration :=
        (v_prepared ->> 'duration_minutes')::integer;

    if v_amount is distinct from p_expected_amount_cents
       or v_duration is distinct from
          p_expected_duration_minutes
    then
        raise exception 'Appointment totals changed'
            using errcode = '40001';
    end if;

    if p_discount_cents < 0
       or p_discount_cents > v_amount
    then
        raise exception 'Invalid discount'
            using errcode = '23514';
    end if;

    v_net := v_amount::bigint - p_discount_cents;

    select coalesce(sum(amount_cents), 0)
    into v_received
    from public.appointment_payments
    where entry_id = p_entry_id;

    if v_received is distinct from
       p_expected_received_cents
    then
        raise exception 'Payments changed; review correction'
            using errcode = '40001';
    end if;

    if v_net < v_received then
        raise exception 'Credit treatment requires separate validation'
            using errcode = '23514';
    end if;

    if (
        v_old_closed
        or v_new_closed
        or v_amount is distinct from v_old.amount_cents
        or p_discount_cents is distinct from v_old.discount_cents
        or p_client_id is distinct from v_old.client_id
        or p_starts_at is distinct from v_old.starts_at
        or (
            p_starts_at + make_interval(mins => v_duration)
        ) is distinct from v_old.ends_at
    ) and p_confirm_adjustment is distinct from true
    then
        raise exception 'Additional confirmation required'
            using errcode = '23514';
    end if;

    select jsonb_build_object(
        'entry', to_jsonb(v_old),
        'items', coalesce(
            jsonb_agg(to_jsonb(h) order by h.position),
            '[]'::jsonb
        )
    )
    into v_before
    from public.agenda_get_appointment_items(p_entry_id) h;

    select coalesce(
        jsonb_object_agg(
            i.id::text,
            to_jsonb(i.created_at)
        ),
        '{}'::jsonb
    )
    into v_original_items
    from public.appointment_items i
    where i.entry_id = p_entry_id;

    select left(
        string_agg(
            j.value ->> 'procedure_name',
            ' + ' order by j.ordinality
        ), 160
    )
    into v_title
    from jsonb_array_elements(
        v_prepared -> 'items'
    ) with ordinality as j(value, ordinality);

    insert into private.agenda_correction_context (
        transaction_id,
        backend_pid,
        entry_id,
        operation_id,
        authorized_user,
        expected_revision,
        adjustment_confirmed,
        expected_received_cents,
        expected_net_cents
    )
    values (
        txid_current(),
        pg_backend_pid(),
        p_entry_id,
        p_operation_id,
        auth.uid(),
        p_expected_revision,
        p_confirm_adjustment,
        v_received,
        v_net
    );

    insert into private.agenda_write_context (
        transaction_id,
        backend_pid,
        entry_id,
        authorized_user,
        operation,
        expected_revision
    )
    values (
        txid_current(),
        pg_backend_pid(),
        p_entry_id,
        auth.uid(),
        'correction',
        p_expected_revision
    );

    update public.calendar_entries
    set
        client_id = p_client_id,
        procedure_id = (
            v_prepared -> 'items' -> 0 ->> 'procedure_id'
        )::uuid,
        title = v_title,
        starts_at = p_starts_at,
        ends_at = p_starts_at +
            make_interval(mins => v_duration),
        amount_cents = v_amount,
        discount_cents = p_discount_cents,
        paid = (v_received >= v_net),
        notes = nullif(trim(p_notes), ''),
        items_version = 1
    where id = p_entry_id
    returning * into v_new;

    if v_new.status <> 'completed'
       or v_new.revision <> p_expected_revision + 1
    then
        raise exception 'Correction integrity failure'
            using errcode = '23514';
    end if;

    delete from public.appointment_items
    where entry_id = p_entry_id;

    for v_item in
        select value
        from jsonb_array_elements(v_prepared -> 'items')
    loop

        insert into public.appointment_items (
            id,
            entry_id,
            procedure_id,
            position,
            procedure_name,
            duration_minutes,
            price_cents,
            created_at
        )
        values (
            coalesce(
                (v_item ->> 'item_id')::uuid,
                gen_random_uuid()
            ),
            p_entry_id,
            (v_item ->> 'procedure_id')::uuid,
            (v_item ->> 'position')::integer,
            v_item ->> 'procedure_name',
            (v_item ->> 'duration_minutes')::integer,
            (v_item ->> 'price_cents')::integer,
            coalesce(
                (
                    v_original_items ->>
                    (v_item ->> 'item_id')
                )::timestamptz,
                clock_timestamp()
            )
        );

    end loop;

    perform private.agenda_check_items_integrity(
        p_entry_id
    );

    select jsonb_build_object(
        'entry', to_jsonb(v_new),
        'items', coalesce(
            jsonb_agg(to_jsonb(i) order by i.position),
            '[]'::jsonb
        )
    )
    into v_after
    from public.appointment_items i
    where i.entry_id = p_entry_id;

    v_response := jsonb_build_object(
        'entry_id', p_entry_id,
        'operation_id', p_operation_id,
        'revision', v_new.revision,
        'status', v_new.status,
        'amount_cents', v_amount,
        'discount_cents', p_discount_cents,
        'net_cents', v_net,
        'received_cents', v_received,
        'pending_cents', greatest(v_net - v_received, 0),
        'paid', v_new.paid,
        'duplicate', false
    );

    insert into public.appointment_corrections (
        operation_id,
        entry_id,
        revision_before,
        revision_after,
        corrected_by,
        reason,
        before_data,
        after_data,
        original_day,
        corrected_day,
        original_day_closed,
        corrected_day_closed,
        previous_net_cents,
        corrected_net_cents,
        received_cents,
        adjustment_confirmed,
        request_data,
        response_data
    )
    values (
        p_operation_id,
        p_entry_id,
        v_old.revision,
        v_new.revision,
        auth.uid(),
        btrim(p_reason),
        v_before,
        v_after,
        v_old_day,
        v_new_day,
        v_old_closed,
        v_new_closed,
        v_old.amount_cents::bigint - v_old.discount_cents,
        v_net,
        v_received,
        p_confirm_adjustment,
        v_request,
        v_response
    );

    delete from private.agenda_write_context
    where transaction_id = txid_current()
      and backend_pid = pg_backend_pid()
      and entry_id = p_entry_id
      and authorized_user = auth.uid()
      and operation = 'correction';

    if not found then
        raise exception 'Missing write context'
            using errcode = '23514';
    end if;

    delete from private.agenda_correction_context
    where transaction_id = txid_current()
      and backend_pid = pg_backend_pid()
      and entry_id = p_entry_id
      and operation_id = p_operation_id
      and authorized_user = auth.uid();

    if not found then
        raise exception 'Missing correction context'
            using errcode = '23514';
    end if;

    return v_response;

end;
$$;

revoke all on function public.agenda_correct_completed(
    uuid, bigint, uuid, uuid, timestamptz,
    jsonb, integer, integer, integer, bigint,
    text, boolean, text
) from public, anon, authenticated;

grant execute on function public.agenda_correct_completed(
    uuid, bigint, uuid, uuid, timestamptz,
    jsonb, integer, integer, integer, bigint,
    text, boolean, text
) to authenticated;

-- Componente: 22_creditos_financeiros.sql
-- SHA256: ac86cfbb9464f090bb018ec3ab199b0d78c0e782dbe74add9a1382d306df36d5
create or replace function public.agenda_guard_entry_update()
returns trigger language plpgsql security definer set search_path = '' as $$
declare target_day date; old_day date; financial_rpc boolean:=false; correction_rpc boolean:=false;
begin
  if tg_op='UPDATE' then
    financial_rpc := exists(
      select 1 from private.agenda_financial_context c
      where c.transaction_id=txid_current()
        and c.backend_pid=pg_backend_pid()
        and c.entry_id=old.id
        and c.authorized_user=auth.uid()
        and exists(select 1 from public.appointment_payment_batches b where b.id=c.operation_id and b.entry_id=c.entry_id)
    );
    correction_rpc :=
        private.agenda_has_correction_context(
            old.id,
            old.revision
        )
        and private.agenda_has_write_context(
            old.id,
            'correction',
            old.revision
        );

    if correction_rpc then

        if old.kind <> 'appointment'
           or new.kind <> 'appointment'
           or old.status <> 'completed'
           or new.status <> 'completed'
           or new.id is distinct from old.id
           or new.created_at is distinct from old.created_at
           or new.payment_method is distinct from old.payment_method
           or new.financial_notes is distinct from old.financial_notes
           or new.cancellation_reason is distinct from old.cancellation_reason
        then
            raise exception 'Invalid completed appointment correction'
                using errcode='23514';
        end if;

    end if;

    if old.kind='appointment' and new.kind<>'appointment' then
      raise exception 'appointment kind cannot be changed' using errcode='23514';
    end if;
  end if;
  if new.kind<>'appointment' then return new; end if;
  target_day := (new.starts_at at time zone 'America/Sao_Paulo')::date;
  if tg_op='UPDATE' then
    old_day := (old.starts_at at time zone 'America/Sao_Paulo')::date;
    perform pg_advisory_xact_lock(hashtextextended('agenda-close-'||least(target_day,old_day)::text,0));
    perform pg_advisory_xact_lock(hashtextextended('agenda-close-'||greatest(target_day,old_day)::text,0));
    if exists(select 1 from public.daily_closings where closing_date in (target_day,old_day)) and not correction_rpc and not (
      financial_rpc and old.status='completed' and new.status='completed'
      and new.kind is not distinct from old.kind
      and new.client_id is not distinct from old.client_id
      and new.procedure_id is not distinct from old.procedure_id
      and new.title is not distinct from old.title
      and new.starts_at is not distinct from old.starts_at
      and new.ends_at is not distinct from old.ends_at
      and new.notes is not distinct from old.notes
      and new.amount_cents is not distinct from old.amount_cents
      and new.discount_cents is not distinct from old.discount_cents
      and new.financial_notes is not distinct from old.financial_notes
      and new.cancellation_reason is not distinct from old.cancellation_reason
      and new.created_at is not distinct from old.created_at
    ) then
      raise exception 'closed day records cannot be changed' using errcode='23514';
    end if;
  else
    perform pg_advisory_xact_lock(hashtextextended('agenda-close-'||target_day::text,0));
    if exists(select 1 from public.daily_closings where closing_date=target_day) then
      raise exception 'closed day records cannot be changed' using errcode='23514';
    end if;
  end if;

  if tg_op='INSERT' then
    if new.status='completed' and not financial_rpc then
      raise exception 'use the financial completion operation' using errcode='23514';
    end if;
    if new.status='cancelled' and nullif(trim(new.cancellation_reason),'') is null then
      raise exception 'cancellation reason is required' using errcode='23514';
    end if;
    if new.paid is true or new.discount_cents<>0 or new.payment_method is not null or new.financial_notes is not null then
      raise exception 'use the financial operation to register money' using errcode='23514';
    end if;
    return new;
  end if;

  if new.status is distinct from old.status then
    if old.status in ('completed','cancelled') then
      raise exception 'terminal appointment status cannot be changed' using errcode='23514';
    end if;
    if new.status='completed' and not financial_rpc then
      raise exception 'use the financial completion operation' using errcode='23514';
    end if;
    if (old.status='scheduled' and new.status not in ('confirmed','in_service','completed','cancelled','no_show')) or
       (old.status='confirmed' and new.status not in ('in_service','completed','cancelled','no_show')) or
       (old.status='in_service' and new.status not in ('completed','cancelled','no_show')) or
       old.status not in ('scheduled','confirmed','in_service') then
      raise exception 'invalid appointment status transition' using errcode='23514';
    end if;
  end if;

  if old.status='completed' and not correction_rpc and not (
    financial_rpc and new.status='completed'
    and new.kind is not distinct from old.kind
    and new.client_id is not distinct from old.client_id
    and new.procedure_id is not distinct from old.procedure_id
    and new.title is not distinct from old.title
    and new.starts_at is not distinct from old.starts_at
    and new.ends_at is not distinct from old.ends_at
    and new.notes is not distinct from old.notes
    and new.amount_cents is not distinct from old.amount_cents
    and new.discount_cents is not distinct from old.discount_cents
    and new.financial_notes is not distinct from old.financial_notes
    and new.cancellation_reason is not distinct from old.cancellation_reason
    and new.created_at is not distinct from old.created_at
  ) then
    raise exception 'completed appointment history is immutable' using errcode='23514';
  end if;
  if new.status='cancelled' and nullif(trim(new.cancellation_reason),'') is null then
    raise exception 'cancellation reason is required' using errcode='23514';
  end if;
  if (new.discount_cents is distinct from old.discount_cents or
      new.payment_method is distinct from old.payment_method or
      new.paid is distinct from old.paid or
      new.financial_notes is distinct from old.financial_notes) and not financial_rpc and not correction_rpc then
    raise exception 'use the financial operation for payment changes' using errcode='23514';
  end if;
  if correction_rpc then

    if not exists (
        select 1
        from private.agenda_correction_context c
        where c.transaction_id = txid_current()
          and c.backend_pid = pg_backend_pid()
          and c.entry_id = old.id
          and c.authorized_user = auth.uid()
          and c.expected_revision = old.revision
          and c.expected_net_cents =
              new.amount_cents::bigint - new.discount_cents
          and c.expected_received_cents = (
              select coalesce(sum(p.amount_cents),0)
              from public.appointment_payments p
              where p.entry_id = old.id
          )
          and (
              c.adjustment_confirmed
              or (
                  new.amount_cents is not distinct from old.amount_cents
                  and new.discount_cents is not distinct from old.discount_cents
                  and new.client_id is not distinct from old.client_id
                  and new.starts_at is not distinct from old.starts_at
                  and new.ends_at is not distinct from old.ends_at
                  and not exists (
                      select 1
                      from public.daily_closings d
                      where d.closing_date in (target_day,old_day)
                  )
              )
          )
    ) then
        raise exception 'Correction authorization mismatch'
            using errcode='23514';
    end if;

    if new.discount_cents < 0
       or new.discount_cents > new.amount_cents
    then
        raise exception 'Invalid corrected discount'
            using errcode='23514';
    end if;

    if new.paid is distinct from (
        (
            select coalesce(sum(p.amount_cents),0)
            from public.appointment_payments p
            where p.entry_id = old.id
        ) >= new.amount_cents::bigint - new.discount_cents
    ) then
        raise exception 'Incorrect corrected payment status'
            using errcode='23514';
    end if;

  end if;

  if not correction_rpc and new.amount_cents < coalesce((select sum(amount_cents) from public.appointment_payments where entry_id=old.id),0)+new.discount_cents then
    raise exception 'appointment amount cannot fall below recorded payments and discount' using errcode='23514';
  end if;
  return new;
end $$;
revoke all on function public.agenda_guard_entry_update() from public, anon, authenticated;

create or replace function public.agenda_correct_completed(
    p_entry_id uuid,
    p_expected_revision bigint,
    p_operation_id uuid,
    p_client_id uuid,
    p_starts_at timestamptz,
    p_selection jsonb,
    p_expected_amount_cents integer,
    p_expected_duration_minutes integer,
    p_discount_cents integer,
    p_expected_received_cents bigint,
    p_reason text,
    p_confirm_adjustment boolean,
    p_notes text default null
)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
    v_old public.calendar_entries%rowtype;
    v_new public.calendar_entries%rowtype;
    v_prepared jsonb;
    v_request jsonb;
    v_response jsonb;
    v_existing public.appointment_corrections%rowtype;
    v_item jsonb;
    v_before jsonb;
    v_after jsonb;
    v_original_items jsonb;
    v_amount integer;
    v_duration integer;
    v_title text;
    v_received bigint;
    v_net bigint;
    v_old_day date;
    v_new_day date;
    v_old_closed boolean;
    v_new_closed boolean;
begin

    if public.is_agenda_admin() is distinct from true then
        raise exception 'Access denied'
            using errcode = '42501';
    end if;

    if p_entry_id is null
       or p_operation_id is null
       or p_expected_revision is null
       or p_expected_revision < 0
       or p_client_id is null
       or p_starts_at is null
       or not isfinite(p_starts_at)
       or p_expected_amount_cents is null
       or p_expected_duration_minutes is null
       or p_discount_cents is null
       or p_expected_received_cents is null
       or p_expected_received_cents < 0
       or p_confirm_adjustment is null
       or p_reason is null
       or length(btrim(p_reason)) not between 1 and 1000
       or length(coalesce(p_notes, '')) > 3000
    then
        raise exception 'Invalid correction request'
            using errcode = '22023';
    end if;

    v_request := jsonb_build_object(
        'entry_id', p_entry_id,
        'expected_revision', p_expected_revision,
        'operation_id', p_operation_id,
        'client_id', p_client_id,
        'starts_at_epoch', extract(epoch from p_starts_at),
        'selection', p_selection,
        'expected_amount_cents', p_expected_amount_cents,
        'expected_duration_minutes', p_expected_duration_minutes,
        'discount_cents', p_discount_cents,
        'expected_received_cents', p_expected_received_cents,
        'reason', btrim(p_reason),
        'confirm_adjustment', p_confirm_adjustment,
        'notes', nullif(trim(p_notes), '')
    );

    perform pg_advisory_xact_lock(
        hashtextextended(
            'agenda-correction-' || p_operation_id::text,
            0
        )
    );

    select *
    into v_existing
    from public.appointment_corrections
    where operation_id = p_operation_id;

    if found then

        if v_existing.corrected_by is distinct from auth.uid()
           or v_existing.entry_id is distinct from p_entry_id
           or v_existing.request_data is distinct from v_request
           or v_existing.response_data is null
        then
            raise exception 'Operation identifier already used'
                using errcode = '23505';
        end if;

        return v_existing.response_data ||
            jsonb_build_object('duplicate', true);

    end if;

    v_old := private.agenda_lock_revision(
        p_entry_id,
        p_expected_revision
    );

    if v_old.kind <> 'appointment'
       or v_old.status <> 'completed'
    then
        raise exception 'Only completed appointments can be corrected'
            using errcode = '23514';
    end if;

    if exists (
        select 1
        from public.appointment_corrections
        where operation_id = p_operation_id
    ) then
        raise exception 'Correction operation already registered'
            using errcode = '23505';
    end if;

    v_old_day := (
        v_old.starts_at at time zone 'America/Sao_Paulo'
    )::date;

    v_new_day := (
        p_starts_at at time zone 'America/Sao_Paulo'
    )::date;

    perform pg_advisory_xact_lock(
        hashtextextended(
            'agenda-close-' ||
            least(v_old_day, v_new_day)::text, 0
        )
    );

    perform pg_advisory_xact_lock(
        hashtextextended(
            'agenda-close-' ||
            greatest(v_old_day, v_new_day)::text, 0
        )
    );

    select exists (
        select 1
        from public.daily_closings
        where closing_date = v_old_day
    ) into v_old_closed;

    select exists (
        select 1
        from public.daily_closings
        where closing_date = v_new_day
    ) into v_new_closed;

    perform c.id
    from public.clients c
    where c.id = p_client_id
      and (c.active or c.id = v_old.client_id)
    for share;

    if not found then
        raise exception 'Client unavailable'
            using errcode = '23514';
    end if;

    v_prepared := private.agenda_prepare_items(
        p_entry_id,
        p_expected_revision,
        p_selection
    );

    v_amount :=
        (v_prepared ->> 'amount_cents')::integer;

    v_duration :=
        (v_prepared ->> 'duration_minutes')::integer;

    if v_amount is distinct from p_expected_amount_cents
       or v_duration is distinct from
          p_expected_duration_minutes
    then
        raise exception 'Appointment totals changed'
            using errcode = '40001';
    end if;

    if p_discount_cents < 0
       or p_discount_cents > v_amount
    then
        raise exception 'Invalid discount'
            using errcode = '23514';
    end if;

    v_net := v_amount::bigint - p_discount_cents;

    select coalesce(sum(amount_cents), 0)
    into v_received
    from public.appointment_payments
    where entry_id = p_entry_id;

    if v_received is distinct from
       p_expected_received_cents
    then
        raise exception 'Payments changed; review correction'
            using errcode = '40001';
    end if;

    if v_net < v_received
       and p_confirm_adjustment is distinct from true
    then
        raise exception 'Credit confirmation required'
            using errcode = '23514';
    end if;

    if (
        v_old_closed
        or v_new_closed
        or v_amount is distinct from v_old.amount_cents
        or p_discount_cents is distinct from v_old.discount_cents
        or p_client_id is distinct from v_old.client_id
        or p_starts_at is distinct from v_old.starts_at
        or (
            p_starts_at + make_interval(mins => v_duration)
        ) is distinct from v_old.ends_at
    ) and p_confirm_adjustment is distinct from true
    then
        raise exception 'Additional confirmation required'
            using errcode = '23514';
    end if;

    select jsonb_build_object(
        'entry', to_jsonb(v_old),
        'items', coalesce(
            jsonb_agg(to_jsonb(h) order by h.position),
            '[]'::jsonb
        )
    )
    into v_before
    from public.agenda_get_appointment_items(p_entry_id) h;

    select coalesce(
        jsonb_object_agg(
            i.id::text,
            to_jsonb(i.created_at)
        ),
        '{}'::jsonb
    )
    into v_original_items
    from public.appointment_items i
    where i.entry_id = p_entry_id;

    select left(
        string_agg(
            j.value ->> 'procedure_name',
            ' + ' order by j.ordinality
        ), 160
    )
    into v_title
    from jsonb_array_elements(
        v_prepared -> 'items'
    ) with ordinality as j(value, ordinality);

    insert into private.agenda_correction_context (
        transaction_id,
        backend_pid,
        entry_id,
        operation_id,
        authorized_user,
        expected_revision,
        adjustment_confirmed,
        expected_received_cents,
        expected_net_cents
    )
    values (
        txid_current(),
        pg_backend_pid(),
        p_entry_id,
        p_operation_id,
        auth.uid(),
        p_expected_revision,
        p_confirm_adjustment,
        v_received,
        v_net
    );

    insert into private.agenda_write_context (
        transaction_id,
        backend_pid,
        entry_id,
        authorized_user,
        operation,
        expected_revision
    )
    values (
        txid_current(),
        pg_backend_pid(),
        p_entry_id,
        auth.uid(),
        'correction',
        p_expected_revision
    );

    update public.calendar_entries
    set
        client_id = p_client_id,
        procedure_id = (
            v_prepared -> 'items' -> 0 ->> 'procedure_id'
        )::uuid,
        title = v_title,
        starts_at = p_starts_at,
        ends_at = p_starts_at +
            make_interval(mins => v_duration),
        amount_cents = v_amount,
        discount_cents = p_discount_cents,
        paid = (v_received >= v_net),
        notes = nullif(trim(p_notes), ''),
        items_version = 1
    where id = p_entry_id
    returning * into v_new;

    if v_new.status <> 'completed'
       or v_new.revision <> p_expected_revision + 1
    then
        raise exception 'Correction integrity failure'
            using errcode = '23514';
    end if;

    delete from public.appointment_items
    where entry_id = p_entry_id;

    for v_item in
        select value
        from jsonb_array_elements(v_prepared -> 'items')
    loop

        insert into public.appointment_items (
            id,
            entry_id,
            procedure_id,
            position,
            procedure_name,
            duration_minutes,
            price_cents,
            created_at
        )
        values (
            coalesce(
                (v_item ->> 'item_id')::uuid,
                gen_random_uuid()
            ),
            p_entry_id,
            (v_item ->> 'procedure_id')::uuid,
            (v_item ->> 'position')::integer,
            v_item ->> 'procedure_name',
            (v_item ->> 'duration_minutes')::integer,
            (v_item ->> 'price_cents')::integer,
            coalesce(
                (
                    v_original_items ->>
                    (v_item ->> 'item_id')
                )::timestamptz,
                clock_timestamp()
            )
        );

    end loop;

    perform private.agenda_check_items_integrity(
        p_entry_id
    );

    select jsonb_build_object(
        'entry', to_jsonb(v_new),
        'items', coalesce(
            jsonb_agg(to_jsonb(i) order by i.position),
            '[]'::jsonb
        )
    )
    into v_after
    from public.appointment_items i
    where i.entry_id = p_entry_id;

    v_response := jsonb_build_object(
        'entry_id', p_entry_id,
        'operation_id', p_operation_id,
        'revision', v_new.revision,
        'status', v_new.status,
        'amount_cents', v_amount,
        'discount_cents', p_discount_cents,
        'net_cents', v_net,
        'received_cents', v_received,
        'pending_cents', greatest(v_net - v_received, 0),
        'credit_cents', greatest(v_received - v_net, 0),
        'paid', v_new.paid,
        'duplicate', false
    );

    insert into public.appointment_corrections (
        operation_id,
        entry_id,
        revision_before,
        revision_after,
        corrected_by,
        reason,
        before_data,
        after_data,
        original_day,
        corrected_day,
        original_day_closed,
        corrected_day_closed,
        previous_net_cents,
        corrected_net_cents,
        received_cents,
        adjustment_confirmed,
        request_data,
        response_data
    )
    values (
        p_operation_id,
        p_entry_id,
        v_old.revision,
        v_new.revision,
        auth.uid(),
        btrim(p_reason),
        v_before,
        v_after,
        v_old_day,
        v_new_day,
        v_old_closed,
        v_new_closed,
        v_old.amount_cents::bigint - v_old.discount_cents,
        v_net,
        v_received,
        p_confirm_adjustment,
        v_request,
        v_response
    );

    delete from private.agenda_write_context
    where transaction_id = txid_current()
      and backend_pid = pg_backend_pid()
      and entry_id = p_entry_id
      and authorized_user = auth.uid()
      and operation = 'correction';

    if not found then
        raise exception 'Missing write context'
            using errcode = '23514';
    end if;

    delete from private.agenda_correction_context
    where transaction_id = txid_current()
      and backend_pid = pg_backend_pid()
      and entry_id = p_entry_id
      and operation_id = p_operation_id
      and authorized_user = auth.uid();

    if not found then
        raise exception 'Missing correction context'
            using errcode = '23514';
    end if;

    return v_response;

end;
$$;

revoke all on function public.agenda_correct_completed(
    uuid, bigint, uuid, uuid, timestamptz,
    jsonb, integer, integer, integer, bigint,
    text, boolean, text
) from public, anon, authenticated;

grant execute on function public.agenda_correct_completed(
    uuid, bigint, uuid, uuid, timestamptz,
    jsonb, integer, integer, integer, bigint,
    text, boolean, text
) to authenticated;

create function public.agenda_get_financial_balance(
    p_entry_id uuid
)
returns jsonb
language plpgsql
stable
security invoker
set search_path = ''
as $$
declare
    v_entry public.calendar_entries%rowtype;
    v_received bigint;
    v_net bigint;
begin

    if public.is_agenda_admin() is distinct from true then
        raise exception 'Access denied'
            using errcode = '42501';
    end if;

    select *
    into v_entry
    from public.calendar_entries
    where id = p_entry_id
      and kind = 'appointment';

    if not found then
        raise exception 'Appointment not found'
            using errcode = 'P0002';
    end if;

    select coalesce(sum(amount_cents), 0)
    into v_received
    from public.appointment_payments
    where entry_id = p_entry_id;

    v_net := greatest(
        v_entry.amount_cents::bigint -
        v_entry.discount_cents,
        0
    );

    return jsonb_build_object(
        'entry_id', v_entry.id,
        'revision', v_entry.revision,
        'status', v_entry.status,
        'amount_cents', v_entry.amount_cents,
        'discount_cents', v_entry.discount_cents,
        'net_cents', v_net,
        'received_cents', v_received,
        'pending_cents', greatest(v_net - v_received, 0),
        'credit_cents', greatest(v_received - v_net, 0),
        'paid', v_entry.paid
    );

end;
$$;

revoke all on function
    public.agenda_get_financial_balance(uuid)
    from public, anon, authenticated;

grant execute on function
    public.agenda_get_financial_balance(uuid)
    to authenticated;

-- Componente: 23_integridade_fechamentos.sql
-- SHA256: 8b6acf8ba8f2ef30b18ff8faaf95239f0854001d2a9c38bc7130de488bf7ff42
create or replace function public.agenda_close_day_internal(p_date date,p_skip_pending boolean default false,p_is_automatic boolean default false)
returns jsonb language plpgsql security definer set search_path = '' as $$
declare snapshot_value jsonb; finish time;
begin
  if p_date is null then raise exception 'closing date is required' using errcode='22023'; end if;
  perform pg_advisory_xact_lock(hashtextextended('agenda-close-'||p_date::text,0));
  select closing_time into finish from public.agenda_settings where id=true;
  if not found or finish is null then raise exception 'daily closing settings are not configured' using errcode='23514'; end if;
  if p_date>(now() at time zone 'America/Sao_Paulo')::date or
     (p_date=(now() at time zone 'America/Sao_Paulo')::date and (now() at time zone 'America/Sao_Paulo')::time<finish) then
    raise exception 'daily closing time has not arrived' using errcode='23514';
  end if;
  if exists(select 1 from public.daily_closings where closing_date=p_date) then
    if p_skip_pending then return null; end if;
    raise exception 'day already closed' using errcode='23505';
  end if;
  if exists(select 1 from public.calendar_entries e where e.kind='appointment'
    and (e.starts_at at time zone 'America/Sao_Paulo')::date=p_date
    and e.status in ('scheduled','confirmed','in_service')) then
    if p_skip_pending then return null; end if;
    raise exception 'appointments require review before closing' using errcode='23514';
  end if;
  select jsonb_build_object(
    'closing_date',p_date,
    'completed',count(*) filter(where e.status='completed'),
    'cancelled',count(*) filter(where e.status='cancelled'),
    'no_show',count(*) filter(where e.status='no_show'),
    'awaiting_review',count(*) filter(where e.status in ('scheduled','confirmed','in_service')),
    'received_cents',coalesce(sum(pay.known_total),0),
    'legacy_received_cents',coalesce(sum(pay.legacy_total),0),
    'pending_cents',coalesce(sum(greatest(e.amount_cents::bigint-e.discount_cents-pay.all_total,0)) filter(where e.status='completed'),0),
    'by_method',coalesce((select jsonb_object_agg(q.method,q.total) from (
      select method,sum(amount_cents) total from public.appointment_payments
      where entry_id in (select id from public.calendar_entries where kind='appointment'
        and (starts_at at time zone 'America/Sao_Paulo')::date=p_date)
      group by method) q),'{}'::jsonb)
  ) into snapshot_value
  from public.calendar_entries e
  left join lateral (
    select coalesce(sum(amount_cents) filter(where not received_at_is_estimated),0) known_total,
      coalesce(sum(amount_cents) filter(where received_at_is_estimated),0) legacy_total,
      coalesce(sum(amount_cents),0) all_total
    from public.appointment_payments where entry_id=e.id
  ) pay on true
  where e.kind='appointment' and (e.starts_at at time zone 'America/Sao_Paulo')::date=p_date;
  insert into public.daily_closings(closing_date,snapshot,closed_by,closed_by_system)
  values(p_date,coalesce(snapshot_value,'{}'::jsonb),case when p_is_automatic then null else auth.uid() end,p_is_automatic);
  return snapshot_value;
end $$;

create function public.agenda_financial_adjustments(
    p_start date,
    p_end date
)
returns jsonb
language plpgsql
stable
security invoker
set search_path = ''
as $$
declare
    v_result jsonb;
begin

    if public.is_agenda_admin() is distinct from true then
        raise exception 'Access denied'
            using errcode = '42501';
    end if;

    if p_start is null
       or p_end is null
       or not isfinite(p_start)
       or not isfinite(p_end)
       or p_end < p_start
       or p_end - p_start > 366
    then
        raise exception 'Invalid report period'
            using errcode = '22023';
    end if;

    with balances as (
        select
            e.id,
            e.amount_cents::bigint -
                e.discount_cents as net_cents,
            coalesce(
                (
                    select sum(p.amount_cents)
                    from public.appointment_payments p
                    where p.entry_id = e.id
                ),
                0
            ) as received_cents
        from public.calendar_entries e
        where e.kind = 'appointment'
          and e.status = 'completed'
          and (
              e.starts_at at time zone 'America/Sao_Paulo'
          )::date between p_start and p_end
    )
    select jsonb_build_object(
        'start_date', p_start,
        'end_date', p_end,
        'completed_count', count(*),
        'net_cents', coalesce(sum(net_cents), 0),
        'received_cents', coalesce(sum(received_cents), 0),
        'pending_cents', coalesce(
            sum(greatest(net_cents-received_cents,0)), 0
        ),
        'credit_cents', coalesce(
            sum(greatest(received_cents-net_cents,0)), 0
        ),
        'credit_count', count(*) filter (
            where received_cents > net_cents
        ),
        'pending_count', count(*) filter (
            where net_cents > received_cents
        )
    )
    into v_result
    from balances;

    return v_result;

end;
$$;

revoke all on function
    public.agenda_financial_adjustments(date,date)
    from public, anon, authenticated;

grant execute on function
    public.agenda_financial_adjustments(date,date)
    to authenticated;

-- Componente: 24_protecao_complementar.sql
-- SHA256: c205f58c53e34b1942e5b6f3c94b12bc9440e8e6f509d0f4f9c1a981b024ca05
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

-- Componente: 25_personalizacao_procedimentos.sql
-- SHA256: def51450ad1b1b09c6ae49fa9fa9ff38a1d88dbff80600223cf5b98433156417
create or replace function private.agenda_prepare_items(
    p_entry_id uuid,
    p_expected_revision bigint,
    p_selection jsonb
)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
    v_historical jsonb := '[]'::jsonb;
    v_result jsonb := '[]'::jsonb;
    v_used integer[] := array[]::integer[];
    v_selection jsonb;
    v_item jsonb;
    v_source text;
    v_position integer;
    v_procedure uuid;
    v_new_ids uuid[];
    v_minutes bigint := 0;
    v_cents bigint := 0;
    v_index integer := 0;
begin

    if public.is_agenda_admin() is distinct from true then
        raise exception 'Access denied'
            using errcode = '42501';
    end if;

    if jsonb_typeof(p_selection) is distinct from 'array' then
        raise exception 'Invalid item selection'
            using errcode = '22023';
    end if;

    if jsonb_array_length(p_selection) not between 1 and 20 then
        raise exception 'Invalid number of items'
            using errcode = '22023';
    end if;

    if p_entry_id is not null then

        select coalesce(
            jsonb_agg(to_jsonb(h) order by h.position),
            '[]'::jsonb
        )
        into v_historical
        from private.agenda_historical_items(
            p_entry_id,
            p_expected_revision
        ) h;

    elsif p_expected_revision is not null then

        raise exception 'Unexpected revision'
            using errcode = '22023';

    end if;

    for v_selection in
        select value
        from jsonb_array_elements(p_selection)
    loop

        if jsonb_typeof(v_selection) <> 'object' then
            raise exception 'Invalid item'
                using errcode = '22023';
        end if;

        if v_selection ? 'price_cents' then

            if jsonb_typeof(
                v_selection -> 'price_cents'
            ) is distinct from 'number'
               or coalesce(
                   v_selection ->> 'price_cents', ''
               ) !~ '^(0|[1-9][0-9]{0,8})$'
            then
                raise exception 'Invalid custom price'
                    using errcode = '22023';
            end if;

            if (v_selection ->> 'price_cents')::bigint
                not between 0 and 100000000
            then
                raise exception 'Custom price exceeds limits'
                    using errcode = '23514';
            end if;

        end if;

        if v_selection ? 'duration_minutes' then

            if jsonb_typeof(
                v_selection -> 'duration_minutes'
            ) is distinct from 'number'
               or coalesce(
                   v_selection ->> 'duration_minutes', ''
               ) !~ '^[1-9][0-9]{0,2}$'
            then
                raise exception 'Invalid custom duration'
                    using errcode = '22023';
            end if;

            if (v_selection ->> 'duration_minutes')::integer
                not between 5 and 720
            then
                raise exception 'Custom duration exceeds limits'
                    using errcode = '23514';
            end if;

        end if;

        v_source := v_selection ->> 'source';

        if v_source = 'historical' then

            if (v_selection - 'source' - 'position' - 'price_cents' - 'duration_minutes')
                <> '{}'::jsonb
               or jsonb_typeof(v_selection -> 'position')
                   is distinct from 'number'
               or coalesce(v_selection ->> 'position', '')
                   !~ '^([1-9]|1[0-9]|20)$'
            then
                raise exception 'Invalid historical reference'
                    using errcode = '22023';
            end if;

        elsif v_source = 'catalog' then

            if (v_selection - 'source' - 'procedure_id' - 'price_cents' - 'duration_minutes')
                <> '{}'::jsonb
               or jsonb_typeof(v_selection -> 'procedure_id')
                   is distinct from 'string'
            then
                raise exception 'Invalid catalog reference'
                    using errcode = '22023';
            end if;

            v_procedure :=
                (v_selection ->> 'procedure_id')::uuid;

        else

            raise exception 'Invalid item source'
                using errcode = '22023';

        end if;

    end loop;

    select array_agg(distinct
        (j.value ->> 'procedure_id')::uuid
    )
    into v_new_ids
    from jsonb_array_elements(p_selection) j
    where j.value ->> 'source' = 'catalog';

    perform p.id
    from public.procedures p
    where p.id = any(v_new_ids)
    order by p.id
    for share;

    for v_selection in
        select value
        from jsonb_array_elements(p_selection)
    loop

        v_index := v_index + 1;
        v_source := v_selection ->> 'source';
        v_item := null;

        if v_source = 'historical' then

            v_position :=
                (v_selection ->> 'position')::integer;

            if v_position = any(v_used) then
                raise exception 'Historical item duplicated'
                    using errcode = '23514';
            end if;

            select h.value
            into v_item
            from jsonb_array_elements(v_historical) h
            where (h.value ->> 'position')::integer
                = v_position;

            if not found then
                raise exception 'Historical item not found'
                    using errcode = '23514';
            end if;

            v_used := array_append(v_used, v_position);

        else

            v_procedure :=
                (v_selection ->> 'procedure_id')::uuid;

            select jsonb_build_object(
                'item_id', null,
                'procedure_id', c.procedure_id,
                'procedure_name', c.procedure_name,
                'duration_minutes', c.duration_minutes,
                'price_cents', c.price_cents,
                'legacy', false
            )
            into strict v_item
            from private.agenda_catalog_items(
                array[v_procedure]
            ) c;

        end if;

        if v_selection ? 'price_cents' then

            v_item := v_item || jsonb_build_object(
                'price_cents',
                (v_selection ->> 'price_cents')::integer
            );

        end if;

        if v_selection ? 'duration_minutes' then

            v_item := v_item || jsonb_build_object(
                'duration_minutes',
                (v_selection ->> 'duration_minutes')::integer
            );

        end if;

        v_item := v_item || jsonb_build_object(
            'position', v_index
        );

        v_minutes := v_minutes +
            (v_item ->> 'duration_minutes')::integer;

        v_cents := v_cents +
            (v_item ->> 'price_cents')::integer;

        v_result := v_result ||
            jsonb_build_array(v_item);

    end loop;

    if v_minutes not between 5 and 720
       or v_cents not between 0 and 100000000
    then
        raise exception 'Appointment totals exceed limits'
            using errcode = '23514';
    end if;

    return jsonb_build_object(
        'items', v_result,
        'duration_minutes', v_minutes,
        'amount_cents', v_cents
    );

end;
$$;

revoke all on function
    private.agenda_prepare_items(uuid, bigint, jsonb)
    from public, anon, authenticated;

-- Componente: 26_seguranca_pagamentos.sql
-- SHA256: 0bfcf1a97362d04624ad3111b7e70788a356b225122eaa40261a4260672fa184
create table private.agenda_payment_requests (
    operation_id uuid primary key
        references public.appointment_payment_batches(id)
        on delete restrict,

    entry_id uuid not null
        references public.calendar_entries(id)
        on delete restrict,

    authorized_user uuid not null,

    request_data jsonb not null
        check (jsonb_typeof(request_data) = 'object'),

    response_data jsonb not null
        check (jsonb_typeof(response_data) = 'object'),

    created_at timestamptz not null
        default clock_timestamp()
);

alter table private.agenda_payment_requests
    enable row level security;

revoke all on private.agenda_payment_requests
    from public, anon, authenticated;


create function private.agenda_protect_payment_requests()
returns trigger
language plpgsql
security definer
set search_path = ''
as $$
begin

    raise exception 'Payment request history is immutable'
        using errcode = '23514';

end;
$$;

revoke all on function
    private.agenda_protect_payment_requests()
    from public, anon, authenticated;

create trigger agenda_payment_requests_immutable
before update or delete
on private.agenda_payment_requests
for each row
execute function private.agenda_protect_payment_requests();


create function public.agenda_record_payments_v11(
    p_entry_id uuid,
    p_expected_revision bigint,
    p_operation_id uuid,
    p_payments jsonb,
    p_expected_received_cents bigint,
    p_discount_cents integer default 0,
    p_notes text default null,
    p_finalize boolean default false
)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
    v_entry public.calendar_entries%rowtype;
    v_existing private.agenda_payment_requests%rowtype;
    v_request jsonb;
    v_response jsonb;
    v_received bigint;
    v_item jsonb;
    v_balance jsonb;
begin

    if public.is_agenda_admin() is distinct from true
       or auth.uid() is null
    then
        raise exception 'Access denied'
            using errcode = '42501';
    end if;

    if p_entry_id is null
       or p_operation_id is null
       or p_expected_revision is null
       or p_expected_revision < 0
       or p_expected_received_cents is null
       or p_expected_received_cents < 0
       or p_discount_cents is null
       or p_discount_cents < 0
       or p_finalize is null
       or char_length(coalesce(p_notes,'')) > 1000
       or jsonb_typeof(p_payments)
           is distinct from 'array'
    then
        raise exception 'Invalid payment request'
            using errcode = '22023';
    end if;

    if jsonb_array_length(p_payments) > 20 then
        raise exception 'Too many payment parts'
            using errcode = '22023';
    end if;

    for v_item in
        select value
        from jsonb_array_elements(p_payments)
    loop

        if jsonb_typeof(v_item)
            is distinct from 'object'
        then
            raise exception 'Invalid payment part'
                using errcode = '22023';
        end if;

        if (v_item - 'method' - 'amount_cents')
               <> '{}'::jsonb
           or jsonb_typeof(v_item -> 'method')
               is distinct from 'string'
           or coalesce(v_item ->> 'method','')
               not in ('pix','cash','debit','credit')
           or jsonb_typeof(v_item -> 'amount_cents')
               is distinct from 'number'
           or coalesce(v_item ->> 'amount_cents','')
               !~ '^[1-9][0-9]{0,8}$'
        then
            raise exception 'Invalid payment fields'
                using errcode = '22023';
        end if;

        if (v_item ->> 'amount_cents')::bigint
            not between 1 and 100000000
        then
            raise exception 'Invalid payment amount'
                using errcode = '23514';
        end if;

    end loop;

    v_request := jsonb_build_object(
        'entry_id', p_entry_id,
        'expected_revision', p_expected_revision,
        'operation_id', p_operation_id,
        'payments', p_payments,
        'expected_received_cents',
            p_expected_received_cents,
        'discount_cents', p_discount_cents,
        'notes', nullif(btrim(p_notes),''),
        'finalize', p_finalize
    );

    perform pg_advisory_xact_lock(
        hashtextextended(
            'agenda-payment-' ||
            p_operation_id::text,
            0
        )
    );

    select *
    into v_existing
    from private.agenda_payment_requests
    where operation_id = p_operation_id;

    if found then

        if v_existing.authorized_user
               is distinct from auth.uid()
           or v_existing.entry_id
               is distinct from p_entry_id
           or v_existing.request_data
               is distinct from v_request
        then
            raise exception 'Payment operation already used'
                using errcode = '23505';
        end if;

        return v_existing.response_data ||
            jsonb_build_object('duplicate',true);

    end if;

    v_entry := private.agenda_lock_revision(
        p_entry_id,
        p_expected_revision
    );

    if v_entry.kind <> 'appointment' then
        raise exception 'Invalid appointment'
            using errcode = '23514';
    end if;

    if exists (
        select 1
        from public.appointment_payment_batches
        where id = p_operation_id
    ) then
        raise exception 'Payment identifier already registered'
            using errcode = '23505';
    end if;

    select coalesce(sum(amount_cents),0)
    into v_received
    from public.appointment_payments
    where entry_id = p_entry_id;

    if v_received is distinct from
        p_expected_received_cents
    then
        raise exception 'Payments changed; review operation'
            using errcode = '40001';
    end if;

    if not p_finalize
       and p_discount_cents is distinct from
           v_entry.discount_cents
    then
        raise exception 'Discount requires separate correction'
            using errcode = '23514';
    end if;

    v_response := public.agenda_record_payments(
        p_entry_id,
        p_operation_id,
        p_payments,
        p_discount_cents,
        nullif(btrim(p_notes),''),
        p_finalize
    );

    if (v_response ->> 'duplicate')::boolean
        is distinct from false
    then
        raise exception 'Unexpected duplicate payment'
            using errcode = '23505';
    end if;

    v_balance := public.agenda_get_financial_balance(
        p_entry_id
    );

    v_response := v_response ||
        v_balance ||
        jsonb_build_object(
            'operation_id', p_operation_id,
            'duplicate', false
        );

    insert into private.agenda_payment_requests (
        operation_id,
        entry_id,
        authorized_user,
        request_data,
        response_data
    )
    values (
        p_operation_id,
        p_entry_id,
        auth.uid(),
        v_request,
        v_response
    );

    return v_response;

end;
$$;

revoke all on function
    public.agenda_record_payments_v11(
        uuid,bigint,uuid,jsonb,bigint,
        integer,text,boolean
    )
    from public, anon, authenticated;

grant execute on function
    public.agenda_record_payments_v11(
        uuid,bigint,uuid,jsonb,bigint,
        integer,text,boolean
    )
    to authenticated;

-- Componente: 27_permissoes_restritas.sql
-- SHA256: f15c0faed42e67449d315405658e187128890522d310c42d82265d620c4347c3
revoke all on schema private
    from public, anon, authenticated;

revoke all on all tables in schema private
    from public, anon, authenticated;

revoke all on all functions in schema private
    from public, anon, authenticated;


revoke execute on function
    public.agenda_record_payments(
        uuid,uuid,jsonb,integer,text,boolean
    )
    from public, anon, authenticated;


revoke insert, update, delete, truncate
    on public.appointment_payments,
       public.appointment_payment_batches,
       public.appointment_items,
       public.appointment_corrections,
       public.daily_closings
    from public, anon, authenticated;


revoke delete, truncate
    on public.clients,
       public.procedures,
       public.agenda_settings
    from public, anon, authenticated;


revoke update on public.clients
    from public, anon, authenticated;

grant update (
    name,
    phone,
    notes,
    active
)
on public.clients
to authenticated;


revoke update on public.procedures
    from public, anon, authenticated;

grant update (
    name,
    duration_minutes,
    price_cents,
    color,
    active
)
on public.procedures
to authenticated;


revoke update on public.agenda_settings
    from public, anon, authenticated;

grant update (
    establishment_name,
    closing_time,
    updated_at
)
on public.agenda_settings
to authenticated;


revoke update on public.message_templates
    from public, anon, authenticated;

grant update (
    label,
    body,
    updated_at
)
on public.message_templates
to authenticated;


revoke truncate on public.calendar_entries,
    public.message_templates
    from public, anon, authenticated;

-- Componente: 28_controle_agenda.sql
-- SHA256: 95efe56fd42358faf6aa886650708ba25050237aa5c55d81f6deb579718b01f5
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

-- Componente: 29_revisao_operacoes.sql
-- SHA256: fe426c21fc54102624abb05548c742ce27d656e37ebf5055865aaf8eca27434e
-- A composição e os recebimentos vivem em tabelas filhas. O UPDATE da RPC
-- pode manter todos os campos do cabeçalho, mas a revisão deve avançar.
create or replace function private.agenda_increment_revision()
returns trigger language plpgsql security definer set search_path = ''
as $$
begin
    if tg_op = 'INSERT' then
        new.revision := 0;
        return new;
    end if;
    if new.revision is distinct from old.revision then
        raise exception 'Direct revision change forbidden' using errcode='23514';
    end if;
    if new is distinct from old
       or private.agenda_has_write_context(old.id, 'edit', old.revision)
       or private.agenda_has_write_context(old.id, 'correction', old.revision)
       or exists (
           select 1 from private.agenda_financial_context c
           join public.appointment_payments p on p.batch_id=c.operation_id
             and p.entry_id=c.entry_id
           where c.transaction_id=txid_current() and c.backend_pid=pg_backend_pid()
             and c.entry_id=old.id and c.authorized_user=auth.uid()
       )
    then
        new.revision := old.revision + 1;
    end if;
    return new;
end;
$$;
revoke all on function private.agenda_increment_revision() from public,anon,authenticated;

-- Componente: 30_lotes_idempotentes.sql
-- SHA256: d7853e599421c90f109a803d2aa4b7c22e5449cc008c8b5fed8f53c34b5400f5
-- Guardar apenas o resumo do pedido e o recibo, sem duplicar dados pessoais.
create table private.agenda_booking_requests (
    operation_id uuid primary key,
    actor uuid not null,
    fingerprint bytea not null,
    receipt jsonb not null,
    created_at timestamptz not null default clock_timestamp()
);
alter table private.agenda_booking_requests enable row level security;
revoke all on private.agenda_booking_requests from public,anon,authenticated;

create function public.agenda_book_batch(
    p_operation_id uuid, p_client_id uuid, p_appointments jsonb,
    p_name text default null, p_phone text default null
) returns jsonb language plpgsql security definer set search_path = ''
as $$
declare
    previous private.agenda_booking_requests%rowtype;
    fingerprint_value bytea;
    result jsonb;
begin
    if public.is_agenda_admin() is distinct from true or auth.uid() is null then
        raise exception 'Access denied' using errcode='42501';
    end if;
    if p_operation_id is null or p_client_id is null
       or jsonb_typeof(p_appointments) is distinct from 'array'
       or (p_name is null and p_phone is not null) then
        raise exception 'Invalid batch' using errcode='22023';
    end if;
    fingerprint_value := sha256(convert_to(
        jsonb_build_array(p_client_id,p_appointments,p_name,p_phone)::text,'UTF8'));
    perform pg_advisory_xact_lock(hashtextextended('agenda-book-'||p_operation_id::text,0));
    select * into previous from private.agenda_booking_requests where operation_id=p_operation_id;
    if found then
        if previous.actor is distinct from auth.uid() or previous.fingerprint <> fingerprint_value then
            raise exception 'Operation already used' using errcode='40001';
        end if;
        return previous.receipt || jsonb_build_object('duplicate',true);
    end if;
    if p_name is null then
        result := public.agenda_create_appointments(p_client_id,p_appointments);
    else
        result := public.agenda_create_client_appointments(
            p_client_id,p_name,p_phone,null,p_appointments)->'result';
    end if;
    result := jsonb_build_object('created_count',result->'created_count','duplicate',false);
    insert into private.agenda_booking_requests(operation_id,actor,fingerprint,receipt)
        values(p_operation_id,auth.uid(),fingerprint_value,result);
    return result;
end;
$$;
revoke all on function public.agenda_book_batch(uuid,uuid,jsonb,text,text) from public,anon,authenticated;
grant execute on function public.agenda_book_batch(uuid,uuid,jsonb,text,text) to authenticated;

commit;
