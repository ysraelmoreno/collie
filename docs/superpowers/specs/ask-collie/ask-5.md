# ask-5: tarefa no admin.spawn e chamadas no cliente

Leia, nesta ordem: `../2026-12-09-ask-collie-design.md` (o desenho) e a **Task 5** de
`../../plans/2026-12-09-ask-collie-onda1.md`, com as secoes `Global Constraints` e `Review Focus` do mesmo plano.
Faca so essa tarefa. Os nomes, assinaturas e arquivos sao os do plano; confira cada nome no codigo antes de usar.
Se o plano estiver errado sobre o codigo, siga o codigo, mantenha a assinatura que as tarefas seguintes consomem e
registre a diferenca em `## Resultado`.

## Criterios de aceite
- Suite AskSpawnTests (>= 3 testes); cada teste falha sem a mudanca que prova.
- Os testes que o plano lista para a tarefa existem e provam o que o nome diz.
- Sem relogio real, `sleep` nem porta fixa em teste novo; sem `Task.sleep`/`asyncAfter` novo em `Sources/`.
- Textos do app pelo `tr("pt", "en")`.
- `scripts/check-ask-collie.sh ask-5` passa; `lint.sh` e `check-architecture.sh` passam. Nao mude o script de check.

## Resultado
- `admin.spawn` aceita `prompt` (`Commands.swift`, com `timeoutSeconds: 60` como o `summon`, porque o `inject` espera o
  portão de prontidão). No `CommandRouter`, depois de `ensurePaddock`, `asks.inject(to:prompt:)` como no `summon`;
  falha vira `promptError` e o spawn continua valendo. Prompt vazio ou ausente não digita nada.
- `DaemonClient.openAgent(name:preset:cwd:paddock:task:) -> String?` (sandboxed, não Shepherd, devolve o `promptError`),
  `planAsk(_:folder:) -> AskPlan` (`admin.ask.plan`, 75 s, decodifica `plan`) e `cancelAsk()` (`admin.ask.cancel`).
- `AskSpawnTests` (3): `spawnWithPromptDeliversIt` (custom `exec cat`, espera pelo `d.changed`, sem relógio),
  `spawnWithoutPromptIsUnchanged`, `refusedInjectionComesBackAsPromptError` (`exit 3` → `notRunning`). Conferido: os dois
  primeiros de entrega falham com o router antigo; o "unchanged" falha com o inject incondicional.
- Diferença do plano: nenhuma no código. `admin.ask.plan`/`admin.ask.cancel` são da Task 4, ainda não neste branch; o
  cliente só os chama.
- `scripts/check-ask-collie.sh ask-5`, `lint.sh` e `check-architecture.sh` passam.
- Memória: 685c98ce (o app executa como dono; o modelo só planeja).
