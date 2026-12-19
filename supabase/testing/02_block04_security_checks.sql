-- A conta administrativa deve existir no Auth e estar na allowlist.
-- Execute como administrador do banco no SQL Editor. Tudo é desfeito no ROLLBACK.
begin;

do $$
declare
  admin_uid uuid := '6d145fcc-6bd8-46b4-a8b6-aed69a925494';
  rls_count integer;
begin
  if not exists (select 1 from private.admin_allowlist where user_id = admin_uid) then
    raise exception 'UUID administrativo precisa estar na allowlist';
  end if;
  if has_schema_privilege('anon', 'public', 'USAGE') then raise exception 'anon recebeu USAGE em public'; end if;
  if has_schema_privilege('authenticated', 'public', 'USAGE') is false then raise exception 'authenticated precisa de USAGE em public'; end if;
  if has_table_privilege('anon', 'public.clients', 'SELECT') then raise exception 'anon recebeu SELECT em clients'; end if;
  if has_table_privilege('anon', 'public.procedures', 'SELECT') then raise exception 'anon recebeu SELECT em procedures'; end if;
  if has_table_privilege('anon', 'public.calendar_entries', 'SELECT') then raise exception 'anon recebeu SELECT em calendar_entries'; end if;
  if has_table_privilege('anon', 'public.clients', 'INSERT') or has_table_privilege('anon', 'public.procedures', 'INSERT') or has_table_privilege('anon', 'public.calendar_entries', 'INSERT') then raise exception 'anon recebeu INSERT'; end if;
  if has_table_privilege('anon', 'public.clients', 'UPDATE') or has_table_privilege('anon', 'public.procedures', 'UPDATE') or has_table_privilege('anon', 'public.calendar_entries', 'UPDATE') then raise exception 'anon recebeu UPDATE'; end if;
  if has_table_privilege('anon', 'public.clients', 'DELETE') or has_table_privilege('anon', 'public.procedures', 'DELETE') or has_table_privilege('anon', 'public.calendar_entries', 'DELETE') then raise exception 'anon recebeu DELETE'; end if;
  if has_table_privilege('authenticated', 'private.admin_allowlist', 'SELECT') then raise exception 'authenticated pode ler allowlist'; end if;
  if has_schema_privilege('authenticated', 'private', 'USAGE') then raise exception 'authenticated pode usar schema private'; end if;
  if not has_table_privilege('authenticated', 'public.clients', 'SELECT') or not has_table_privilege('authenticated', 'public.clients', 'INSERT') or not has_table_privilege('authenticated', 'public.clients', 'UPDATE') or not has_table_privilege('authenticated', 'public.clients', 'DELETE') then raise exception 'grants CRUD explícitos da Data API ausentes'; end if;
  if has_function_privilege('anon', 'public.is_agenda_admin()', 'EXECUTE') then raise exception 'anon pode executar função administrativa'; end if;
  if not has_function_privilege('authenticated', 'public.is_agenda_admin()', 'EXECUTE') then raise exception 'authenticated precisa executar verificação de allowlist'; end if;

  select count(*) into rls_count from pg_class c join pg_namespace n on n.oid = c.relnamespace
  where n.nspname = 'public' and c.relname in ('clients','procedures','calendar_entries') and c.relrowsecurity;
  if rls_count <> 3 then raise exception 'RLS precisa estar habilitado nas três tabelas públicas'; end if;
  if not (select relrowsecurity from pg_class where oid = 'private.admin_allowlist'::regclass) then raise exception 'RLS da allowlist está desligado'; end if;
  if not exists (select 1 from pg_constraint where conname = 'calendar_entries_no_overlap' and contype = 'x' and not condeferrable) then
    raise exception 'Restrição GiST de sobreposição ausente ou deferrable';
  end if;
  if (select count(*) from pg_policies where schemaname = 'public' and policyname in ('clients_admin_only','procedures_admin_only','calendar_entries_admin_only')) <> 3 then
    raise exception 'Políticas RLS da allowlist não encontradas';
  end if;
end $$;

insert into public.clients (id, name, phone) values
  ('f0000000-0000-4000-8000-000000000001', 'TESTE FICTICIO RLS', '11999990001');
insert into public.procedures (id, name, duration_minutes, price_cents, color) values
  ('f0000000-0000-4000-8000-000000000002', 'Procedimento Ficticio', 60, 12500, '#C07E83');

-- Usuário autenticado sem allowlist: leitura deve retornar zero linhas e escrita deve falhar.
do $$ begin
  perform set_config('request.jwt.claim.sub', 'f0000000-0000-4000-8000-000000000099', true);
  perform set_config('request.jwt.claims', '{"sub":"f0000000-0000-4000-8000-000000000099","role":"authenticated"}', true);
end $$;
set local role authenticated;
do $$
declare visible_count integer;
begin
  select count(*) into visible_count from public.clients where id = 'f0000000-0000-4000-8000-000000000001';
  if visible_count <> 0 then raise exception 'Usuário fora da allowlist leu cliente'; end if;
  select count(*) into visible_count from public.procedures where id = 'f0000000-0000-4000-8000-000000000002';
  if visible_count <> 0 then raise exception 'Usuário fora da allowlist leu procedimento'; end if;
  select count(*) into visible_count from public.calendar_entries;
  if visible_count <> 0 then raise exception 'Usuário fora da allowlist leu agenda'; end if;
  begin
    insert into public.clients (name) values ('TESTE FICTICIO NEGADO');
    raise exception 'Usuário fora da allowlist conseguiu inserir cliente';
  exception when insufficient_privilege then null;
  end;
end $$;
reset role;

-- Administradora autorizada: deve ler os dados fictícios e conseguir gravar.
do $$ begin
  perform set_config('request.jwt.claim.sub', '6d145fcc-6bd8-46b4-a8b6-aed69a925494', true);
  perform set_config('request.jwt.claims', '{"sub":"6d145fcc-6bd8-46b4-a8b6-aed69a925494","role":"authenticated"}', true);
end $$;
set local role authenticated;
do $$
declare visible_count integer;
begin
  select count(*) into visible_count from public.clients where id = 'f0000000-0000-4000-8000-000000000001';
  if visible_count <> 1 then raise exception 'Administradora autorizada não leu o fixture'; end if;
  select count(*) into visible_count from public.procedures where id = 'f0000000-0000-4000-8000-000000000002';
  if visible_count <> 1 then raise exception 'Administradora autorizada não leu procedimento'; end if;
  insert into public.clients (id, name) values ('f0000000-0000-4000-8000-000000000003', 'TESTE FICTICIO AUTORIZADO');
  insert into public.calendar_entries (id, kind, client_id, procedure_id, title, starts_at, ends_at, status, amount_cents)
  values ('f0000000-0000-4000-8000-000000000010', 'appointment', 'f0000000-0000-4000-8000-000000000001', 'f0000000-0000-4000-8000-000000000002', 'Procedimento Ficticio', '2035-01-15 10:00:00-03', '2035-01-15 11:00:00-03', 'scheduled', 12500);

  -- Cancelados liberam o intervalo; o mesmo não vale para atendimentos ativos.
  insert into public.calendar_entries (kind, client_id, title, starts_at, ends_at, status, amount_cents)
  values ('appointment', 'f0000000-0000-4000-8000-000000000001', 'Cancelado Ficticio', '2035-01-15 10:30:00-03', '2035-01-15 11:30:00-03', 'cancelled', 5000);

  -- Inserções que se sobrepõem (atendimento e bloqueio) devem falhar no próprio banco.
  begin
    insert into public.calendar_entries (kind, client_id, title, starts_at, ends_at, status, amount_cents)
    values ('appointment', 'f0000000-0000-4000-8000-000000000001', 'Conflito Ficticio', '2035-01-15 10:30:00-03', '2035-01-15 11:30:00-03', 'scheduled', 10000);
    raise exception 'Banco aceitou atendimento sobreposto';
  exception when exclusion_violation then null;
  end;
  begin
    insert into public.calendar_entries (kind, title, starts_at, ends_at, status)
    values ('block', 'Bloqueio Ficticio', '2035-01-15 10:30:00-03', '2035-01-15 11:30:00-03', 'scheduled');
    raise exception 'Banco aceitou bloqueio sobreposto';
  exception when exclusion_violation then null;
  end;

  -- Intervalos encostados são permitidos; excluir procedimento mantém o registro e seu snapshot.
  insert into public.calendar_entries (kind, client_id, title, starts_at, ends_at, status, amount_cents)
  values ('appointment', 'f0000000-0000-4000-8000-000000000001', 'Atendimento Adjacente Ficticio', '2035-01-15 11:00:00-03', '2035-01-15 12:00:00-03', 'scheduled', 9000);
  delete from public.procedures where id = 'f0000000-0000-4000-8000-000000000002';
  if not exists (select 1 from public.calendar_entries where id = 'f0000000-0000-4000-8000-000000000010' and procedure_id is null and title = 'Procedimento Ficticio' and amount_cents = 12500) then
    raise exception 'Exclusão de procedimento comprometeu o histórico';
  end if;
  begin
    delete from public.clients where id = 'f0000000-0000-4000-8000-000000000001';
    raise exception 'Banco permitiu excluir cliente com histórico';
  exception when foreign_key_violation then null;
  end;
end $$;
reset role;

rollback;

-- Concorrência: a exclusão GiST não deferrable é garantida pelo PostgreSQL.
-- Para testar a disputa real entre conexões, primeiro crie/COMMIT um cliente fictício:
-- INSERT INTO public.clients(id,name) VALUES ('f0000000-0000-4000-8000-000000000001','FIXTURE DE CONCORRENCIA');
-- Em A e B, execute: BEGIN; SET LOCAL ROLE authenticated;
-- SELECT set_config('request.jwt.claim.sub','6d145fcc-6bd8-46b4-a8b6-aed69a925494',true);
-- SELECT set_config('request.jwt.claims','{"sub":"6d145fcc-6bd8-46b4-a8b6-aed69a925494","role":"authenticated"}',true);
-- Sessão A: INSERT INTO public.calendar_entries(id,kind,client_id,title,starts_at,ends_at,status,amount_cents)
-- VALUES ('f0000000-0000-4000-8000-000000000101','appointment','f0000000-0000-4000-8000-000000000001','A','2035-01-15 10:00-03','2035-01-15 11:00-03','scheduled',10000); mantenha aberta.
-- Sessão B: INSERT INTO public.calendar_entries(id,kind,client_id,title,starts_at,ends_at,status,amount_cents)
-- VALUES ('f0000000-0000-4000-8000-000000000102','appointment','f0000000-0000-4000-8000-000000000001','B','2035-01-15 10:30-03','2035-01-15 11:30-03','scheduled',10000); deve aguardar.
-- COMMIT em A; B deve falhar com SQLSTATE 23P01. Faça ROLLBACK em B.
-- Limpeza, fora das duas transações, como postgres: DELETE FROM public.calendar_entries WHERE id IN ('f0000000-0000-4000-8000-000000000101','f0000000-0000-4000-8000-000000000102'); DELETE FROM public.clients WHERE id='f0000000-0000-4000-8000-000000000001';
