# Andares, onda 2 (o andar no app: lateral, abas, aba Todos, barra e ⌘K) Implementation Plan

> **For agentic workers:** execução pelo laço do Collie (`collie work run`): cada tarefa abaixo é um arquivo de spec com um check que começa vermelho (`scripts/check-andares-2.sh w2-1|…|w2-6`). Dentro de cada tarefa o ciclo é TDD (teste falhando, implementação, teste passando, commit). Alternativas: superpowers:subagent-driven-development ou superpowers:executing-plans.

**Goal:** O dono vê e usa os andares no app, como no protótipo aprovado "Todos e abas" (`docs/pages/andares/3-hibrido.html`): seção "Andares" na lateral, abas `Todos · Cercado base · <andar>…`, um canvas por andar, a aba Todos com um quadro por contexto, a barra do andar com estado e botões, ⌘K e o ponto "espera você". Só o que existe: criar e descartar andar. Aterrissar e Abrir PR aparecem **desabilitados** ("chega na próxima onda").

**Architecture:** O daemon passa a espelhar `Workspace.andares` para o app (snapshot + eventos `andar`/`andarRemoved`, como `paddock`/`paddockRemoved`) e ganha comandos admin (`admin.andar.list|new|drop`, `admin.spawn --andar`). O app guarda o andar em `DaemonClient.andares`. Toda a lógica nova é **modelo puro** (enums e structs em `CollieApp`/`CollieCanvas`, como `SidebarModel` e `AgentTree`), testada sem tela; as views só desenham o modelo. A aba é estado de view do cercado (não vai ao daemon). A aba Todos **não move nenhum terminal**: ela projeta o canvas de cada contexto num quadro (`BoardLayout`); o canvas de um andar é o mesmo `CanvasState` filtrado (`shown`) pelo escopo da aba.

**Tech Stack:** Swift 6 (SwiftPM), Swift Testing (`@Suite`, `@Test`), SwiftUI/AppKit só nas views; módulos CollieCore, CollieProtocol, CollieClient, CollieCanvas, CollieApp, CollieDaemonKit.

**Spec:** `docs/superpowers/specs/2026-11-26-andares-design.md` (seção "Canvas e CLI"), protótipo `docs/pages/andares/3-hibrido.html` (comparação em `docs/pages/andares/index.html`), lateral única `docs/superpowers/specs/2026-11-26-lateral-unica-design.md`. A onda 1 (`docs/superpowers/plans/2026-11-26-andares-onda-1.md`) já está na main.

## Global Constraints
- **Nada de landing.** Aterrissar e Abrir PR são botões **desabilitados** com a dica `tr("chega na próxima onda", "arrives in the next wave")`; nenhum comando `andar.land`/`andar.pr` nasce aqui. Os estados `pronto`…`aterrissado` existem no modelo (onda 1) e o app os desenha (chip), mas nada os produz ainda.
- Persistência retrocompatível: o campo novo do snapshot é opcional com decode leniente (`Lossy`, como `lots`); um daemon antigo sem `andares` abre com lista vazia; um app antigo ignora o evento novo (additive).
- Nome: `Andar`/`andarId`/`andares`; nunca `floor`. Textos para o usuário: "andar".
- Comandos novos: **admin-only** (`admin.andar.*`), `exposedToMCP: false`; nenhum terminal de agente os alcança. Só o app (token admin, fora de terminal Collie) cria ou descarta andar pela UI. `andar.*` do Shepherd (onda 1) não muda.
- Strings novas via `tr(pt, en)`; suítes de texto sob `.appPT` (`AppPTScope`) ou `.appEN`.
- Sem relógio real nem sleep nos testes; a confirmação em 2 cliques de "Descartar" **não tem tempo**: ela desarma ao mudar de aba, de andar ou de ação.
- Só `swift test --filter` das suítes novas/tocadas; nunca a suíte inteira. O layout visual é conferido pelo dono no app real (os testes não cobrem pixel).
- Mudança no daemon (w2-1) exige bundle e instalação e revisão independente antes (regra do projeto).

## Review Focus
- Daemon antigo + app novo (e o inverso): sem `andares` no snapshot o app mostra "Nenhum andar"; um evento desconhecido não derruba o stream.
- Um terminal de andar **nunca** aparece na árvore do cercado base nem no canvas "Cercado · base" (hoje `AgentTree.rows` e `visibleTerminals` filtram só por `paddockId`).
- Descartar com terminal aberto, commit não aterrissado ou sujeira: a UI só chama `admin.andar.drop` (que guarda o patch, a1); a confirmação diz isso. Falha do daemon aparece, o andar não some da lista.
- Na aba Todos, nada se sobrepõe e **nenhum terminal muda de posição por causa de outro andar**; arrastar um nó em Todos grava o frame dele no espaço do próprio contexto.
- Andar cuja worktree sumiu (`missing: true`): chip de aviso; a lista não quebra.
- A aba escolhida volta a "Todos" quando o andar some (descartado em outro lugar, daemon sem ele).
- ⌘K e a lateral oferecem as mesmas ações que a barra (uma só fonte: `AndarAction`).

## File Structure
- `Sources/CollieCore/StreamFrames.swift` (modify): `WorkspaceSnapshot.andares`, `WorkspaceEvent.andar/andarRemoved`.
- `Sources/CollieProtocol/Commands.swift` (modify): `admin.andar.list|new|drop`, `andar` no `admin.spawn`.
- `Sources/CollieDaemonKit/AndarCommands.swift`, `CommandRouter.swift` (modify): comandos admin e eventos.
- `Sources/CollieClient/DaemonClient.swift` (modify): `andares`, `apply`, `newAndar`, `dropAndar`, `andarInfo`, `spawn(andar:)`.
- `Sources/CollieApp/SidebarModel.swift`, `AgentTree.swift`, `Sidebar.swift` (modify): seção Andares.
- `Sources/CollieApp/AndarActions.swift` (create): `NewAndarForm`, `AndarActions` (criar, descartar em 2 cliques).
- `Sources/CollieApp/ContextTabs.swift` (create): `ContextTab`, `ContextTabs`, `CanvasScope`.
- `Sources/CollieApp/AndarBar.swift` (create): `AndarAction`, `AndarBar` + view.
- `Sources/CollieCanvas/BoardLayout.swift` (create): layout puro dos quadros.
- `Sources/CollieApp/TodosBoards.swift` (create): projeção Todos (nó → retângulo exibido, e o inverso).
- `Sources/CollieApp/AndarPalette.swift` (create): `AndarPalette`, `AndarNeeds`.
- `Sources/CollieApp/CanvasViewport.swift`, `CollieApp.swift` (modify): escopo da aba no canvas, abas, paleta.
- Testes novos em `Tests/CollieCoreTests`, `CollieDaemonKitTests`, `CollieClientTests`, `CollieCanvasTests`, `CollieAppTests`.

## Ordem
w2-1 (daemon e cliente) → w2-2 (lateral) → w2-3 (abas e canvas por andar) → w2-4 (barra e botões) → w2-5 (aba Todos) → w2-6 (⌘K e "espera você"). Cada uma depende só das anteriores.

## Tarefas
Cada tarefa é um spec em `docs/superpowers/specs/andares-2/w2-N.md` com o check `scripts/check-andares-2.sh w2-N`. Interfaces:
- **w2-1 produz:** `DaemonClient.andares: [Andar]`, `AndarInfo` (commits, terminais, `missing`), `client.newAndar(paddock:name:from:)`, `client.dropAndar(paddock:name:)`, `client.andarInfo(paddock:)`, `client.spawn(…, andar:)`.
- **w2-2 consome** w2-1 e **produz:** `SidebarModel.andarGroups(…) -> [AndarGroup]`, `AndarState.label/chip`, `AgentTree.rows(…, andar:)`, `NewAndarForm`.
- **w2-3 consome** w2-2 e **produz:** `ContextTab`, `ContextTabs.tabs(…)`, `CanvasScope.shownIds(…)`, a escolha de aba por cercado.
- **w2-4 consome** w2-1 e w2-3 e **produz:** `AndarAction` (`id`, `title`, `enabled`, `hint`, `destructive`), `AndarBar.model(…)`, `AndarActions.perform`, confirmação em 2 cliques.
- **w2-5 consome** w2-3 e w2-4 e **produz:** `BoardLayout.stack(…)`, `TodosBoards.projection(…)`.
- **w2-6 consome** w2-2 a w2-4 e **produz:** `AndarPalette.commands(…)`, `AndarNeeds.count(…)` (ponto na aba e no quadro) e o rótulo de contexto nos cartões "Precisa de você".

## Self-review
- Spec/protótipo: lateral (seção, grupos, chip, ⋯, "Novo andar…") em w2-2; abas e canvas por andar em w2-3; barra e botões em w2-4; aba Todos em w2-5; ⌘K ("Ir para andar", "Novo andar…") e ponto "espera você" em w2-6. O cartão "Precisa de você" ganha só o rótulo do contexto; o **cartão de landing** do protótipo (passos, risco, aprovar) fica para a onda 4.
- Fora: Aterrissar/Abrir PR/Ver diferenças com a base funcionais, "Já foi mergeado", o laço do andar (onda 3). O laço **do cercado** continua no canvas da aba base; o laço de um andar só aparece quando a onda 3 existir (o `LoopFloat` segue o terminal que o roda, então já cairá na aba certa).
- Proporção: o plano é um índice; o código vive nos specs e nos testes.
