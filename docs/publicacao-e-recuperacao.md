# Checklist final — agenda privada

## Estado de revisão — 19/12/2026

- A branch de trabalho é `agenda-madu`, no checkpoint informado `1ead7cf`. O ambiente isolado `madu-agenda-teste` recebeu manualmente 001 e os testes anteriores, conforme relato da administradora; o banco definitivo permanece no Bloco 04. Esta revisão preparou a migração incremental 002, mas não a executou.
- Validações locais: sete verificações estáticas de segurança passaram e quatro arquivos JavaScript passaram pela análise de sintaxe. `git diff --check` passou com avisos somente de conversão LF/CRLF. Nenhum teste SQL foi executado nesta revisão; nenhum acesso Supabase foi feito.
- Pendências: aplicar 002 e executar `supabase/testing/04_block05_integrity_checks.sql` e `06_block05_security_integrity_checks.sql` manualmente em `madu-agenda-teste`; realizar os roteiros concorrentes; confirmar backup e estado do banco definitivo antes de planejar atualização; validar manualmente login, CRUD, pagamentos, fechamento diário, responsividade e PWA; confirmar cabeçalhos no host. Cron não foi habilitado nem agendado.
- O checkout não contém workflows/configuração de deploy. A referência remota não pôde ser consultada por bloqueio de rede; não considerar o sincronismo confirmado até executar `git fetch origin` e comparar `agenda-madu`.

## Antes de liberar acesso

- [ ] Confirmar branch `agenda-madu` e revisar que `index.html` público não mudou.
- [ ] Confirmar HTTPS, cabeçalhos HTTP, `admin/sw.js` com MIME JavaScript e origem CSP exata do projeto.
- [ ] Desativar signup/login anônimo; manter `private` fora dos schemas da Data API e concessões automáticas desativadas.
- [ ] Executar `supabase/schema.sql` uma vez no projeto vazio e confirmar `COMMIT`.
- [ ] Em banco definitivo existente, revisar o estado e aplicar somente as migrações incrementais aprovadas e pendentes: 001 e depois 002. A correção 002 ainda não foi aplicada ao banco definitivo.
- [ ] Executar `tests/security_checks.sql`; conferir `ROLLBACK` e nenhum fixture residual.
- [ ] No `madu-agenda-teste` já migrado com 001, aplicar a cópia de teste 002, depois executar `supabase/testing/04_block05_integrity_checks.sql` e `06_block05_security_integrity_checks.sql`.
- [ ] Executar CRUD fictício e o roteiro concorrente em duas sessões; confirmar conflito SQLSTATE `23P01`.
- [ ] Confirmar acesso do usuário da allowlist, negação do usuário autenticado não autorizado e ausência de acesso `anon`.
- [ ] Confirmar que `admin/config.js` contém somente Project URL e chave publicável/anon e que a CSP permite apenas essa origem.
- [ ] Validar no navegador login, logout, sessão expirada, calendário, formulários, financeiro, celular e instalação PWA.
- [ ] Revisar cache PWA para garantir ausência de configuração e dados da agenda.
- [ ] Fazer backup/exportação do estado inicial conforme os recursos disponíveis no projeto Supabase e guardar o SQL aplicado.
- [ ] Obter aprovação explícita antes de publicar.

## Recuperação

- Se a aplicação do esquema falhar antes do `COMMIT`, interrompa e confira o erro; a transação deve ser revertida. Não execute parcialmente nem repita sobre objetos já criados sem revisar o estado.
- Se um teste deixar fixtures, remova somente os UUIDs `f0000000-0000-4000-8000-0000000000xx` criados por esse teste, conferindo referências antes. O teste principal já usa `ROLLBACK`.
- Se uma versão publicada falhar, reverta para o artefato anterior no host; os dados do Supabase não devem ser apagados para reverter interface.
- Se houver suspeita de sessão comprometida, encerre sessões no Auth e redefina a senha pelo Dashboard Supabase. Nunca coloque segredo administrativo no cliente.
- Para recuperação dos dados, use a exportação/backup previamente verificada no Dashboard e confirme o plano de restauração antes de operar. Não teste restauração sobre o banco em uso.
