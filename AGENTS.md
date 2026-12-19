# Agenda Madu Lash Studio

- Trabalhe somente na branch `agenda-madu`; preserve `index.html` e todo o site público/Camili.
- A área privada fica em `admin/`; não adicione links públicos para ela.
- Supabase Auth com acesso apenas ao usuário administrador provisionado manualmente. Cadastro público desativado.
- Negue acesso por padrão; toda tabela privada deve ter RLS e políticas restritas à allowlist de administradores.
- Nunca inclua credenciais administrativas. A chave anon é pública, mas não substitui RLS.
- Não armazene dados da agenda em cache offline/PWA nem em armazenamento persistente do navegador.
- Valide no cliente e no banco; escape dados ao renderizar e impeça conflitos de horários no banco.
- Use apenas dados fictícios em testes. Não conecte nem publique serviços externos sem autorização.
- Não faça push, merge ou publicação sem autorização explícita.
