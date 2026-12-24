begin;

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

commit;
