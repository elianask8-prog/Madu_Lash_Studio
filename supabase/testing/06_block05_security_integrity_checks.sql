-- Correção incremental 002. Dados fictícios; execute somente em madu-agenda-teste.
-- Os INSERTs e UPDATEs abaixo são revertidos no fim.
begin;

do $$ declare table_name text; begin
  if (select relrowsecurity from pg_class where oid='public.appointment_payment_batches'::regclass) is distinct from true then raise exception 'RLS batches desligado'; end if;
  if (select relrowsecurity from pg_class where oid='public.appointment_payments'::regclass) is distinct from true then raise exception 'RLS payments desligado'; end if;
  if (select relrowsecurity from pg_class where oid='public.agenda_settings'::regclass) is distinct from true then raise exception 'RLS settings desligado'; end if;
  if (select relrowsecurity from pg_class where oid='public.message_templates'::regclass) is distinct from true then raise exception 'RLS templates desligado'; end if;
  if (select relrowsecurity from pg_class where oid='public.daily_closings'::regclass) is distinct from true then raise exception 'RLS closings desligado'; end if;
  if (select relrowsecurity from pg_class where oid='private.agenda_financial_context'::regclass) is distinct from true then raise exception 'RLS contexto financeiro desligado'; end if;
  foreach table_name in array array['appointment_payment_batches','appointment_payments','agenda_settings','message_templates','daily_closings'] loop
    if has_table_privilege('anon','public.'||table_name,'SELECT') is distinct from false then raise exception 'anon lê tabela %',table_name; end if;
  end loop;
  if has_table_privilege('authenticated','public.appointment_payments','INSERT') is distinct from false then raise exception 'authenticated insere pagamentos diretamente'; end if;
  if has_table_privilege('anon','private.agenda_financial_context','SELECT') is distinct from false or has_table_privilege('authenticated','private.agenda_financial_context','SELECT') is distinct from false then raise exception 'contexto financeiro pode ser lido'; end if;
  if has_table_privilege('authenticated','private.agenda_financial_context','INSERT') is distinct from false then raise exception 'authenticated pode forjar contexto financeiro'; end if;
  if has_function_privilege('anon','public.agenda_record_payments(uuid,uuid,jsonb,integer,text,boolean)','EXECUTE') is distinct from false then raise exception 'anon executa RPC financeira'; end if;
  if has_function_privilege('anon','public.agenda_close_day(date)','EXECUTE') is distinct from false then raise exception 'anon executa fechamento'; end if;
  if has_function_privilege('anon','public.agenda_pending_closings()','EXECUTE') is distinct from false then raise exception 'anon lê fechamentos pendentes'; end if;
  if has_function_privilege('anon','public.agenda_auto_close_due_days(date)','EXECUTE') is distinct from false then raise exception 'anon executa fechamento automático'; end if;
  if has_function_privilege('anon','public.agenda_close_day_internal(date,boolean,boolean)','EXECUTE') is distinct from false then raise exception 'anon executa função interna'; end if;
  if has_function_privilege('authenticated','public.agenda_auto_close_due_days(date)','EXECUTE') is distinct from false then raise exception 'authenticated executa fechamento automático'; end if;
  if has_function_privilege('authenticated','public.agenda_close_day_internal(date,boolean,boolean)','EXECUTE') is distinct from false then raise exception 'authenticated executa função interna de fechamento'; end if;
  if (select prosecdef from pg_proc where oid='public.agenda_record_payments(uuid,uuid,jsonb,integer,text,boolean)'::regprocedure) is distinct from true then raise exception 'RPC financeira não é SECURITY DEFINER'; end if;
  if (select proconfig @> array['search_path=""'] from pg_proc where oid='public.agenda_record_payments(uuid,uuid,jsonb,integer,text,boolean)'::regprocedure) is distinct from true then raise exception 'search_path inseguro na RPC financeira'; end if;
end $$;

select set_config('request.jwt.claim.sub','f1000000-0000-4000-8000-000000000099',true);
select set_config('request.jwt.claims','{"sub":"f1000000-0000-4000-8000-000000000099","role":"authenticated"}',true);
set local role authenticated;
do $$ declare hidden_count integer; table_name text; begin
  begin perform public.agenda_record_payments(null,null,'[]'::jsonb,0,null,false); raise exception 'RPC aceitou usuário fora da allowlist';
  exception when insufficient_privilege then null; end;
  begin perform public.agenda_close_day((now() at time zone 'America/Sao_Paulo')::date-1); raise exception 'fechamento aceitou usuário fora da allowlist';
  exception when insufficient_privilege then null; end;
  foreach table_name in array array['appointment_payment_batches','appointment_payments','agenda_settings','message_templates','daily_closings'] loop
    execute format('select count(*) from public.%I',table_name) into hidden_count;
    if hidden_count is distinct from 0 then raise exception 'usuário fora da allowlist leu %',table_name; end if;
  end loop;
  select count(*) into hidden_count from public.agenda_pending_closings();
  if hidden_count is distinct from 0 then raise exception 'usuário fora da allowlist leu fechamentos pendentes'; end if;
end $$;
reset role;

insert into public.clients(id,name,phone) values
 ('f3000000-0000-4000-8000-000000000001','CLIENTE CORREÇÃO FICTÍCIA','11999990002');
insert into public.procedures(id,name,duration_minutes,price_cents,color) values
 ('f3000000-0000-4000-8000-000000000002','PROCEDIMENTO CORREÇÃO FICTÍCIO',60,5000,'#C07E83');
insert into public.calendar_entries(id,kind,client_id,procedure_id,title,starts_at,ends_at,status,amount_cents)
values
 ('f3000000-0000-4000-8000-000000000010','appointment','f3000000-0000-4000-8000-000000000001','f3000000-0000-4000-8000-000000000002','Pagamento dividido',(((now() at time zone 'America/Sao_Paulo')::date-1)+time '16:00') at time zone 'America/Sao_Paulo',(((now() at time zone 'America/Sao_Paulo')::date-1)+time '17:00') at time zone 'America/Sao_Paulo','scheduled',5000),
 ('f3000000-0000-4000-8000-000000000011','appointment','f3000000-0000-4000-8000-000000000001','f3000000-0000-4000-8000-000000000002','Desconto integral',(((now() at time zone 'America/Sao_Paulo')::date-1)+time '18:00') at time zone 'America/Sao_Paulo',(((now() at time zone 'America/Sao_Paulo')::date-1)+time '19:00') at time zone 'America/Sao_Paulo','scheduled',1500),
 ('f3000000-0000-4000-8000-000000000012','appointment','f3000000-0000-4000-8000-000000000001','f3000000-0000-4000-8000-000000000002','Pendente para auto fechamento',(((now() at time zone 'America/Sao_Paulo')::date-2)+time '14:00') at time zone 'America/Sao_Paulo',(((now() at time zone 'America/Sao_Paulo')::date-2)+time '15:00') at time zone 'America/Sao_Paulo','scheduled',1800);

select set_config('request.jwt.claim.sub','6d145fcc-6bd8-46b4-a8b6-aed69a925494',true);
select set_config('request.jwt.claims','{"sub":"6d145fcc-6bd8-46b4-a8b6-aed69a925494","role":"authenticated"}',true);
set local role authenticated;

-- Atendimento concluído legado não pode ser reescrito; sua data continua explicitamente desconhecida.
do $$ begin
  if (select received_at_is_estimated from public.appointment_payments where entry_id='f0900000-0000-4000-8000-000000000010') is distinct from true then raise exception 'legado sem indicador de data estimada'; end if;
  if (select count(*) from public.appointment_payments where entry_id='f0900000-0000-4000-8000-000000000010' and method='legacy' and amount_cents=4321) is distinct from 1 then raise exception 'valor legado foi alterado'; end if;
  begin update public.calendar_entries set amount_cents=9999 where id='f0900000-0000-4000-8000-000000000010'; raise exception 'alterou atendimento concluído legado'; exception when check_violation then null; end;
  begin update public.calendar_entries set client_id='f3000000-0000-4000-8000-000000000001' where id='f0900000-0000-4000-8000-000000000010'; raise exception 'trocou cliente de histórico legado'; exception when check_violation then null; end;
  begin update public.calendar_entries set status='no_show' where id='f0900000-0000-4000-8000-000000000010'; raise exception 'alterou status concluído legado'; exception when check_violation then null; end;
  begin update public.calendar_entries set procedure_id='f3000000-0000-4000-8000-000000000002' where id='f0900000-0000-4000-8000-000000000010'; raise exception 'alterou procedimento do histórico legado'; exception when check_violation then null; end;
  begin delete from public.clients where id=(select client_id from public.calendar_entries where id='f0900000-0000-4000-8000-000000000010'); raise exception 'removeu cliente com histórico'; exception when foreign_key_violation then null; end;
end $$;
update public.clients set active=false where id=(select client_id from public.calendar_entries where id='f0900000-0000-4000-8000-000000000010');
do $$ begin
  if (select client_id from public.calendar_entries where id='f0900000-0000-4000-8000-000000000010') is null then raise exception 'arquivamento removeu o vínculo histórico da cliente'; end if;
end $$;
-- A GUC forjada não autoriza alterações financeiras antes da primeira RPC.
select set_config('agenda.financial_rpc','on',true);
do $$ begin
  begin update public.calendar_entries set paid=true where id='f3000000-0000-4000-8000-000000000010'; raise exception 'alterou paid diretamente'; exception when check_violation then null; end;
  begin update public.calendar_entries set discount_cents=1 where id='f3000000-0000-4000-8000-000000000010'; raise exception 'alterou desconto diretamente'; exception when check_violation then null; end;
  begin update public.calendar_entries set payment_method='pix' where id='f3000000-0000-4000-8000-000000000010'; raise exception 'alterou método diretamente'; exception when check_violation then null; end;
  begin update public.calendar_entries set financial_notes='fraude' where id='f3000000-0000-4000-8000-000000000010'; raise exception 'alterou observação financeira diretamente'; exception when check_violation then null; end;
end $$;
select set_config('agenda.financial_rpc','off',true);

-- Validação de entradas nulas, tipos inválidos, valores negativos e acima do saldo.
do $$ begin
  begin perform public.agenda_record_payments('f3000000-0000-4000-8000-000000000010','f3000000-0000-4000-8000-000000000101',null,0,null,true); raise exception 'aceitou pagamentos NULL'; exception when sqlstate '22023' then null; end;
  begin perform public.agenda_record_payments('f3000000-0000-4000-8000-000000000010','f3000000-0000-4000-8000-000000000102','[{"method":"pix","amount_cents":-1}]'::jsonb,0,null,true); raise exception 'aceitou valor negativo'; exception when sqlstate '22023' then null; when check_violation then null; end;
  begin perform public.agenda_record_payments('f3000000-0000-4000-8000-000000000010','f3000000-0000-4000-8000-000000000103','[{"method":"bogus","amount_cents":1}]'::jsonb,0,null,true); raise exception 'aceitou método inválido'; exception when sqlstate '22023' then null; end;
  begin perform public.agenda_record_payments('f3000000-0000-4000-8000-000000000010','f3000000-0000-4000-8000-000000000105','[{"method":"pix","amount_cents":null}]'::jsonb,0,null,true); raise exception 'aceitou valor NULL'; exception when sqlstate '22023' then null; end;
  begin perform public.agenda_record_payments('f3000000-0000-4000-8000-000000000010','f3000000-0000-4000-8000-000000000106','[{"method":"pix","amount_cents":0}]'::jsonb,0,null,true); raise exception 'aceitou zero'; exception when check_violation then null; end;
  begin perform public.agenda_record_payments('f3000000-0000-4000-8000-000000000010','f3000000-0000-4000-8000-000000000107','[]'::jsonb,null,null,true); raise exception 'aceitou desconto NULL'; exception when sqlstate '22023' then null; end;
  begin perform public.agenda_record_payments('f3000000-0000-4000-8000-000000000010','f3000000-0000-4000-8000-000000000104','[{"method":"pix","amount_cents":5001}]'::jsonb,0,null,true); raise exception 'aceitou valor acima do saldo'; exception when check_violation then null; end;
end $$;

select public.agenda_record_payments('f3000000-0000-4000-8000-000000000010','f3000000-0000-4000-8000-000000000110',
 '[{"method":"pix","amount_cents":1000},{"method":"cash","amount_cents":1500},{"method":"credit","amount_cents":2500}]'::jsonb,0,'Dividido',true);
select public.agenda_record_payments('f3000000-0000-4000-8000-000000000011','f3000000-0000-4000-8000-000000000111','[]'::jsonb,1500,'Desconto integral',true);
do $$ begin
  if (select count(*) from public.appointment_payments where entry_id='f3000000-0000-4000-8000-000000000010') is distinct from 3 then raise exception 'partes do pagamento ausentes'; end if;
  if (select payment_method from public.calendar_entries where id='f3000000-0000-4000-8000-000000000010') is distinct from 'mixed' then raise exception 'métodos não agregados'; end if;
  if (select paid from public.calendar_entries where id='f3000000-0000-4000-8000-000000000010') is distinct from true then raise exception 'pagamento integral não quitou'; end if;
  if (select paid from public.calendar_entries where id='f3000000-0000-4000-8000-000000000011') is distinct from true then raise exception 'desconto integral não quitou'; end if;
  if (select count(*) from public.appointment_payments where entry_id='f3000000-0000-4000-8000-000000000011') is distinct from 0 then raise exception 'desconto inventou pagamento'; end if;
end $$;
reset role;
do $$ begin
  if exists(select 1 from private.agenda_financial_context where transaction_id=txid_current() and backend_pid=pg_backend_pid()) then raise exception 'contexto financeiro residual após RPC concluída'; end if;
end $$;
set local role authenticated;

update public.procedures set active=false where id='f3000000-0000-4000-8000-000000000002';
do $$ begin
  if (select procedure_id from public.calendar_entries where id='f3000000-0000-4000-8000-000000000010') is distinct from 'f3000000-0000-4000-8000-000000000002'::uuid then raise exception 'arquivamento alterou vínculo do histórico'; end if;
  begin delete from public.procedures where id='f3000000-0000-4000-8000-000000000002'; raise exception 'removeu procedimento referenciado por histórico'; exception when check_violation then null; when foreign_key_violation then null; end;
end $$;

-- O fechamento automático dirigido a dia pendente deve pular sem alterar estado ou gerar dinheiro.
reset role;
select public.agenda_auto_close_due_days((now() at time zone 'America/Sao_Paulo')::date-2);
set local role authenticated;
do $$ begin
  if exists(select 1 from public.daily_closings where closing_date=(now() at time zone 'America/Sao_Paulo')::date-2) then raise exception 'fechou automaticamente dia com atendimento pendente'; end if;
  if (select status from public.calendar_entries where id='f3000000-0000-4000-8000-000000000012') is distinct from 'scheduled' then raise exception 'automação alterou atendimento pendente da própria suíte'; end if;
  if exists(select 1 from public.appointment_payments where entry_id='f3000000-0000-4000-8000-000000000012') then raise exception 'automação criou pagamento para fixture pendente'; end if;
end $$;

reset role;
rollback;

-- Concorrência manual: use duas sessões de teste com o mesmo operation_id para pagamentos; uma chamada
-- deve aguardar o lock da linha e retornar duplicate=true. Dispute fechamento versus pagamento tardio
-- e atualização do atendimento: ambas as rotas devem obter primeiro o lock do dia após o lock de linha
-- (pagamento) ou antes de ler/escrever (fechamento), sem ciclo de locks. Se houver deadlock, registrar SQLSTATE 40P01.
-- Fechamento simultâneo: apenas uma chamada insere daily_closings; a outra retorna SQLSTATE 23505.
