# Bloco 05 — estado para retomada

## Checkpoint

- Branch: `agenda-madu`.
- Base preservada: `1ead7cf`.
- Este checkpoint salva o trabalho local como **pendente de validação final**.
- Não houve push, merge, publicação ou alteração do banco definitivo.

## Estado confirmado

- As migrações 001 e 002 foram aplicadas somente em `madu-agenda-teste`, segundo a confirmação anterior da responsável. O banco definitivo continua no Bloco 04.
- Os testes SQL 04 e 06 foram executados e aprovados manualmente anteriormente.
- A compilação dos scripts Python passou após a correção do uso de `await` no Playwright síncrono.
- A rodada automatizada completa ainda não foi concluída. A última tentativa disponível foi interrompida no prompt local do project ref, antes de abrir conexão ao banco.
- `tests/artifacts/latest-validation.json` registra essa interrupção de bootstrap, não uma reprovação funcional da suíte. O arquivo é local, temporário e ignorado pelo Git; a próxima rodada o substituirá.
- O wrapper PowerShell foi bloqueado pela política local de execução. O lançador `.cmd` evita executar um script PowerShell e não usa `ExecutionPolicy Bypass`.

## Pendências

1. Recuperar ou redefinir a senha PostgreSQL do projeto de teste e a senha da conta Auth exclusiva de teste. Não salvar valores em arquivos, Git, chat ou relatórios.
2. Executar a validação completa em `madu-agenda-teste` e revisar `tests/artifacts/latest-validation.json`, incluindo autenticação, autorização/RLS, concorrência, agenda, pagamentos, relatórios, fechamento, responsividade, PWA e limpeza do baseline.
3. Corrigir falhas críticas e reexecutar somente os cenários afetados. Não aprovar a versão privada sem resolver falhas de autenticação, segurança, concorrência ou integridade financeira.
4. Após testes críticos aprovados, fazer a revisão final do commit e preparar uma única solicitação consolidada de autorização para backup, migrações em produção, push, merge e publicação.

## Retomada exata

1. Abra o projeto na branch `agenda-madu` e confirme o checkpoint mais recente com `git status --short --branch`.
2. No Dashboard, recupere ou redefina as credenciais **somente** do projeto `madu-agenda-teste` e confirme o project ref e o UUID da conta Auth de teste `6d145fcc-6bd8-46b4-a8b6-aed69a925494`. Não reutilize credenciais do banco definitivo.
3. Na raiz do projeto, execute uma vez no PowerShell:

   ```powershell
   & .\tests\run_final_validation.cmd
   ```

4. Informe project ref, URL e chave pública do projeto de teste e o e-mail da conta exclusiva. Digite as senhas PostgreSQL e Auth somente nos prompts ocultos.
5. Aguarde a verificação de identidade, a recuperação restrita de fixtures marcadas, as suítes concorrente e UI e a confirmação de limpeza. Leia o relatório sanitizado em `tests/artifacts/latest-validation.json`.
6. Se o resultado for `passed`, retome a revisão e preparação para publicação. A aplicação ao banco definitivo, push, merge e publicação ainda exigem autorização consolidada explícita.

O lançador reutiliza `tests/.venv` e `tests/.playwright-browsers`; não instala novamente o que já estiver disponível. O relatório, ambiente virtual, navegadores e caches não são versionados.

## Melhorias não críticas

- Fechamento automático em ambiente de produção permanece desativado; manter fechamento manual até validar um agendador externo em ambiente isolado.
- Melhorias visuais e refinamentos fora dos fluxos atuais ficam para uma versão posterior.
