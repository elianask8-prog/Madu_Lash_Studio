# Plano final do Bloco 05

## Aprovação de teste

1. Executar `tests/run_final_validation.py` em `madu-agenda-teste` após 001 e 002.
2. Exigir PASS em concorrência, UI, consistência de datas e restauração exata do baseline. Investigar qualquer SQLSTATE inesperado, erro de console ou manifesto pendente antes de continuar.
3. Confirmar manualmente no Dashboard de teste que seguem presentes apenas o fixture legado documentado e nenhuma linha residual em `private.agenda_financial_context`.

## Banco definitivo

Depois da aprovação de teste e de backup recuperável:

1. Confirmar projeto e UUID da administradora no Dashboard definitivo, sem reutilizar os dados de teste.
2. Aplicar a migração 001 e, em seguida, a migração incremental 002 uma única vez pelo SQL Editor, preservando registros e snapshots existentes.
3. Fazer verificações somente leitura de RLS, permissões, pagamentos legados marcados com data estimada, snapshots preservados e contexto financeiro vazio. Não executar fixtures 04/06 no definitivo.
4. Atualizar apenas os arquivos privados da agenda para a revisão compatível com 002 e manter o `admin/config.js` definitivo vinculado ao projeto definitivo.
5. Fazer login manual da administradora e um recebimento/fechamento controlado conforme os procedimentos aprovados pela responsável.

## Publicação

Publicação, commit, push e merge permanecem fora desta automação. Antes de publicar, revisar o diff, confirmar que `index.html` público e o site Camili não mudaram, e obter aprovação final explícita.
