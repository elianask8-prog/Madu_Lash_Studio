begin;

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

commit;