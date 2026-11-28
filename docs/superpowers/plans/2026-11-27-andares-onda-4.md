# Andares, onda 4 (etapa 3: landing validado) Implementation Plan

> **For agentic workers:** execução pelo laço do Collie (`collie work run`): cada tarefa abaixo é um arquivo de spec com um check que começa vermelho (`scripts/check-andares-4.sh l4-1|l4-2|l4-3|l4-4|l4-5|l4-6`). Dentro de cada tarefa o ciclo é TDD (teste falhando, implementação, teste passando, commit). Alternativas: superpowers:subagent-driven-development ou superpowers:executing-plans.

**Goal:** Um andar volta para a base do cercado por um landing validado pela factory: pre-check por merge temporário simulando o `mode`, sem conflito e com `land.tests` verde, aterrissagem só do par (commit da base, commit do andar) com a árvore resultante conferida; todo motivo de espera vira `bloqueado(motivo)` com mensagem clara, sem perder o pre-check.

**Architecture:** O landing **estende** o que existe, não cria pipeline paralelo. Regras vêm de `factory.land` no `collie-work.json` **lido do commit da base do cercado** (`WorkConfigFile.config(base:dir:)`), nunca da worktree do andar. O pre-check usa uma worktree temporária e detached do daemon (prefixo `precheck-`, criada e removida sob o lock por repositório, marcada como as lanes) e uma função única `AndarMergeSim.apply(mode:)` que o landing real reusa no integrador do cercado (`PaddockIntegrators`, um por cercado, espera até 10 min como `FieldLand`). O verde guarda `AndarPrecheck` (baseCommit, andarHead, treeHash, mode); na aterrissagem o tip da base e o hash da árvore têm de bater, senão `base-mudou` refaz (no máximo 2 vezes). O `land.tests` roda por uma costura `AndarCheckRunner` cujo padrão usa o runner sandboxado e a fila `andares.maxChecks` (com prioridade de pre-check) que a onda 3 entregou.

**Tech Stack:** Swift 6 (SwiftPM), Swift Testing (`@Suite`, `@Test`), módulos CollieCore, CollieProtocol, CollieDaemonKit; git real em repositórios temporários nos testes.

**Spec:** `docs/superpowers/specs/2026-11-26-andares-design.md` (seções "Fluxo de landing", "Entrega em etapas", "Decisões que tomei", "Validação (aceite)", "Riscos"). Este plano cobre os itens 1 e 3 do fluxo (pre-check e aterrissagem) e os motivos de `bloqueado`; **o item 2 (risco, `auto`, curador, card) é a onda 5** e o item 4 (PR) a onda 6.

## Nomes reais da onda 3 (use estes)
- Limite: `andares.maxChecks` em `collie-work.json`; fila `CheckGate` (`Sources/CollieDaemonKit/Work/CheckGate.swift`) com `Priority { landing, loop }`, `withSlot(_:_:)`; a espera de vaga é contada em `RouterLoopHost.check` por `CheckWaitBox` (não some a espera à mão).
- `PaddockIntegrators` já tem `beginLanding/endLanding/isLanding(branch)`; a onda cria `beginAndarLanding` ao lado, sem mexer no fluxo do `FieldLand`.

## Global Constraints
- Ondas 1 a 3 existem (entidade `Andar`, `andar new|list|get|drop`, `summon --andar`, `andarBusy`, UI, um laço por andar, lock por repositório, `andares.maxChecks` com prioridade de pre-check, lease de dispositivo): **não as repita**; consuma-as. Se um nome da onda 3 diferir do citado aqui, use o que existe e registre no `## Resultado`.
- Nome `Andar`/`andarId`/`andares`; nunca `floor`. Strings novas por `tr(pt, en)`.
- Persistência retrocompatível: campo novo opcional, chave em `CodingKeys`, decode leniente (`try?`/`decodeIfPresent`); um estado, motivo ou modo desconhecido (de um build mais novo) nunca derruba o workspace.
- `factory.land` é lido **só** do commit da base do cercado. Nenhum comando de terminal de agente altera a harness nem `factory.land`; comando novo de terminal só `shepherdOnly: true, exposedToMCP: false`; aterrissar é do dono (admin do app) nesta onda.
- Nunca resolver conflito sozinho. Nunca mexer na árvore suja da base. Falha de landing deixa o último pre-check válido.
- O pre-check e o landing usam o git do daemon (`laneGit`, sem perfil), nunca o terminal do agente; testes de git em repositórios temporários reais (como `LaneWorktreeTests`), sem rede.
- Sem relógio real nem sleep nos testes (relógio e espera injetados); só `swift test --filter` dos testes novos/tocados; nunca a suíte inteira.

## Review Focus
- O verde de um par **nunca** autoriza outro par: base mudou, andar ganhou commit, `mode` ou `land.tests` mudou entre o verde e a aterrissagem, ou o hash da árvore diferiu: refaz, nunca aterrissa.
- `collie-work.json` alterado **dentro do andar** (afrouxando `factory.land`) não muda a regra deste landing; o dono o vê no landing seguinte.
- Cancelar `verificando` (ou o daemon cair no meio) remove a worktree temporária e não deixa estado `verificando` órfão nem lock preso; o último pre-check válido continua.
- Dois andares aterrissando ao mesmo tempo: o integrador do cercado serializa; o segundo refaz o pre-check porque a base mudou.
- Mensagens de `bloqueado` dizem o que o dono faz depois (refazer o merge no andar, ver o teste, esperar).
- Um agente de terminal não consegue aterrissar nem alterar regras: só o admin do app.

## File Structure
- `Sources/CollieCore/Workspace.swift` (modify): `Andar.blockedReason`, `Andar.precheck`, `AndarBlock`, `AndarPrecheck`, transições.
- `Sources/CollieCore/FactoryProfile.swift` (modify): `factory.land` (`LandRules`).
- `Sources/CollieCore/ProjectWorkConfig.swift` (modify): valida `land.areas` contra `areas`.
- `Sources/CollieDaemonKit/Work/LaneWorktree.swift` (modify): worktree temporária `precheck-*`, `isLane` a inclui.
- `Sources/CollieDaemonKit/Work/AndarMergeSim.swift` (create): merge simulado por `mode`, hash da árvore.
- `Sources/CollieDaemonKit/Work/AndarPrecheck.swift` (create): fluxo do pre-check e `AndarCheckRunner`.
- `Sources/CollieDaemonKit/Work/AndarLand.swift` (create): aterrissagem no integrador do cercado, `base-mudou`, bloqueios.
- `Sources/CollieDaemonKit/AndarCommands.swift` (modify): `andar.ready`, `andar.land` e `admin.andar.land`.
- `Sources/CollieProtocol/Commands.swift` (modify): specs dos comandos.
- Testes novos em `Tests/CollieCoreTests` e `Tests/CollieDaemonKitTests`.

## Ordem
l4-1 (estados e persistência) → l4-2 (config `factory.land`) → l4-3 (pre-check por merge temporário) → l4-4 (aterrissagem, hash da árvore, fila e `base-mudou`) → l4-5 (bloqueios e mensagens) → l4-6 (comandos). Cada uma depende só das anteriores.

## Tarefas
Cada tarefa é um spec em `docs/superpowers/specs/andares-4/l4-N.md` com o check `scripts/check-andares-4.sh l4-N`. Interfaces:
- **l4-1 produz:** `AndarBlock` (enum de motivos com detalhe), `AndarPrecheck`, `Andar.blockedReason`/`.precheck`, `Andar.State.canGo(to:)`, `Andar.State.label`.
- **l4-2 produz:** `FactoryProfile.landing: LandRules?` (`tests: LandTests`, `mode: LandMode`, `base: LandBase`, `areas: [String]`), `AndarLandConfig.load(paddock:) async -> Result<LandRules?, ProtocolError>`.
- **l4-3 consome** l4-1, l4-2 e **produz:** `AndarMergeSim.apply(...)`, `AndarPrecheckRunner.run(...) async -> AndarPrecheck.Outcome`, `AndarCheckRunner` (costura), `LaneWorktree.createPrecheck`.
- **l4-4 consome** l4-3 e **produz:** `AndarLand.land(...) async -> AndarLand.Outcome` (`landed(sha:)`, `redo`, `blocked(AndarBlock)`).
- **l4-5 consome** l4-1, l4-4 e **produz:** `AndarBlock.message`, `AndarLand.gates(...)` (harness, base-suja, base-protegida, integrador-ocupado).
- **l4-6 consome** tudo e **produz:** `andar.ready`, `andar.land`, `admin.andar.land`, cancelamento de `verificando`.

## Self-review
- Spec, fluxo: pre-check (l4-3), risco (onda 5), aterrissagem (l4-4), base protegida: o **bloqueio** por `land.base: "protected"` está aqui (l4-5), o botão e o push na onda 6. Estados e comandos: l4-1, l4-6. Aceite da etapa 3 do design (conflito lista arquivos, teste vermelho recusa, base mudou força novo pre-check, falha de landing deixa `bloqueado` com o pre-check): l4-3, l4-4, l4-5.
- Decisão tomada para fechar uma lacuna do design: sem a onda 5 (card), **quem aterrissa é o dono**: `andar.land` (terminal do Pastor) só verifica (pre-check) e devolve o veredito; a aterrissagem é `admin.andar.land` (app). A onda 5 troca isso por "pergunta ou `auto`".
- `land.tests: "areas"` usa a regra que a harness já tem (área cujo nome é um componente do caminho de um arquivo mudado, mais `smoke`), sem criar mapa novo.
- Proporção: o plano é um índice; o código vive nos specs e nos testes.
