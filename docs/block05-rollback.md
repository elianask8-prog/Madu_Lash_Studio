# Reversão segura do Bloco 05

A migração `supabase/migrations/202612180001_block05_operations.sql` ainda não foi aplicada ao Supabase real nesta etapa. Não há reversão a executar agora.

## Se a migração já tiver sido aplicada

1. Suspenda gravações pela agenda e preserve o banco no estado atual.
2. Faça backup recuperável do esquema e dos dados (incluindo `calendar_entries`, `appointment_payments`, `appointment_payment_batches`, `daily_closings`, `agenda_settings` e `message_templates`). Registre o horário e valide que o backup pode ser restaurado em ambiente isolado.
3. Não execute `DROP`, não restaure backup por cima do banco ativo e não remova as tabelas novas se houver qualquer dado nelas. Pagamentos, chaves de idempotência, fechamentos, modelos alterados e campos financeiros dos atendimentos são registros operacionais.
4. Se o problema for somente da interface, mantenha a migração e os dados. Corrija a aplicação em uma versão compatível com o esquema atual. Não reative a interface do Bloco 04 para gravações financeiras: ela não entende o razão de pagamentos.
5. Se for necessário voltar a uma versão anterior por indisponibilidade, mantenha o banco e a migração, suspenda as operações financeiras no app antigo e use somente as funções que foram verificadas como compatíveis. A reversão do banco é uma operação separada e exige backup e plano de recuperação aprovados.

## Remoção integral somente antes de existir dado operacional novo

Uma remoção de esquema só pode ser considerada depois de confirmar em transação de leitura que:

- `appointment_payments`, `appointment_payment_batches` e `daily_closings` estão vazias;
- `message_templates` contém apenas os modelos padrão originais, sem edições ou modelos novos;
- `agenda_settings` contém somente os valores padrão sem alteração;
- nenhum atendimento contém `cancellation_reason`, desconto, `payment_method` ou `financial_notes` adicionados pelo Bloco 05;
- não existe atendimento com status `in_service`;
- há backup recuperável validado e a gravação permanece suspensa durante a reversão.

Se qualquer condição falhar, pare. Preserve as tabelas e os campos, e prepare uma migração corretiva para frente. Se todas forem verdadeiras, prepare uma reversão SQL transacional revisada especificamente contra o esquema aplicado e os dados atuais; remova primeiro as funções, gatilhos e restrições do Bloco 05, depois as tabelas e colunas aditivas, e por último restaure a restrição de status anterior. Execute-a somente após revisão independente e teste em cópia isolada do backup. Esta documentação não autoriza nem executa alterações no Supabase real.

## Recuperação de dados

Se uma reversão causar perda ou inconsistência, mantenha as gravações suspensas. Restaure o backup em uma instância isolada, compare os registros por IDs e timestamps, e elabore uma recuperação por reconciliação. Não substitua o banco ativo inteiro sem uma decisão explícita baseada nessa comparação.
