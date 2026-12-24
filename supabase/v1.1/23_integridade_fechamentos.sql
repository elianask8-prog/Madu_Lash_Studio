begin;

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

commit;