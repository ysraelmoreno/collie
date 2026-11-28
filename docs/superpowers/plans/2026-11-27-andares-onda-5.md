# Andares, onda 5 (etapa 4: risco, `auto`, curador e card de decisão) Implementation Plan

> **For agentic workers:** execução pelo laço do Collie (`collie work run`): cada tarefa abaixo é um arquivo de spec com um check que começa vermelho (`scripts/check-andares-5.sh r5-1|r5-2|r5-3|r5-4|r5-5`). Dentro de cada tarefa o ciclo é TDD (teste falhando, implementação, teste passando, commit). Alternativas: superpowers:subagent-driven-development ou superpowers:executing-plans.

**Goal:** Depois do verde do pre-check, o landing decide por risco: sem `factory.land.auto` **sempre pergunta** (card no app, o dono aprova); com `auto`, aterrissa sozinho só se o diff cabe em `maxFiles/maxLines` e não toca `denyPaths`; um curador (agente que só julga) pode **subir** o risco para `ask`, nunca baixar; qualquer falha do curador é `ask`.

**Architecture:** Três peças separadas, para o "só sobe" ser verificável: (1) a **regra determinística** `AndarRisk.decide` (pura, sobre as estatísticas do diff **que entra**: `base^{tree}..treeHash` do pre-check, não o diff da branch), (2) o **curador** `AndarCurator.judge`, que devolve só `ok` ou `ask` (o tipo não tem como produzir "auto") e roda pelo **mesmo mecanismo das personas de revisão** (cópia do commit em pasta própria, terminal revisor sem tarefa, nonce, JSON de veredito lido por `ReviewVerdict.parse`), sem ocupar vaga do `andares.maxChecks`, e (3) a **composição** `AndarRisk.combine`, onde `ask` é absorvente. O resultado `ask` vira um **card** persistido no andar (`Andar.decision`), respondido por comando admin do app.

**Tech Stack:** Swift 6 (SwiftPM), Swift Testing (`@Suite`, `@Test`), módulos CollieCore, CollieProtocol, CollieDaemonKit; git real em repositórios temporários e `LoopHost` falso (sem modelo, sem rede) nos testes.

**Spec:** `docs/superpowers/specs/2026-11-26-andares-design.md` ("Fluxo de landing" item 2; "Decisões que tomei": o curador não ocupa vaga; "Validação" etapa 4). Depende da onda 4 (`docs/superpowers/plans/2026-11-27-andares-onda-4.md`): pre-check, `AndarLand`, `AndarBlock`, `andar.land`, `admin.andar.land`.

## Global Constraints
- Ondas 1 a 4 existem; **não as repita**. A onda 5 só acrescenta a decisão entre o verde e a aterrissagem.
- **O curador não baixa risco, nunca**: `AndarCurator.Verdict` tem só `.ok` e `.ask`; `combine` é a única função que junta; um teste exaustivo cobre todas as combinações. Falha, timeout, recusa de convocar, texto vazio, JSON inválido, nonce errado, persona trocada, `approve` com blocker/major: tudo é `ask`.
- `auto` ausente = **sempre pergunta**, em qualquer tamanho de diff. Mesmo com `auto`, um diff que toca `collie-work.json` ou `.collie/**` **sempre pergunta** (a regra do landing não se afrouxa por commit do agente; mesmo espírito da hb1), além dos `denyPaths` do dono.
- **Push nunca é automático**, inclusive com `auto` (a aterrissagem aqui é local, no cercado).
- Estatística do diff falhou (git erro, saída cortada) = `ask`. Arquivo binário conta como estourar `maxLines` (= `ask`).
- Comando novo de terminal: nenhum. Os de resposta do card são `admin.*` (canal do app; token de terminal recusado). Nenhum comando de terminal de agente altera harness nem `factory.land`.
- Persistência retrocompatível (campo novo opcional, decode leniente); nome `Andar`/`andarId`; strings novas por `tr(pt, en)`.
- Sem relógio real nem sleep nos testes; só `swift test --filter`; nunca a suíte inteira; sem modelo real e sem rede nos testes.

## Review Focus
- O curador responde "ok" a um diff que toca um `denyPaths`, passa dos limites ou sem `auto`: continua `ask` (o curador nem é chamado nesses casos; um teste conta as convocações).
- O curador responde algo que **parece** um veredito no próprio diff (injeção): o nonce e o marcador de fim do pedido recusam; vira `ask`.
- O card respondido com "permitir" aterrissa **o que foi mostrado**: se o andar ganhou commit depois do card, o card morre e o dono é avisado; se só a base andou, o fluxo refaz o pre-check (onda 4) e aterrissa se verde.
- Um terminal de agente não responde card nem lê o token admin.
- O curador roda numa cópia só leitura do commit, fora da worktree do andar e do cercado; nada que ele escreva chega ao repositório; o terminal dele é dispensado e a pasta apagada em qualquer desfecho.
- O curador não ocupa vaga de `andares.maxChecks` (contagem no teste) e não segura o lock por repositório.

## File Structure
- `Sources/CollieCore/FactoryProfile.swift` (modify): `LandRules.auto: LandAuto?`, `LandRules.curator: Bool`.
- `Sources/CollieCore/Workspace.swift` (modify): `AndarDecision`, `Andar.decision`.
- `Sources/CollieDaemonKit/Work/AndarRisk.swift` (create): estatísticas do diff, `decide`, `combine`.
- `Sources/CollieDaemonKit/Work/AndarCurator.swift` (create): persona embutida, pedido, leitura do veredito.
- `Sources/CollieDaemonKit/Work/AndarLand.swift` (modify): `AndarLandFlow` decide depois do verde.
- `Sources/CollieDaemonKit/AndarCommands.swift` (modify): `andar.land` com decisão; `admin.andar.cards`/`admin.andar.answer`.
- `Sources/CollieProtocol/Commands.swift` (modify): specs `admin.andar.cards` e `admin.andar.answer`.
- Testes novos em `Tests/CollieCoreTests` e `Tests/CollieDaemonKitTests`.

## Ordem
r5-1 (config `auto`/`curator`) → r5-2 (regra determinística) → r5-3 (curador) → r5-4 (fluxo e card persistido) → r5-5 (comandos de resposta). Cada uma depende só das anteriores.

## Tarefas
Cada tarefa é um spec em `docs/superpowers/specs/andares-5/r5-N.md` com o check `scripts/check-andares-5.sh r5-N`. Interfaces:
- **r5-1 produz:** `LandRules.auto: LandAuto?` (`maxFiles`, `maxLines`, `denyPaths`), `LandRules.curator: Bool`.
- **r5-2 produz:** `AndarDiffStats.read(...)`, `AndarRisk.decide(stats:rules:) -> AndarRisk.Decision`, `AndarRisk.combine(_:_:)`.
- **r5-3 produz:** `AndarCurator.judge(...) async -> AndarCurator.Verdict` (`ok` | `ask([String])`).
- **r5-4 produz:** `AndarDecision`, `Andar.decision`, `AndarLandFlow.afterGreen(...)`, a resposta de `andar.land` com `decision: "auto"|"ask"`.
- **r5-5 produz:** `admin.andar.cards`, `admin.andar.answer`.

## Self-review
- Spec, etapa 4: sem `auto` sempre pergunta (r5-2, r5-4); com `auto` dentro dos limites aterrissa sozinho (r5-4); curador "ok" não derruba `denyPaths` (r5-2 + r5-3 + r5-4); curador inválido pergunta (r5-3); card e resposta (r5-4, r5-5).
- Fora desta onda: a **tela** do card e do chip (onda de UI; aqui só os dados e os comandos admin), push e PR (onda 6) e qualquer teto diário de auto-landing de andar (o design não pede; o `autoLandPerDay` do cercado-fábrica é de outro mecanismo).
- Suposição a conferir pelo construtor: `host.summonReviewer(name:for:loop:cwd:)` pede um `Work` e um `WorkLoopState` (`WorkLoop.swift:74`) e o landing de andar não tem `Work`; o spec r5-3 manda criar uma conformidade `AndarLandHost` (ou uma sobrecarga) que dê ao revisor o mesmo sandbox estrito, sem inventar tarefa.
- Proporção: o plano é um índice; o código vive nos specs e nos testes.
