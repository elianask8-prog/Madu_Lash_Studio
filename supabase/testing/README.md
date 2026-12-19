# Ambiente isolado do Bloco 05

Todos os arquivos deste diretório são cópias de teste. Use-os somente no projeto Supabase **madu-agenda-teste**. Não execute o arquivo `00_block04_schema_original_1ead7cf.sql`: ele é uma cópia histórica byte a byte do instalador que estava em `1ead7cf` e contém o UUID definitivo original.

O arquivo `00` foi recuperado de `1ead7cf:supabase/schema.sql` (blob Git `fccbb6661cb0a2297dddb26eaf3a57436c565aa7`). A cópia instalável `01` e os testes `02` e `04` usam o UUID de teste `6d145fcc-6bd8-46b4-a8b6-aed69a925494`. O arquivo `03` é uma cópia da migração atual do Bloco 05.

## Preparação do usuário de teste

1. No Dashboard de **madu-agenda-teste**, confirme que a conta Auth exclusiva deste ambiente tem o UUID `6d145fcc-6bd8-46b4-a8b6-aed69a925494`. Não use a conta do projeto definitivo.
2. Os arquivos de instalação, testes e comandos de concorrência já estão preenchidos com esse UUID. Não compartilhe senha, token ou chave.
3. Não edite `00_block04_schema_original_1ead7cf.sql` nem `supabase/schema.sql`.

## Ordem exata no SQL Editor

Confirme o nome **madu-agenda-teste** no Dashboard antes de cada execução. Use o role administrativo padrão do SQL Editor.

1. **Instalação inicial, uma vez em banco de teste vazio:** abra e execute `01_block04_test_install.sql`. Aguarde o `COMMIT` final sem erro.
2. **Verificação do Bloco 04:** abra e execute `02_block04_security_checks.sql`. O script encerra com `ROLLBACK`; confirme que a execução terminou sem exceções.
3. **Fixture de pagamento legado:** abra e execute `02a_block04_legacy_fixture.sql`. Ele cria um atendimento fictício `paid=true` do esquema anterior e confirma `COMMIT` antes do backfill. Execute uma única vez por projeto de teste vazio.
4. **Migração do Bloco 05, uma vez:** abra e execute `03_block05_operations.sql`. Aguarde o `COMMIT` final sem erro.
5. **Integridade do Bloco 05:** abra e execute `04_block05_integrity_checks.sql`. Ele usa fixtures `f100...` e termina com `ROLLBACK`; confirme sucesso e ausência dos fixtures depois da execução.
6. **Concorrência real:** siga a próxima seção somente depois dos testes anteriores passarem. Essa etapa deixa fixtures fictícias persistentes no banco de teste para exercitar duas sessões concorrentes.

Não execute `00`, não execute `01` sobre um banco que já tenha sido instalado, e não execute `03` antes de `01`. Se qualquer etapa falhar, pare e registre o erro antes de repetir. A instalação e a migração são transacionais, mas devem ser repetidas somente após revisar o estado do projeto de teste.

A migração cria a função protegida de fechamento automático, mas não instala nem agenda a extensão. Não ative Cron como parte desta validação.

## Correção incremental 002 — projeto de teste já atualizado

O Supabase `madu-agenda-teste` já recebeu a migração original `03_block05_operations.sql` (Bloco 05 / 001). **Não reinstale o Bloco 04 e não repita 01, 02, 02a ou 03.** Confirme no Dashboard o projeto `madu-agenda-teste` e execute na ordem:

1. `05_block05_security_integrity.sql` — migração corretiva 002, aditiva e transacional. Não remove tabelas nem pagamentos; registra quais datas de recebimentos legados são estimadas.
2. `04_block05_integrity_checks.sql` — testes anteriores, que terminam com `ROLLBACK`.
3. `06_block05_security_integrity_checks.sql` — novos testes da correção, também com `ROLLBACK`.
4. Faça os roteiros concorrentes abaixo com fixtures novas. A etapa concorrente deixa registros de teste persistentes.

As suítes 04 e 06 criam e revertem suas próprias fixtures; não dependem da execução da outra. A única dependência persistente documentada é o registro legado `f090...` criado por `02a_block04_legacy_fixture.sql`, necessário para verificar o backfill. A suíte 06 também cria a própria consulta pendente (`f300...0012`) para o teste do fechamento automático.

Para uma instalação de teste nova e vazia, a ordem completa é `01`, `02`, `02a`, `03`, `05`, `04`, `06`, e depois concorrência. O arquivo `00` é apenas arquivo histórico e não deve ser executado. O banco definitivo continua no Bloco 04: não aplique estes arquivos nele.

Os arquivos `03` e `05` espelham, respectivamente, as migrações oficiais 001 e 002. O UUID `6d145fcc-6bd8-46b4-a8b6-aed69a925494` aparece somente nas cópias para teste; o UUID definitivo permanece no schema e nos testes canônicos.

Os recebimentos legados preservam valor e linha contábil; `received_at` não é uma data histórica confiável. A coluna `received_at_is_estimated=true` identifica os registros cuja data real é desconhecida. Relatórios por data real e snapshots de fechamento os separam em `legacy_received_cents`, sem reescrever snapshots já fechados.

## Concorrência manual em duas sessões

Use duas sessões independentes ligadas exclusivamente a **madu-agenda-teste**, chamadas A e B. Para manter uma transação aberta entre comandos, alguns SQL Editors podem não preservar a mesma conexão. Se isso ocorrer, use duas conexões SQL independentes do projeto de teste e cole nelas os mesmos comandos. Não use uma conexão do projeto definitivo.

### Criar fixtures fictícias

Execute uma vez no SQL Editor como administrador do banco. Os UUIDs `f200...` são reservados para esta rodada; para repetir, troque o prefixo por novos UUIDs fictícios em todos os comandos desta seção.

```sql
begin;
insert into public.clients(id,name,phone) values
('f2000000-0000-4000-8000-000000000001','FIXTURE CONCORRENCIA BLOCO 05','11999990001');
insert into public.calendar_entries(id,kind,client_id,title,starts_at,ends_at,status,amount_cents) values
('f2000000-0000-4000-8000-000000000010','appointment','f2000000-0000-4000-8000-000000000001','PAGAMENTO CONCORRENTE','2037-04-10 10:00-03','2037-04-10 11:00-03','scheduled',5000),
('f2000000-0000-4000-8000-000000000020','appointment','f2000000-0000-4000-8000-000000000001','FECHAMENTO CONCORRENTE','2001-01-15 14:00-03','2001-01-15 15:00-03','no_show',1000);
commit;
```

### 1. Reserva de horários sobrepostos

Na sessão A, execute o bloco até o `INSERT` e deixe a transação aberta:

```sql
begin;
set local role authenticated;
select set_config('request.jwt.claim.sub','6d145fcc-6bd8-46b4-a8b6-aed69a925494',true);
select set_config('request.jwt.claims','{"sub":"6d145fcc-6bd8-46b4-a8b6-aed69a925494","role":"authenticated"}',true);
insert into public.calendar_entries(id,kind,client_id,title,starts_at,ends_at,status,amount_cents)
values ('f2000000-0000-4000-8000-000000000101','appointment','f2000000-0000-4000-8000-000000000001','RESERVA A','2038-06-20 10:00-03','2038-06-20 11:00-03','scheduled',1000);
```

Na sessão B, tente inserir um intervalo que cruza A. A execução deve aguardar enquanto A mantém a transação aberta:

```sql
begin;
set local role authenticated;
select set_config('request.jwt.claim.sub','6d145fcc-6bd8-46b4-a8b6-aed69a925494',true);
select set_config('request.jwt.claims','{"sub":"6d145fcc-6bd8-46b4-a8b6-aed69a925494","role":"authenticated"}',true);
insert into public.calendar_entries(id,kind,client_id,title,starts_at,ends_at,status,amount_cents)
values ('f2000000-0000-4000-8000-000000000102','appointment','f2000000-0000-4000-8000-000000000001','RESERVA B','2038-06-20 10:30-03','2038-06-20 11:30-03','scheduled',1000);
```

Volte à sessão A e execute `commit;`. A sessão B deve falhar com SQLSTATE `23P01` (exclusão GiST). Execute `rollback;` na sessão B para encerrar a transação abortada.

### 2. Pagamento idempotente sob concorrência

Use o mesmo identificador de operação `f2000000-0000-4000-8000-000000000201` nas duas sessões. Na sessão A, abra a transação, aplique as claims de teste e execute:

```sql
begin;
set local role authenticated;
select set_config('request.jwt.claim.sub','6d145fcc-6bd8-46b4-a8b6-aed69a925494',true);
select set_config('request.jwt.claims','{"sub":"6d145fcc-6bd8-46b4-a8b6-aed69a925494","role":"authenticated"}',true);
select id from public.calendar_entries where id='f2000000-0000-4000-8000-000000000010' for update;
select public.agenda_record_payments('f2000000-0000-4000-8000-000000000010','f2000000-0000-4000-8000-000000000201','[{"method":"pix","amount_cents":1000}]'::jsonb,0,'teste concorrente',true);
```

Antes de confirmar A, execute na sessão B a mesma chamada RPC, com o mesmo conjunto de claims e o mesmo `p_operation_id`. Ela deve aguardar o bloqueio. Faça `commit;` em A. B deve retornar `duplicate: true` e não criar um segundo recebimento; finalize B com `commit;`.

### 3. Fechamento diário concorrente

Na sessão A, abra transação, configure as mesmas claims e chame:

```sql
begin;
set local role authenticated;
select set_config('request.jwt.claim.sub','6d145fcc-6bd8-46b4-a8b6-aed69a925494',true);
select set_config('request.jwt.claims','{"sub":"6d145fcc-6bd8-46b4-a8b6-aed69a925494","role":"authenticated"}',true);
select public.agenda_close_day(date '2001-01-15');
```

Antes do `commit` de A, chame o mesmo `agenda_close_day(date '2001-01-15')` na sessão B, após configurar role e claims. B deve aguardar. Confirme A; B deve falhar com SQLSTATE `23505` porque o dia já foi fechado. Faça `rollback;` em B.

Essas fixtures são fictícias, mas viram histórico persistente no projeto de teste. A migração protege exclusão de atendimentos e fechamentos; não tente apagá-los como limpeza normal. Para outra rodada, use novos UUIDs e uma nova data fictícia. Se for indispensável limpar, faça isso apenas no projeto de teste, com procedimento administrativo revisado que desabilite e reabilite os gatilhos de proteção dentro da mesma transação e valide sua reativação antes do `COMMIT`.

### 4. Pagamento versus fechamento e atualização versus fechamento

Use novas datas passadas e IDs novos. Na sessão A, crie um atendimento fictício e conclua sem recebimento. Substitua a data nos exemplos por uma data passada ainda sem fechamento:

```sql
begin;
set local role authenticated;
select set_config('request.jwt.claim.sub','6d145fcc-6bd8-46b4-a8b6-aed69a925494',true);
select set_config('request.jwt.claims','{"sub":"6d145fcc-6bd8-46b4-a8b6-aed69a925494","role":"authenticated"}',true);
update public.agenda_settings set closing_time='00:00' where id=true;
insert into public.calendar_entries(id,kind,client_id,title,starts_at,ends_at,status,amount_cents)
values ('f2000000-0000-4000-8000-000000000030','appointment','f2000000-0000-4000-8000-000000000001','PENDENTE PARA CORRIDA',((date '2026-12-18'+time '10:00') at time zone 'America/Sao_Paulo'),((date '2026-12-18'+time '11:00') at time zone 'America/Sao_Paulo'),'scheduled',5000);
select public.agenda_record_payments('f2000000-0000-4000-8000-000000000030','f2000000-0000-4000-8000-000000000301','[]'::jsonb,0,null,true);
commit;
```

**Pagamento primeiro:** sessão A inicia `begin`, aplica role/claims e registra 1000 centavos com `agenda_record_payments('f2000000-0000-4000-8000-000000000030','f2000000-0000-4000-8000-000000000302','[{"method":"pix","amount_cents":1000}]'::jsonb,0,'corrida',false)`, sem confirmar. Sessão B inicia transação, aplica as mesmas claims e chama `agenda_close_day(date '2026-12-18')`. B aguarda; confirme A. B deve fechar com snapshot contendo 1000 centavos recebidos. **Fechamento primeiro:** repita com outra data e IDs. Confirme o fechamento em B antes de registrar o recebimento em A; o pagamento tardio deve ser aceito e o snapshot deve permanecer intacto.

**Atualização versus fechamento:** crie, em outra data, um atendimento `scheduled`. Em A, inicie transação e altere `status='no_show'`, mantendo-a aberta. Em B, chame `agenda_close_day(data)` com as claims. Se B obtiver o lock primeiro, a tentativa pode recusar por haver atendimento pendente (`23514`); confirme A e repita o fechamento. Se A confirmar primeiro, B deve fechar o dia com `no_show`. Depois do fechamento, tente uma nova mudança nesse atendimento em A: deve falhar com SQLSTATE `23514`.

Use datas e IDs distintos em cada rodada. Nenhum cenário deve terminar com deadlock `40P01`; se ocorrer, preserve a mensagem/diagnóstico e pare os testes. O fechamento obtém o lock do dia e não bloqueia linhas de atendimento; pagamentos/atualizações bloqueiam a linha antes do lock do dia, portanto a validação manual deve confirmar que não há ciclo de locks.
