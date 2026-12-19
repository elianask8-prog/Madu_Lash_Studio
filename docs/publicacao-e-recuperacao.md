# Checklist final — agenda privada

## Estado para continuar em outro computador — 18/12/2026

- Blocos 01–04 concluídos na branch local `agenda-madu`; `supabase/schema.sql` instalado e `tests/security_checks.sql` executado sem exceções, conforme confirmação da administradora.
- Banco confirmado limpo: 0 clientes, 0 procedimentos, 0 agendamentos e 1 administradora.
- Validações locais anteriores: sintaxe JavaScript/manifesto e quatro verificações estáticas de segurança aprovadas; smoke test local dos assets HTTP aprovado. `git diff --check` sem apontamentos.
- Pendências: teste de concorrência em duas sessões; validação no navegador de login, logout, expiração, CRUD, financeiro, responsividade e PWA; confirmar cabeçalhos no host e se push da branch aciona deploy.
- O checkout não contém workflows/configuração de deploy. A referência remota não pôde ser consultada por bloqueio de rede; não considerar o sincronismo confirmado até executar `git fetch origin` e comparar `agenda-madu`.

## Antes de liberar acesso

- [ ] Confirmar branch `agenda-madu` e revisar que `index.html` público não mudou.
- [ ] Confirmar HTTPS, cabeçalhos HTTP, `admin/sw.js` com MIME JavaScript e origem CSP exata do projeto.
- [ ] Desativar signup/login anônimo; manter `private` fora dos schemas da Data API e concessões automáticas desativadas.
- [ ] Executar `supabase/schema.sql` uma vez no projeto vazio e confirmar `COMMIT`.
- [ ] Executar `tests/security_checks.sql`; conferir `ROLLBACK` e nenhum fixture residual.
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
