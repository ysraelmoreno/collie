# ask-6: Cmd+P e o modo @ na paleta

Leia, nesta ordem: `../2026-12-09-ask-collie-design.md` (o desenho) e a **Task 6** de
`../../plans/2026-12-09-ask-collie-onda1.md`, com as secoes `Global Constraints` e `Review Focus` do mesmo plano.
Faca so essa tarefa. Os nomes, assinaturas e arquivos sao os do plano; confira cada nome no codigo antes de usar.
Se o plano estiver errado sobre o codigo, siga o codigo, mantenha a assinatura que as tarefas seguintes consomem e
registre a diferenca em `## Resultado`.

## Criterios de aceite
- Suite AskModelTests (>= 4 testes); cada teste falha sem a mudanca que prova.
- Os testes que o plano lista para a tarefa existem e provam o que o nome diz.
- Sem relogio real, `sleep` nem porta fixa em teste novo; sem `Task.sleep`/`asyncAfter` novo em `Sources/`.
- Textos do app pelo `tr("pt", "en")`.
- `scripts/check-ask-collie.sh ask-6` passa; `lint.sh` e `check-architecture.sh` passam. Nao mude o script de check.

## Resultado

Memória usada: `685C98CE` (o modelo só planeja, o app executa; reaproveita a `CommandPalette`).

Feito: `AskModel` (`@MainActor @Observable`, guarda o `AskBarState`, executa os efeitos, é o `AskHost`) vive no
`ContentView`; `AskView` mostra o plano agrupado por `AskPreview.group`, caminho relativo à home, tarefa inteira,
estado de cada passo e "Copiar tarefa" em `undelivered`; menu "Pedir ao Collie…" com `⌘P`; a paleta troca a lista pelo
`AskView` quando o texto começa com `@`. Testes: `AskModelTests` (5).

Correções da tentativa 1 (revisor):
- O cercado criado vem da resposta do `paddock.create`, não do espelho `client.paddocks` (alimentado por
  `ui.events`, sem ordem garantida). `DaemonClient.createPaddock` agora devolve o `Paddock` (`@discardableResult`; os
  chamadores antigos não mudam). O falso do teste nunca põe o cercado criado em `paddocks`.
- Busca de cercado sem diferenciar maiúsculas, num helper só (`AskModel.paddock(_:)`); sem achar, `go` falha o passo e
  nada é selecionado (nunca `select(nil)`). Teste `paddockNamesMatchWithoutCaseAndAMissingOneSelectsNothing`.

Diferenças do plano:
- O protocolo do plano (`planAsk`, `cancelAsk`, `createPaddock`, `openAgent`, `paddocks`, `select`) é `AskBackend`,
  com `message` a mais (o alerta) e `createPaddock(name:repo:) -> Paddock`. Quem o implementa no app é
  `PaddockActions` (já tem `client`, `select` que grava o atual e `message` do alerta), sem tipo adaptador.
- Decisão: `CommandGroup(replacing: .printItem) {}` tira o "Imprimir…" do sistema, que também usa `⌘P`. O app não
  imprime nada.
- Teste extra além dos quatro do plano (o do revisor). `swift build` sem aviso novo.
