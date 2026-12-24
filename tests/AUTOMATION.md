# Automação final do Bloco 05

Os executores neste diretório só aceitam `madu-agenda-teste`. A validação exige a migração corretiva 002, a conta Auth de teste na allowlist e conexão direta PostgreSQL com role `postgres`. Nenhum segredo é lido do Git.

## Uma rodada consolidada

Use o Python 3.14 já instalado. No PowerShell, a partir da raiz do projeto, execute:

```powershell
& .\tests\run_final_validation.cmd
```

O lançador `.cmd` evita depender da política de execução de scripts PowerShell. Ele usa o venv existente, compila os scripts e verifica se Psycopg, Playwright e Chromium já estão instalados; só tenta instalar uma dependência ausente. O relatório detalhado e sanitizado é atualizado em `tests/artifacts/latest-validation.json` a cada etapa, inclusive em falhas.

O script cria um ambiente virtual em `tests/.venv`, instala Psycopg e Playwright e baixa Chromium para `tests/.playwright-browsers`. Esses diretórios estão ignorados pelo Git. Requer rede para obter os pacotes e o navegador; não reinstala Python nem altera `admin/config.js`.

Na mesma rodada ele solicita o project ref, URL e chave pública do projeto `madu-agenda-teste`, o e-mail da conta Auth exclusiva de teste e, com entrada oculta, as senhas PostgreSQL e Auth. Não cole segredos no chat, linha de comando, arquivo, captura ou relatório.

O executor exige confirmação local explícita, compara o project ref com os hosts da API e PostgreSQL, conecta somente ao host direto `db.<project-ref>.supabase.co` e confirma database/role, allowlist do UUID de teste `6d145fcc-6bd8-46b4-a8b6-aed69a925494`, coluna de recebimento estimado e RLS do contexto. URL/ref divergentes ou porta 8765 ocupada interrompem a rodada antes dos testes.

Depois do preflight, a ordem é: corridas concorrentes em conexões PostgreSQL independentes; fluxos UI em Chromium headless servidos localmente em `127.0.0.1:8765`; verificação das contagens iniciais. O servidor expõe apenas arquivos permitidos de `admin/`, injeta URL/chave pública de teste em memória, atualiza CSP em memória e não grava a chave. A senha Auth só é preenchida no formulário local. A rota `wa.me` é bloqueada e a prévia nunca é enviada.

As corridas criam fixtures com UUIDs aleatórios e nomes de execução. Ao final, o executor remove somente esses IDs/datas, guarda locks de tabela durante a limpeza e restaura os triggers ao encerrar a transação. Para remover agendamentos fictícios protegidos, a limpeza usa `session_replication_role=replica` estritamente dentro dessa transação, somente no host previamente validado e depois de conferir privilégios de superusuário. Se o processo for interrompido, `tests/artifacts/active-run.json` preserva apenas IDs/nome do alvo, nunca credenciais. Não inicie outra rodada enquanto esse manifesto existir. A recuperação por IDs exatos está em `tests/cleanup_test_manifest.py`.

O resultado imprime somente nomes de verificações e PASS/FAIL, sem senha, token, chave ou texto de erro PostgreSQL. Se a limpeza não restaurar as contagens iniciais, a rodada reprova e mantém o manifesto para recuperação.

## Cobertura

- Concorrência: exclusão GiST para horários sobrepostos; mesma chave de pagamento; dois fechamentos; pagamento antes e depois do fechamento; atualização de atendimento versus fechamento; espera por lock; snapshot preservado; contexto financeiro sem resíduos.
- Interface: login administrativo de teste; cadastro de cliente/procedimento; agendamento, conflito e cancelamento; histórico; prévia de mensagem sem envio; pagamento; relatório por data real de recebimento versus data do atendimento; fechamento diário; responsividade; service worker e cache sem config, Auth ou dados REST; logout.

Os arquivos SQL 04 e 06 continuam sendo testes de rollback separados; a rodada Python não os repete. Nenhuma migração é executada pelo executor.
