begin;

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

commit;