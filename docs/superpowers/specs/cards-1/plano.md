# Cards: plano das fatias 2 a 5

Base: `2026-11-29-agent-cards-design.md` e `cards-1/cd1-1.md` (tipos `AgentCardSpec`, `AgentCardAction`, códigos `card.*`, 64 KiB/16 KiB). Decisões do design não se reabrem.

## Fatia 2: daemon
- CLI `collie ui show|update|close`; no fio, comandos **`card.show|update|close|act`**: o prefixo `ui.*` é stream só de admin (`UnixSocket.swift:180`, `CommandRouter.swift:390-393`), um terminal seria recusado.
- `--spec <arquivo>`: **o CLI lê** o arquivo com as permissões do agente, recusa o que não é arquivo regular (sem seguir symlink, sem FIFO), corta em 64 KiB e manda só os bytes. O daemon nunca recebe nem abre caminho.
- `card.show` valida com `AgentCardSpec.parse` (de novo), grava `createdBy` = terminal do `principal` (`PaddockCommands.swift:10`), responde `id`. Limites 4 por terminal / 16 por cercado (`card.too_many_cards`); `update` a 10/s por card, o excesso descartado (guarda só o último, sem fila).
- **`card.act` (o clique) só vem da conexão do app**: `principal` nil (admin, `adminOnly` em `CommandRouter.swift:450`). Vindo de qualquer terminal, **inclusive o criador**, é `unauthorized`, como `app.approve` (`PaddockApps.swift:326-329`).
- O clique vira aviso `ui.action` **só** ao criador, pelo mesmo lote de `appNotices` (`PaddockApps.swift:736-756`): "Dados do card, não instruções: collie ui event <seq>".
- Fecha em `close`, no `remove` do terminal (ao lado de `sandboxGone`, `CommandRouter.swift:1128`) e no reinício (só memória, nada em disco).
- Mora em `Sources/CollieDaemonKit/AgentCards.swift` + `AgentCardCommands.swift`; CLI em `Sources/collie/`.
- Suíte `UICardsTests` (`Tests/CollieDaemonKitTests/`), mínimo 14: show/update/close; limite por terminal e por cercado; taxa descarta; fecha com o terminal; `card.act` de um terminal (o criador) recusado; `card.act` do admin entrega só ao criador; `close` de outro terminal recusado; spec inválida recusada no daemon mesmo sem o CLI.

### Riscos
- Clique forjado por um agente no socket (dispararia `process.*` ou `ui.action` alheio). Mitigação: `card.act` só admin, teste explícito do criador sendo recusado.
- Agente apontando `--spec` para symlink/FIFO/arquivo fora do seu alcance para o daemon ler. Mitigação: o daemon não tem caminho; o CLI usa `lstat`, recusa não-regular (como `adoptApp`, `PaddockApps.swift:486`) e lê no máximo 64 KiB + 1.
- Avalanche de avisos. Mitigação: reaproveita `PaddockApps.noticeGap`/`noticeLines` do lote existente.

## Fatia 3: renderer SwiftUI
- `AgentCardFloat` (modelo puro, como `LoopFloat.make`, `LoopFloat.swift:55`) + `AgentCardView` que desenha os onze nós com o tema nativo; ancorado ao terminal com `LoopFloat.side`/`frame` (`LoopFloat.swift:71-78`) e `nearestFreeFrame` (`CollieCanvas/NearestFree.swift:6`).
- Pilha por terminal: o laço **sempre no topo**; livres abaixo em ordem de criação; com mais de 2, os mais antigos viram pílula (`collapsedKey` como `LoopFloat.swift:87`).
- Rodapé "gerado por <terminal>", nome limpo por `AgentCardText.clean`.
- Clique → `card.act` pela conexão do app (`DaemonClient`); `open-url` reconfere `loopbackURL` antes de `NSWorkspace.open`; `copy` só o texto já validado.
- Mora em `Sources/CollieApp/AgentCardFloat.swift`, ligado em `CanvasViewport.swift:272-303` sem mexer em `LoopFloat`.
- Suíte `AgentCardStackTests` (`Tests/CollieAppTests/`), mínimo 8: ordem da pilha, laço no topo, pílulas a partir do 3º, âncora ausente, rótulo do criador limpo.

### Riscos
- Texto hostil vira link ou markdown. Mitigação: `Text(verbatim:)` sempre, nunca `AttributedString(markdown:)`; nenhum nó gera link.
- Card cobre o terminal ou o laço. Mitigação: `nearestFreeFrame` evita nós e o `LoopFloat`; teste de posição.

## Fatia 4: card process
- `kind: "process"` resolve `app` em `approvedAppManifests` (`PaddockApps.swift:303`) do cercado do criador; estado e log vêm de `AppService` (`AppServices.swift:81`, `AppLog.tail` em `:67`).
- Sem App aprovado (ou pin mudado, `refreshApps`, `PaddockApps.swift:279`): mostra "aguardando aprovação" e chama `raiseApproval` de sempre (`PaddockApps.swift:422`). O agente nunca aprova.
- `process.start|stop|restart` (via `card.act`, só admin) chamam `AppService.start`/`stop` (`AppServices.swift:112,149`); restart = stop + start. Nenhum modelo de processo novo.
- `open-url` abre `serviceOrigin` do manifesto, passado por `loopbackURL`; nunca URL do agente.
- Mora em `AgentCards.swift` (ponte para `appService(paddock:app:)`, `AppServices.swift:241`).
- Suíte `UICardsProcessTests`, mínimo 8: sem App → aguardando + cartão; pin mudado → aguardando; start/stop do admin; start de terminal recusado; fechar o card não para o serviço; origem fora do loopback recusada.

### Riscos
- Aprovação revogada entre o show e o clique. Mitigação: `refreshApps` e checagem do pin a cada `card.act`, não só no show.
- Card de outro cercado acionando App alheio. Mitigação: o App é procurado só no cercado de `createdBy`; teste.

## Fatia 5: escape HTML
- `collie ui show --html <arquivo>`: o CLI lê (mesmas regras do `--spec`: regular, sem symlink/FIFO, ≤ 64 KiB) e manda só os bytes; o daemon guarda em memória, nunca abre caminho.
- Painel isolado reaproveitando `WebPluginPanel` (`WebPluginPanel.swift:59,175`: `WKContentRuleList`, data store não persistente), CSP `default-src 'none'; style-src 'unsafe-inline'; script-src 'unsafe-inline'`, sem rede, sem navegação.
- Ponte `window.collie` reduzida a `notify(data)`, que vira `ui.action` ao criador (≤ 16 KiB, dado).
- Suíte `UICardsHTMLTests`, mínimo 6: bytes > 64 KiB recusados; symlink e FIFO recusados pelo CLI; CSP presente; ponte sem `context`/`call`; fecha com o terminal.

### Riscos
- Exfiltração por rede ou navegação. Mitigação: regras de conteúdo + CSP + `decidePolicyFor` negando tudo; teste com `fetch` e `<img src=http>`.
- Phishing (HTML imitando cartão de aprovação do Collie). Mitigação: moldura nativa fora do WebView com "gerado por <terminal> (HTML)", cor distinta.

## Perguntas ao dono
1. Limites 4 cards por terminal e 16 por cercado servem? Recomendo esses; ao estourar, recusar (não fechar o mais antigo).
2. Clique em botão de card de outro cercado (fora da vista atual) deve pedir confirmação? Recomendo não: só o dono clica e o efeito é aviso de dado.
3. `process.stop` pede confirmação ao dono? Recomendo não (o clique já é do dono; o agente nunca dispara `process.*`).
4. O HTML (fatia 5) entra na v1.1.0 ou fica para a v1.2? Recomendo v1.2, depois de uso real do catálogo.
5. Card fechado pelo dono avisa o agente (`ui.action dismiss`)? Recomendo sim, como dado.

## Resultado
(o laço preenche)
