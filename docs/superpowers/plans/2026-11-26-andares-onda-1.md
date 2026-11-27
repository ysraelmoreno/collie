# Andares, onda 1 (etapas 0 e 1: entidade, terminais, memória compartilhada e pausa) Implementation Plan

> **For agentic workers:** execução pelo laço do Collie (`collie work run`): cada tarefa abaixo é um arquivo de spec com um check que começa vermelho (`scripts/check-andares-1.sh a1|a2|a3|a4`). Dentro de cada tarefa o ciclo é TDD (teste falhando, implementação, teste passando, commit). Alternativas: superpowers:subagent-driven-development ou superpowers:executing-plans.

**Goal:** Criar o andar (segunda worktree dentro do cercado, com terminais próprios), com a memória do projeto compartilhada com o cercado e sem pausar o laço do cercado.

**Architecture:** `Andar` é uma entidade nova do workspace do daemon que reaproveita a maquinaria de worktree do `field` (`LaneWorktree`, `serial(repoRoot)`, `vetLane`, sandbox estrito) com prefixos próprios (`andar-<nome>`, branch `collie/andar/<nome>`). Terminais ganham `andarId`. O resolvedor de memória mapeia o toplevel de um andar para a worktree do cercado dono. O `field` continua intacto.

**Tech Stack:** Swift 6 (SwiftPM), Swift Testing (`@Suite`, `@Test`), módulos CollieCore, CollieProtocol, CollieDaemonKit, `collie` (CLI).

**Spec:** `docs/superpowers/specs/2026-11-26-andares-design.md` (aprovado pelo dono em 2026-11-26; leia as seções "Entrega em etapas", "Laços de vários andares" e "Decisões que tomei").

## Global Constraints
- O `field` não muda de comportamento; todos os testes de `FieldCommandsTests`, `FieldAutoLandTests`, `LaneWorktreeTests` e `WorkspaceTests` continuam passando.
- Persistência retrocompatível: campo novo é opcional, com chave em `CodingKeys` e decode leniente (`try?`/`decodeIfPresent`), como o `field` em `Workspace.swift`; um workspace antigo abre sem perda.
- **Nome:** tipos e chaves persistidas `Andar`/`andarId`/`andares`; nunca `floor` (`floorId` é a chave legada do cercado em `Work.swift`).
- Nome do andar: `^[a-z0-9][a-z0-9-]{0,39}$` (a regra do `field`). Caminho `<repo>/.collie/paddocks/andar-<nome>`, branch `collie/andar/<nome>`.
- Criar e remover worktree sempre sob `serial(repoRoot)` (o lock existente do daemon), como `createField`.
- Comandos novos: `shepherdOnly: true`, `exposedToMCP: false` nesta onda (como `field.*`); nenhum comando de terminal de agente altera a harness.
- Sem relógio real nem sleep nos testes; só `swift test --filter`; nunca a suíte inteira.

## Review Focus
- Dois andares com o **mesmo nome** em cercados diferentes ou um nome já usado por um `field`: recusa clara, nada criado.
- `andar drop` com terminal ainda aberto, com commits não aterrissados ou com arquivos sujos: não perde trabalho (guarda um patch como o `field drop`).
- Daemon reiniciado no meio: o andar e seus terminais voltam; um andar cuja worktree sumiu aparece como tal, não derruba o workspace.
- Um terminal num andar **nunca** escreve na worktree do cercado nem na de outro andar (sandbox).
- `memory save` de um terminal do andar vai para o store do cercado e é lido pelos outros terminais do cercado e dos outros andares; um cwd fora de andar e de cercado não muda.
- Um terminal de andar ativo **não** conta como "outro trabalhando" para o laço do cercado.

## File Structure
- `Sources/CollieCore/Workspace.swift` (modify): `Andar`, `Workspace.andares`, `TerminalRecord.andarId`.
- `Sources/CollieDaemonKit/Work/LaneWorktree.swift` (modify): prefixos, `validate(andar:)`, `createAndar`, `isLane` inclui `andar-*`.
- `Sources/CollieDaemonKit/AndarCommands.swift` (create): `andar.new|list|get|drop`.
- `Sources/CollieProtocol/Commands.swift` (modify): specs `andar.*` e o flag `andar` do `summon`.
- `Sources/CollieDaemonKit/ShepherdCommands.swift` (modify): roteamento e `summon --andar`.
- `Sources/CollieDaemonKit/Memory/MemoryService.swift` (modify): resolução andar para cercado.
- `Sources/CollieDaemonKit/Work/PaddockIntegrators.swift` (modify): `fieldPaddockBusy` ignora terminal de andar.
- Testes novos em `Tests/CollieCoreTests` e `Tests/CollieDaemonKitTests`.

## Ordem
a1 (entidade e comandos) → a2 (terminais no andar) → a3 (memória compartilhada) → a4 (laço do cercado não pausa). Cada uma depende só das anteriores.

## Tarefas
Cada tarefa é um spec em `docs/superpowers/specs/andares-1/aN.md` com o check `scripts/check-andares-1.sh aN`. Interfaces:
- **a1 produz:** `public struct Andar`, `Workspace.andares: [Andar]`, `LaneWorktree.createAndar(repoRoot:base:name:host:) async throws(ProtocolError) -> Lane`, `CommandRouter.andarCommand(_:by:) async throws -> JSONValue`.
- **a2 consome** a1 e **produz:** `TerminalRecord.andarId: UUID?`, `summon --andar <nome>`.
- **a3 consome** a1, a2 e **produz:** `MemoryService.andarHome` (resolvedor injetado) e `repo(for:)` mapeando o andar.
- **a4 consome** a2 e **produz:** `fieldPaddockBusy` que ignora terminais com `andarId`.

## Self-review
- Spec: etapas 0 (memória, a3) e 1 (entidade, comandos, terminais, pausa; a1, a2, a4) cobertas. O **canvas agrupado** e o botão de aterrissar ficam para a onda do app (nenhum código de `field` existe no app hoje, então o agrupamento é trabalho novo de UI). Laço e harness por andar (etapa 2), landing (3), risco (4) e PR (5) ficam para as ondas seguintes.
- Proporção: o plano é um índice; o código vive nos specs e nos testes.
