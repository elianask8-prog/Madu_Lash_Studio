# Fechamento automático da agenda

A verificação JavaScript (`checkPendingClosing`) é uma notificação de apoio: ela consulta pendências quando a área administrativa está aberta e a cada minuto enquanto a aba está visível. Ela não fecha datas, não muda estados e não cria recebimentos. Ela não é o agendador do sistema.

A migração do Bloco 05 inclui `public.agenda_auto_close_due_days()`, destinada ao agendador do banco. A função fecha somente dias cujo horário configurado já passou, que ainda não tenham fechamento e em que todos os atendimentos estejam em estado terminal (`completed`, `cancelled` ou `no_show`). Dias com atendimentos `scheduled`, `confirmed` ou `in_service` são ignorados. A rotina não atualiza `calendar_entries` nem insere pagamentos. O fechamento automático é identificado por `closed_by_system=true` e preserva o snapshot do instante do fechamento.

## Opção integrada: Supabase Cron (`pg_cron`)

Depois de validar a migração em `madu-agenda-teste` e decidir ativar o job no projeto desejado:

1. No Dashboard desse projeto, confirme o destino e habilite o módulo Cron/ extensão `pg_cron` conforme a [documentação oficial de instalação do Supabase Cron](https://supabase.com/docs/guides/cron/install).
2. No SQL Editor como `postgres`, agende a função a cada cinco minutos:

```sql
select cron.unschedule(jobid)
from cron.job
where jobname = 'agenda-close-due-days';

select cron.schedule(
  'agenda-close-due-days',
  '*/5 * * * *',
  'select public.agenda_auto_close_due_days();'
);
```

3. Verifique o job e as execuções no Dashboard Cron. Via SQL:

```sql
select jobid, schedule, command
from cron.job
where jobname = 'agenda-close-due-days';

select jobid, status, return_message, start_time, end_time
from cron.job_run_details
where jobid = (
  select jobid from cron.job where jobname = 'agenda-close-due-days'
)
order by start_time desc
limit 20;
```

O job é executado como o role que o agendou; use `postgres`, pois a execução da função está concedida somente a esse role. Horários e datas são comparados no fuso `America/Sao_Paulo`, mesmo que o cron rode em UTC. A função pode retornar zero quando não há dia apto ou quando todos os dias aguardam revisão.

Para desativar o agendamento:

```sql
select cron.unschedule(jobid)
from cron.job
where jobname = 'agenda-close-due-days';
```

Habilitar extensão e criar job são etapas separadas da migração. Confirme os limites de uso do plano do projeto; a documentação descreve a integração baseada em `pg_cron`, mas não garante uma franquia gratuita específica para todo plano.

## Alternativas sem contratar outro agendador

- **GitHub Actions agendado:** pode chamar um endpoint protegido que execute a função, sem expor a chave no código. Em repositórios públicos, runners hospedados padrão são gratuitos; repositórios privados usam a franquia do plano e podem gerar cobrança acima dela. Veja [billing e uso do GitHub Actions](https://docs.github.com/en/actions/concepts/billing-and-usage). O agendamento também depende das políticas e disponibilidade do GitHub.
- **Agendador de tarefas do computador:** custo de licença zero, mas só funciona quando o computador está ligado e conectado. Não é uma rotina confiável para um serviço que precisa operar continuamente e não deve guardar credenciais do banco em scripts ou no repositório.

A rotina continua segura sem cron: fechamentos manuais seguem disponíveis e a notificação do navegador continua apontando dias pendentes. Sem o job do servidor habilitado, porém, a data não será fechada automaticamente quando a agenda estiver fechada.
