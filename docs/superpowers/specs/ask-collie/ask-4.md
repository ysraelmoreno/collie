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

Feito em `feat(ask): planner command` (+ `test(ask): compare repo paths as strings`). Memória usada: decisão 685c98ce
(o modelo só planeja, o app executa).

- `Curator.ask` (Claude, `sonnet`, atrás de `availability(.claude)` / `Curator.admit`; fora da fila e do limite diário).
  `paidLogin` sem consentimento: `.unavailable` com "(confirme em Preferências › Memória)".
- Cancelamento (correções da tentativa 1): o pedido registra a geração **antes** do primeiro `await`; `cancelAsk` e um
  segundo `ask` a invalidam, então um cancel durante `availability` derruba o pedido antes do runner. O runner roda num
  `Task` dentro de `BoundedProcess.$killOnCancel.withValue(true)`: o cancelamento mata o `claude`. O chamador volta na hora
  por uma continuação, sem esperar o processo.
- Diferença do plano: `ErrorCode` não tem `cancelled`; pedido cancelado volta como `.conflict` "pedido cancelado".
- `admin.ask.plan {request, folder?}` → `{plan, repos}`; `admin.ask.cancel {}`; ambos `exposedToMCP: false`, prefixo
  `admin.` (só dono). Pedido vazio ou acima de 4000 caracteres recusado sem chamar o modelo. Entrada = `AskWorld` em JSON,
  repositórios cortados do fim até caber em `askInputMax`.
- `AskPlanCommandTests` (9): os 7 do plano + `aSecondAskCancelsTheFirst` e `cancelWhileCheckingAvailabilityDropsTheRequest`.
  O mundo dos testes tem paddock `old` e terminal morto `dead`: `repoRoot` e filhos em `repos`, `agent.open` em `old`
  aceito, nome `Dead` recusado. Mutações conferidas: `killOnCancel` falso, `terminals: []` e raízes sem paddocks fazem 4
  testes falharem; tirar a checagem de geração ou o `cancelAsk()` do início trava o teste correspondente.
