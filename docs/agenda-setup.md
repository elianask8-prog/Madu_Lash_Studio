# Configuração da agenda privada

## Supabase

1. Crie um projeto Supabase pela conta da Madu e habilite HTTPS. Nada é criado automaticamente por este repositório.
2. Em **Authentication → Providers / Sign In**, desative cadastro (Signups) e login anônimo. Em **Authentication → URL Configuration**, restrinja URLs ao domínio HTTPS de produção e ao endereço local de desenvolvimento.
3. Em **Authentication → Users**, crie manualmente o único usuário administrador com e-mail controlado pela Madu e senha forte. Não existe fluxo de cadastro público.
4. Confirme que o UUID da conta Auth é `c2e9aae3-e02c-42b3-b6f6-a5c77044c2e8`. O `insert` da allowlist já está ativo no fim de `supabase/schema.sql`. Execute o arquivo completo no **SQL Editor**; este é o instalador consolidado único e termina com `COMMIT`.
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
