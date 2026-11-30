# lf-2: o card do laco segue o contexto da aba (a base nao mostra o da baia e mostra o seu)

Bug visto pelo dono (2026-11-29): com uma baia rodando e o dono na aba **"Paddock · base"**, o card do laco **da baia** ("Cards: planejamento da...", 1/2) aparece no canto inferior esquerdo da base; quando o laco da base aparece, ele ocupa o lugar certo. Sem relogio real nem sleep; so `swift test --filter` por nome. **Nao rode `SandboxGrantTests` nem a suite inteira.** Check: `scripts/check-bays-8.sh lf-2` (nao o altere). O laco preenche so `## Resultado`. Confira a causa no codigo citado; se nao se confirmar, pare e escreva em `## Resultado` o que viu.

## A causa
O app segue **um unico** `Work`: `WorkFeed.work` (`Sources/CollieClient/WorkFeed.swift:41`) e `LoopFloat.make(work:terminals:)` devolve "one item per running loop (`WorkFeed` follows one work, so at most one)" (`Sources/CollieApp/LoopFloat.swift:53`); `CanvasViewport.swift:272` chama `LoopFloat.make(work: client.workFeed.work, terminals: ... shown)` em **toda** aba, sem olhar o contexto. Quando o terminal dono do laco nao esta no canvas atual, o item fica sem ancora e cai como pilula no canto inferior esquerdo. Dois bugs: (1) o laco de uma baia **vaza** para a aba da base; (2) como so um laco e seguido, com a baia rodando o laco **da base nao aparece** (ou disputa o lugar).
## O que construir
- `WorkFeed` expoe **todos os works com laco rodando do cercado** (`running: [Work]`, ordem estavel por inicio; `work` continua sendo o foco para os painéis que usam um so, sem mudar o que eles fazem). Fonte: o que o daemon ja devolve (`collie work status --all`/`work.status` com os works do cercado, incluindo os de baia; confira em `WorkLoopCommands.swift`/`WorkStore`); **nao invente comando novo** se o existente der (se faltar um campo, so acrescente-o ao `Work`/a resposta, de forma aditiva e opcional).
- `LoopFloat.make(works:terminals:context:)` devolve **um item por laco rodando do contexto da aba**: a aba da **base** (contexto = o cercado, sem baia) mostra so works com `bayId == nil`; a aba de uma **baia** mostra so os works dessa baia (`bayId == bay.id`); a aba "All" mostra todos. Um work sem terminal dono visivel na aba continua indo para a pilula do canto, **mas so se pertence ao contexto da aba** (nunca um laco de outro contexto).
- Varios cards da mesma aba empilham sem se sobrepor (o primeiro ancorado ao dono quando visivel; os demais seguem a ordem; sem dono visivel, empilham na pilula do canto, uma abaixo da outra); o card do laco da base fica **sempre no topo** da pilha (decisao do dono para os futuros cards gerados por agentes).
- `CanvasViewport.syncLoopFloats` passa o contexto da aba ativa. A sidebar e a barra de abas ja agrupam por `bayId ?? paddockId`: confira que o contexto vem da mesma regra (nao duplique a regra: reuse o helper que o app ja tem, ou crie um unico).
## Criterios de aceite (testes em `LoopFloatContextTests`, >= 8; `LoopFloatTests`, `WorkFeedFollowTests`, `WorkFeedClosedLoopTests`, `SidebarBaysTests` continuam passando)
- Base com um laco da base e um da baia rodando: a aba da base devolve **so** o da base; a aba da baia devolve **so** o da baia; "All" devolve os dois.
- So o laco da baia rodando e o dono na base: a base devolve **nenhum** card (hoje devolve um na pilula).
- Dois lacos da mesma aba (ex.: dois works de baias diferentes em "All"): dois itens, ordem estavel, sem sobreposicao (posicoes distintas para a pilula).
- Laco terminado ou parado: nenhum item (como hoje).
- `WorkFeed.running` reflete a entrada e a saida de um laco (use o feed fake dos testes existentes): um laco que termina some do `running` e do card; um novo aparece.
- Os itens de uma aba onde o terminal dono esta visivel seguem ancorados a ele (lado e `leash` como hoje).
- Producao: `Sources/CollieClient/WorkFeed.swift`, `Sources/CollieApp/LoopFloat.swift`, `CanvasViewport.swift` (e, so se faltar, um campo aditivo do `Work`); `scripts/ci/lint.sh` passa; nenhum comando novo do protocolo.
## Resultado
Causa confirmada: `CanvasViewport.sync` passava `client.workFeed.work` (um só work, sem contexto) a `LoopFloat.make` em toda aba; sem dono visível o item caía na pílula da base.
- `WorkFeed.running`: todos os works do cercado com laço rodando (base e baias), por `openedAt` e id (`WorkFeed.runningLoops`); fonte é o `work.status --all` que o feed já lia (nenhum comando nem campo novo: `Work.bayId` já existia). `work` segue igual.
- `LoopFloat.make(works:terminals:context:)` filtra com `ContextTab.holds(bayId)`, a mesma regra do canvas (`CanvasScope.shownIds`); laço da base primeiro. `make(work:terminals:)` virou atalho (contexto `.todos`).
- `LoopFloat.frames(nodes:sides:sizes:viewport:)` empilha: ancorado ao lado do próprio dono (dois no mesmo nó, um abaixo do outro); pílulas no canto, uma abaixo da outra, a primeira (base) no topo. `syncLoopFloats` posiciona a pilha junta.
- Decisões: work de baia que sumiu não aparece na base (`holds` estrito, como os terminais); "o primeiro ancorado, os demais seguem" lido como cada um ancorado ao seu dono visível.
- Testes: `LoopFloatContextTests` (10) + `WorkFeedFollowTests.runningFollowsLoopsEnteringAndLeaving`; `scripts/check-bays-8.sh lf-2`, lint e arquitetura passam.
- Memória: 32C0D741 (lf-2 pendente; nada de implementação nela).
