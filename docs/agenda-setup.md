# Configuração da agenda privada

## Supabase

1. Crie um projeto Supabase pela conta da Madu e habilite HTTPS. Nada é criado automaticamente por este repositório.
2. Em **Authentication → Providers / Sign In**, desative cadastro (Signups) e login anônimo. Em **Authentication → URL Configuration**, restrinja URLs ao domínio HTTPS de produção e ao endereço local de desenvolvimento.
3. Em **Authentication → Users**, crie manualmente o único usuário administrador com e-mail controlado pela Madu e senha forte. Não existe fluxo de cadastro público.
4. Confirme que o UUID da conta Auth é `c2e9aae3-e02c-42b3-b6f6-a5c77044c2e8`. O `insert` da allowlist já está ativo no fim de `supabase/schema.sql`. Em um projeto novo e vazio, execute `supabase/schema.sql` no **SQL Editor**. Para um banco instalado anteriormente, aplique somente as migrações incrementais ainda pendentes, cada uma uma vez. Nunca execute o instalador inicial sobre o banco existente.
5. Project URL e chave publicável informadas estão em `admin/config.js`; a CSP meta de `admin/index.html` permite somente `https://kqbgckdoeumbhcbxknmj.supabase.co` em `connect-src`. Nunca use `service_role` ou segredo no navegador.
6. Em **Project Settings → API / Data API**, desative a concessão automática de privilégios para novos objetos e mantenha `public` exposto para o REST; `private` não deve ser exposto. Os privilégios SQL para `authenticated` e a ausência de acesso de `anon` estão declarados no esquema. Sirva o site por HTTPS; não abra `admin/index.html` por `file://`.

## Cabeçalhos do host

O repositório não contém configuração do host, então não foi possível confirmar se a hospedagem atual aceita cabeçalhos personalizados. Configure no servidor/edge:

```text
Strict-Transport-Security: max-age=31536000
X-Content-Type-Options: nosniff
Referrer-Policy: no-referrer
Permissions-Policy: camera=(), microphone=(), geolocation=()
Content-Security-Policy: default-src 'self'; script-src 'self'; style-src 'self'; img-src 'self'; connect-src 'self' https://kqbgckdoeumbhcbxknmj.supabase.co; worker-src 'self'; manifest-src 'self'; object-src 'none'; base-uri 'self'; form-action 'self'; frame-ancestors 'none'; upgrade-insecure-requests
```

Ative HSTS somente depois de HTTPS. Sirva `admin/sw.js` como JavaScript e habilite HTTPS para o escopo PWA. A política CSP meta também permanece ativa e as políticas são aplicadas em conjunto.

## Limites desta etapa

O login exige retorno positivo do RPC `is_agenda_admin` antes de abrir o painel e guarda tokens somente em `sessionStorage` da aba. O PWA armazena apenas arquivos estáticos da interface; configuração e chamadas de autenticação/dados ficam fora do cache offline. O projeto público permanece independente.

## Teste local

Execute `node --test tests/security.test.js` na raiz. Para validar o banco, execute `tests/security_checks.sql` no **SQL Editor**. O script usa fixtures fictícias e termina com `ROLLBACK`; ele simula um usuário autenticado não autorizado via claims PostgreSQL. A disputa concorrente exige duas sessões independentes; o roteiro está comentado no arquivo.

## Bloco 05

Para o banco existente, aplique em ordem as migrações incrementais pendentes. A `202612180001_block05_operations.sql` é a migração original do Bloco 05. A `202612190001_block05_security_integrity.sql` é corretiva, transacional e aditiva; não reinstala o esquema nem remove registros. Em instalações novas, `supabase/schema.sql` inclui ambas. Os pagamentos legados preservam valor, mas recebem `received_at_is_estimated=true`: a data original não é conhecida e não deve ser apresentada como data real. Snapshots antigos são preservados.

Os modelos e o horário de encerramento são guardados no Supabase sob RLS. O WhatsApp só abre depois que a administradora revisa e confirma a prévia. O encerramento não altera status nem cria pagamentos. Atendimentos aguardando revisão precisam ser concluídos, cancelados com motivo ou marcados como não atendidos antes de fechar o dia.

Execute `tests/block05_integrity_checks.sql` em uma cópia de teste do projeto para verificar pagamentos, estados, cancelamentos e fechamento. O script usa apenas UUIDs fictícios e executa `ROLLBACK`. A concorrência real entre duas sessões precisa ser verificada manualmente conforme os comentários no fim do arquivo.

Recebimentos posteriores permanecem permitidos após o fechamento original. Cada parcela tem `received_at` próprio e não altera o snapshot do fechamento. O fechamento automático não conclui atendimentos nem cria pagamentos. A função pode ser chamada por um agendador externo autorizado; esta revisão não habilita nem agenda Cron. Consulte `docs/agenda-fechamento-automatico.md` para alternativas.
