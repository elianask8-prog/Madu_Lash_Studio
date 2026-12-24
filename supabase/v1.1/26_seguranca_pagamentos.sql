begin;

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

commit;