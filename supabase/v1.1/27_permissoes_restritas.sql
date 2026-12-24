begin;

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


commit;