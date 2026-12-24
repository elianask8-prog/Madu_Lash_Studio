begin;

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
