# Agenda Madu Lash Studio

- Trabalhe somente na branch `agenda-madu-v1.1`; preserve `index.html` e todo o site público/Camili.
- A área privada fica em `admin/`; não adicione links públicos para ela.
- Supabase Auth com acesso apenas ao usuário administrador provisionado manualmente. Cadastro público desativado.
- Negue acesso por padrão; toda tabela privada deve ter RLS e políticas restritas à allowlist de administradores.
- Nunca inclua credenciais administrativas. A chave anon é pública, mas não substitui RLS.
- Não armazene dados da agenda em cache offline/PWA nem em armazenamento persistente do navegador.
- Valide no cliente e no banco; escape dados ao renderizar e impeça conflitos de horários no banco.
- Use apenas dados fictícios em testes. Não conecte nem publique serviços externos sem autorização.
- Não faça push, merge ou publicação sem autorização explícita.

## Protecao obrigatoria da producao - Versao 1.1

- O sistema esta em producao e possui dados reais.
- Preservar todos os registros existentes durante a atualizacao.
- Utilizar migracoes incrementais, nao destrutivas e retrocompativeis.
- Nao recriar o banco de dados.
- Nao executar DROP TABLE ou TRUNCATE em tabelas existentes.
- Nao apagar ou alterar automaticamente registros reais.
- Preservar clientes, agendamentos, pagamentos e fechamentos.
- Utilizar somente dados ficticios em ambientes de teste.
- Manter a versao atual funcionando durante o desenvolvimento.
- Exigir backup atualizado e recuperacao validada antes da publicacao.
- Considerar novos registros criados durante o desenvolvimento.
- Preservar e reforcar os controles de seguranca existentes.
- Nao executar migracoes em producao sem autorizacao explicita.
- Permitir edicoes posteriores somente por operacoes administrativas autorizadas e auditadas.
