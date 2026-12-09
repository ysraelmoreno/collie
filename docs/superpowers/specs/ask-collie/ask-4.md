# ask-4: planejador no daemon (admin.ask.plan e admin.ask.cancel)

Leia, nesta ordem: `../2026-12-09-ask-collie-design.md` (o desenho) e a **Task 4** de
`../../plans/2026-12-09-ask-collie-onda1.md`, com as secoes `Global Constraints` e `Review Focus` do mesmo plano.
Faca so essa tarefa. Os nomes, assinaturas e arquivos sao os do plano; confira cada nome no codigo antes de usar.
Se o plano estiver errado sobre o codigo, siga o codigo, mantenha a assinatura que as tarefas seguintes consomem e
registre a diferenca em `## Resultado`.

## Criterios de aceite
- Suite AskPlanCommandTests (>= 7 testes); cada teste falha sem a mudanca que prova.
- Os testes que o plano lista para a tarefa existem e provam o que o nome diz.
- Sem relogio real, `sleep` nem porta fixa em teste novo; sem `Task.sleep`/`asyncAfter` novo em `Sources/`.
- Textos do app pelo `tr("pt", "en")`.
- `scripts/check-ask-collie.sh ask-4` passa; `lint.sh` e `check-architecture.sh` passam. Nao mude o script de check.

## Resultado
