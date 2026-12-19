-- Bloco 05. Dados fictícios; execute no SQL Editor. O ROLLBACK remove tudo.
begin;

do $$ begin
  if (select relrowsecurity from pg_class where oid='public.appointment_payments'::regclass) is distinct from true then raise exception 'RLS dos pagamentos desligado'; end if;
  if (select relrowsecurity from pg_class where oid='public.message_templates'::regclass) is distinct from true then raise exception 'RLS dos modelos desligado'; end if;
  if (select relrowsecurity from pg_class where oid='public.agenda_settings'::regclass) is distinct from true then raise exception 'RLS das configurações desligado'; end if;
  if (select relrowsecurity from pg_class where oid='public.daily_closings'::regclass) is distinct from true then raise exception 'RLS dos fechamentos desligado'; end if;
  if has_table_privilege('anon','public.appointment_payments','SELECT') is distinct from false then raise exception 'anon pode ler pagamentos'; end if;
  if has_table_privilege('anon','public.daily_closings','SELECT') is distinct from false then raise exception 'anon pode ler fechamentos'; end if;
  if has_table_privilege('authenticated','public.appointment_payments','INSERT') is distinct from false then raise exception 'cliente pode inserir pagamentos sem RPC'; end if;
  if has_function_privilege('authenticated','public.agenda_auto_close_due_days(date)','EXECUTE') is distinct from false then raise exception 'cliente pode executar fechamento automático'; end if;
  if has_function_privilege('anon','public.agenda_auto_close_due_days(date)','EXECUTE') is distinct from false then raise exception 'anon pode executar fechamento automático'; end if;
  if has_function_privilege('postgres','public.agenda_auto_close_due_days(date)','EXECUTE') is distinct from true then raise exception 'role postgres precisa executar o agendador'; end if;
end $$;

select set_config('request.jwt.claim.sub','f1000000-0000-4000-8000-000000000099',true);
select set_config('request.jwt.claims','{"sub":"f1000000-0000-4000-8000-000000000099","role":"authenticated"}',true);
set local role authenticated;
do $$ begin
  begin
    perform public.agenda_record_payments(null::uuid,null::uuid,'[]'::jsonb,0,null,false);
    raise exception 'usuário fora da allowlist executou recebimento';
  exception when insufficient_privilege then null;
  end;
end $$;
reset role;

insert into public.clients(id,name,phone) values
 ('f1000000-0000-4000-8000-000000000001','CLIENTE FICTÍCIA BLOCO 05','11999990000'),
 ('f1000000-0000-4000-8000-000000000002','CLIENTE ALTERNATIVA FICTÍCIA','11999990003');
insert into public.procedures(id,name,duration_minutes,price_cents,color) values
 ('f1000000-0000-4000-8000-000000000003','PROCEDIMENTO FICTÍCIO',60,8000,'#C07E83');
insert into public.calendar_entries(id,kind,client_id,title,starts_at,ends_at,status,amount_cents)
values
 ('f1000000-0000-4000-8000-000000000010','appointment','f1000000-0000-4000-8000-000000000001','Procedimento fictício',(((now() at time zone 'America/Sao_Paulo')::date-1)+time '10:00') at time zone 'America/Sao_Paulo',(((now() at time zone 'America/Sao_Paulo')::date-1)+time '11:00') at time zone 'America/Sao_Paulo','scheduled',8000),
 ('f1000000-0000-4000-8000-000000000020','appointment','f1000000-0000-4000-8000-000000000001','Atendimento cancelável',(((now() at time zone 'America/Sao_Paulo')::date-1)+time '12:00') at time zone 'America/Sao_Paulo',(((now() at time zone 'America/Sao_Paulo')::date-1)+time '13:00') at time zone 'America/Sao_Paulo','scheduled',4000),
 ('f1000000-0000-4000-8000-000000000030','appointment','f1000000-0000-4000-8000-000000000001','Fechamento fictício',(((now() at time zone 'America/Sao_Paulo')::date-1)+time '14:00') at time zone 'America/Sao_Paulo',(((now() at time zone 'America/Sao_Paulo')::date-1)+time '15:00') at time zone 'America/Sao_Paulo','scheduled',2500),
 ('f1000000-0000-4000-8000-000000000040','appointment','f1000000-0000-4000-8000-000000000001','Atendimento aguardando revisão',(((now() at time zone 'America/Sao_Paulo')::date-2)+time '14:00') at time zone 'America/Sao_Paulo',(((now() at time zone 'America/Sao_Paulo')::date-2)+time '15:00') at time zone 'America/Sao_Paulo','scheduled',1800);
update public.calendar_entries set procedure_id='f1000000-0000-4000-8000-000000000003' where id='f1000000-0000-4000-8000-000000000010';

select set_config('request.jwt.claim.sub','c2e9aae3-e02c-42b3-b6f6-a5c77044c2e8',true);
select set_config('request.jwt.claims','{"sub":"c2e9aae3-e02c-42b3-b6f6-a5c77044c2e8","role":"authenticated"}',true);
set local role authenticated;

do $$ begin
  begin
    update public.calendar_entries set status='completed' where id='f1000000-0000-4000-8000-000000000010';
    raise exception 'concluiu atendimento sem operação financeira';
  exception when check_violation then null;
  end;
  begin
    update public.calendar_entries set status='cancelled' where id='f1000000-0000-4000-8000-000000000020';
    raise exception 'cancelou sem motivo';
  exception when check_violation then null;
  end;
  begin
    delete from public.calendar_entries where id='f1000000-0000-4000-8000-000000000020';
    raise exception 'excluiu histórico de atendimento';
  exception when check_violation then null;
  end;
end $$;

select public.agenda_record_payments(
 'f1000000-0000-4000-8000-000000000010',
 'f1000000-0000-4000-8000-000000000101',
 '[{"method":"pix","amount_cents":3000}]'::jsonb,1000,'Pagamento fictício parcial',true
);
-- Repetir a mesma chave de operação precisa retornar sem criar outro recebimento.
select public.agenda_record_payments(
 'f1000000-0000-4000-8000-000000000010',
 'f1000000-0000-4000-8000-000000000101',
 '[{"method":"pix","amount_cents":3000}]'::jsonb,1000,'Pagamento fictício parcial',true
);
do $$ declare n integer; begin
  select count(*) into n from public.appointment_payments where entry_id='f1000000-0000-4000-8000-000000000010';
  if n is distinct from 1 then raise exception 'pagamento duplicado pela mesma operação'; end if;
end $$;
do $$ begin
  if (select paid from public.calendar_entries where id='f1000000-0000-4000-8000-000000000010') is distinct from false then raise exception 'atendimento parcial marcado como quitado ou nulo'; end if;
  begin
    perform public.agenda_record_payments('f1000000-0000-4000-8000-000000000010','f1000000-0000-4000-8000-000000000103','[{"method":"pix","amount_cents":4001}]'::jsonb,0,null,false);
    raise exception 'aceitou valor acima do saldo restante';
  exception when check_violation then null;
  end;
end $$;

do $$ declare n integer; begin
  select count(*) into n from public.appointment_payments
  where entry_id='f0900000-0000-4000-8000-000000000010' and method='legacy' and amount_cents=4321;
  if n is distinct from 1 then raise exception 'recebimento legado não foi importado uma única vez'; end if;
  if (select payment_method from public.calendar_entries where id='f0900000-0000-4000-8000-000000000010') is distinct from 'legacy' then
    raise exception 'método legacy incompatível com payment_method';
  end if;
end $$;

do $$ begin
  begin update public.agenda_settings set id=false where id=true; raise exception 'aceitou remover a configuração singleton';
  exception when check_violation then null; end;
  begin delete from public.agenda_settings where id=true; raise exception 'aceitou excluir configuração obrigatória';
  exception when check_violation then null; end;
  if not exists(select 1 from public.agenda_settings where id=true and closing_time='20:00') then
    raise exception 'configuração obrigatória foi perdida';
  end if;
end $$;

do $$ begin
  begin update public.calendar_entries set amount_cents=8500 where id='f1000000-0000-4000-8000-000000000010'; raise exception 'alterou valor após conclusão';
  exception when check_violation then null; end;
  begin update public.calendar_entries set client_id='f1000000-0000-4000-8000-000000000002' where id='f1000000-0000-4000-8000-000000000010'; raise exception 'alterou cliente após conclusão';
  exception when check_violation then null; end;
  begin update public.calendar_entries set procedure_id=null where id='f1000000-0000-4000-8000-000000000010'; raise exception 'alterou procedimento após conclusão';
  exception when check_violation then null; end;
  begin update public.calendar_entries set status='no_show' where id='f1000000-0000-4000-8000-000000000010'; raise exception 'alterou status após conclusão';
  exception when check_violation then null; end;
end $$;

update public.calendar_entries set status='cancelled',cancellation_reason='Motivo fictício de teste' where id='f1000000-0000-4000-8000-000000000020';
insert into public.calendar_entries(id,kind,client_id,title,starts_at,ends_at,status,amount_cents)
values ('f1000000-0000-4000-8000-000000000021','appointment','f1000000-0000-4000-8000-000000000001','Horário liberado fictício',(((now() at time zone 'America/Sao_Paulo')::date-1)+time '12:15') at time zone 'America/Sao_Paulo',(((now() at time zone 'America/Sao_Paulo')::date-1)+time '12:45') at time zone 'America/Sao_Paulo','scheduled',2000);
update public.calendar_entries set status='no_show' where id='f1000000-0000-4000-8000-000000000021';
update public.calendar_entries set status='no_show' where id='f1000000-0000-4000-8000-000000000030';
update public.agenda_settings set closing_time='00:00' where id=true;
reset role;
select public.agenda_auto_close_due_days((now() at time zone 'America/Sao_Paulo')::date-1);
set local role authenticated;
do $$ declare snapshot_value jsonb; begin
  select snapshot into snapshot_value from public.daily_closings where closing_date=(now() at time zone 'America/Sao_Paulo')::date-1;
  if snapshot_value is null then raise exception 'fechamento automático não fechou o dia elegível'; end if;
  if snapshot_value->>'completed' is distinct from '1' or snapshot_value->>'cancelled' is distinct from '1' or snapshot_value->>'no_show' is distinct from '2'
     or snapshot_value->>'received_cents' is distinct from '3000' or snapshot_value->>'pending_cents' is distinct from '4000' then
    raise exception 'snapshot de fechamento incorreto: %',snapshot_value;
  end if;
  if exists(select 1 from public.daily_closings where closing_date=(now() at time zone 'America/Sao_Paulo')::date-2) then
    raise exception 'fechamento automático fechou dia com atendimento aguardando revisão';
  end if;
  if not exists(select 1 from public.calendar_entries where id='f1000000-0000-4000-8000-000000000040' and status='scheduled' and not paid) then
    raise exception 'fechamento automático alterou atendimento ou pagamento';
  end if;
  if exists(select 1 from public.appointment_payments where entry_id='f1000000-0000-4000-8000-000000000040') then
    raise exception 'fechamento automático inventou recebimentos';
  end if;
  if not exists(select 1 from public.daily_closings where closing_date=(now() at time zone 'America/Sao_Paulo')::date-1 and closed_by_system) then
    raise exception 'fechamento automático não identificou o responsável do sistema';
  end if;
end $$;
do $$ begin
  begin
    perform public.agenda_close_day((now() at time zone 'America/Sao_Paulo')::date-1);
    raise exception 'fechamento diário duplicado';
  exception when unique_violation then null;
  end;
  begin
    update public.calendar_entries set notes='Alteração após fechar' where id='f1000000-0000-4000-8000-000000000030';
    raise exception 'alterou atendimento depois do fechamento';
  exception when check_violation then null;
  end;
end $$;

select public.agenda_record_payments(
 'f1000000-0000-4000-8000-000000000010',
 'f1000000-0000-4000-8000-000000000104',
 '[{"method":"debit","amount_cents":2000}]'::jsonb,0,'Recebimento posterior ao fechamento',false
);
select public.agenda_record_payments(
 'f1000000-0000-4000-8000-000000000010',
 'f1000000-0000-4000-8000-000000000104',
 '[{"method":"debit","amount_cents":2000}]'::jsonb,0,'Recebimento posterior ao fechamento',false
);
do $$ declare snapshot_value jsonb; received_count integer; receipt_time timestamptz; begin
  select snapshot into snapshot_value from public.daily_closings where closing_date=(now() at time zone 'America/Sao_Paulo')::date-1;
  if snapshot_value->>'received_cents' is distinct from '3000' or snapshot_value->>'pending_cents' is distinct from '4000' then
    raise exception 'recebimento posterior alterou o fechamento original';
  end if;
  select count(*),max(received_at) into received_count,receipt_time from public.appointment_payments
  where entry_id='f1000000-0000-4000-8000-000000000010' and batch_id='f1000000-0000-4000-8000-000000000104';
  if received_count is distinct from 1 or receipt_time is null or receipt_time < (select closed_at from public.daily_closings where closing_date=(now() at time zone 'America/Sao_Paulo')::date-1) then
    raise exception 'recebimento posterior sem data real ou duplicado';
  end if;
  if (select paid from public.calendar_entries where id='f1000000-0000-4000-8000-000000000010') is distinct from false then raise exception 'marcou pendência como quitada ou nula'; end if;
  if (select amount_cents-discount_cents from public.calendar_entries where id='f1000000-0000-4000-8000-000000000010')-
     (select coalesce(sum(amount_cents),0) from public.appointment_payments where entry_id='f1000000-0000-4000-8000-000000000010') is distinct from 2000 then
    raise exception 'saldo após recebimento posterior incorreto';
  end if;
end $$;

-- Quitação integral de saldo pendente após fechamento não altera o snapshot original.
select public.agenda_record_payments(
 'f1000000-0000-4000-8000-000000000010',
 'f1000000-0000-4000-8000-000000000105',
 '[{"method":"cash","amount_cents":2000}]'::jsonb,0,'Quitação posterior fictícia',false
);
do $$ declare snapshot_value jsonb; begin
  select snapshot into snapshot_value from public.daily_closings where closing_date=(now() at time zone 'America/Sao_Paulo')::date-1;
  if snapshot_value->>'received_cents' is distinct from '3000' or snapshot_value->>'pending_cents' is distinct from '4000' then
    raise exception 'quitação posterior alterou o snapshot original';
  end if;
  if (select paid from public.calendar_entries where id='f1000000-0000-4000-8000-000000000010') is distinct from true then
    raise exception 'quitação posterior não marcou atendimento como quitado';
  end if;
  if (select sum(amount_cents) from public.appointment_payments where entry_id='f1000000-0000-4000-8000-000000000010') is distinct from 7000 then
    raise exception 'total recebido após quitação incorreto';
  end if;
end $$;

reset role;
rollback;

-- Concorrência manual, em duas sessões independentes, também deve ser verificada.
-- Aplique a mesma agenda_record_payments com o mesmo p_operation_id nas duas sessões.
-- A segunda chamada espera o bloqueio do atendimento e retorna duplicate=true sem duplicar pagamentos.
-- Para fechamento concorrente, execute agenda_close_day(p_date) em ambas. Apenas uma chamada pode inserir o dia.
-- Para cancelamento e reserva concorrentes, a exclusão GiST já existente segue protegendo os intervalos ativos.
