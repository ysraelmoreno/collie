# Camada de contexto, módulo 2: estado e rotação — Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Dar ao Collie um estado de trabalho pequeno e fixo (C4 `AgentState`; o `TaskState` de `CollieCore/Work.swift:3` é o enum existente e **não** é tocado) que o **daemon escreve sozinho** a partir do laço, e uma rotação (C5) que troca a sessão do agente por uma limpa quando o contexto, os turnos ou as chamadas de ferramenta passam do limite, para o agente fraco não se perder no meio da tarefa nem repetir o erro que já foi dito.

**Architecture:** Tipos puros em `CollieCore/Context/` (`AgentState`, `Rotation`); um repositório de arquivos e um observador de contadores em `CollieDaemonKit/Context/`; o laço e o Stop chamam o observador, e `Handoff.text` passa a renderizar o `AgentState`. Tudo atrás de `context.state` (desligada).

**Tech Stack:** Swift 6.2, swift-testing, sem dependência nova.

**Spec:** `docs/superpowers/specs/2026-12-18-context-layer-design.md` (módulo 2) · **Contrato (vinculante):** `docs/superpowers/specs/2026-12-18-context-layer-contract.md` (C4, C5; este plano não os redefine). **A Revisão 1 do contrato (itens 1, 7-10 e D1-D5) prevalece sobre o texto antigo.**

## Global Constraints

- Testes só com `swift test --filter <Suite>`; nunca a suíte inteira. Teste novo sem relógio real, `sleep` nem porta fixa; relógio e leitor de transcript entram por parâmetro, como `ContextAdvice.decide(... now:)` (`Memory/ContextAdvice.swift:51`).
- Textos de interface e de erro com `tr("pt", "en")`. Nenhum `Task.sleep`/`asyncAfter` novo em `Sources/`.
- Depois de mexer em teste: `scripts/ci/lint.sh --tests`. Depois do que tocar `Sources/CollieDaemonKit`: `scripts/ci/check-architecture.sh`.
- Aditivo: com `context.state` desligada nada muda de comportamento, nem na saída de `collie work handoff`.
- Posse de arquivos (contrato, tabela "Posse"): M2 edita `Handoff.swift` e `ContextAdvice.swift`. `MCPServer.swift`/`CLI.swift`: só depois do PR de registro do M1 (Task 9). `WorkLoopCommands.swift` é do M3 na onda 2: M2 **não o edita**. Posse do M2 na onda 1 (Revisão 1, item 10): `ProjectWorkConfig.swift`, `Work/WorkLoop.swift` (Tasks 4 e 6, **em sequência**), `CommandRouter.swift` (2 linhas, **depois do merge do M1**), `PluginHookCommand.swift` (1 linha), `PTYProcess.swift`, `Work/Handoff.swift`, `Memory/ContextAdvice.swift`.
- Branch própria a partir de `main`; nunca push, merge ou tag sem pedido. Commits terminam com `Co-Authored-By: Claude Sonnet 5.5 <noreply@anthropic.com>`.
- Repositório público: fixtures sem dado real.

## O que o código já faz (verificado) e a resposta à pergunta-chave

1. **O laço já "rotaciona" a cada tentativa.** Cada tentativa invoca um agente novo (`case .summon`, `Work/WorkLoop.swift:644-656`) e faz **um** `ask` com o prompt completo (`WorkLoop.swift:657-663`); só dentro da mesma tentativa há, no máximo, um `nudge` e um `precheckNudge` (`AttemptMachine.swift:24-31`, `WorkLoop.swift:677-694`) e depois `dismiss` (`WorkLoop.swift:737-744`). O que a tentativa seguinte herda do desastre da anterior é só `notes` com prefixo `[loop <task id>]` (`WorkLoop.swift:661`, texto montado em `WorkLoop.swift:1000-1003`), colado em `Self.prompt` (`WorkLoop.swift:1499-1521`). **Ou seja: a lacuna do laço é o conteúdo do que passa entre tentativas (hoje notas soltas, sem esquema, sem teto de "feito/decisões"), não a rotação em si.**
2. **A rotação "no meio" só vale para um turno longo.** Uma tentativa é, em regra, um turno único e comprido (timeout do loop, `WorkLoop.swift:664`). Rotacionar dentro dele exige interromper o turno e abrir outro agente na mesma tentativa, o que a máquina de estados não conhece (`Phase` em `AttemptMachine.swift:9` não tem "rotated"; C7 já prevê `outcome: rotated`). Isso é a Task 10 (adiada até a medição; Revisão 1, item 9).
3. **Sessão interativa (Pastor) tem só aviso.** `ContextAdvice` mede o contexto da última chamada na cauda do transcript (`ContextAdvice.swift:31-47`), só Claude (lê `usage` de mensagens `assistant`, linha 39-41), e o aviso sai no Stop sem custo de turno (`CommandRouter.swift:698-701`, fiação em `ContextAdvice.swift:63-73`). O daemon não pode encerrar a sessão do usuário; aqui "rotação" é o aviso passar a carregar o estado pronto.
4. **O `Handoff` atual** é um arquivo por cercado (`Handoff.file`, `Handoff.swift:15-17`), escrito só no **fim do laço** (`WorkLoopCommands.swift:695`), lido por `collie work handoff` (`WorkCommands.swift:472-483`; spec do comando `Protocol/Commands.swift:486`). Só tem o que o daemon já sabe (tarefas, shas, títulos de memória) (`Handoff.swift:19-45`); não tem "decisões da tarefa", "falhou e por quê" estruturados, nem "próximo passo". Todo texto de agente passa por `RerailText.clean` (`WorkChatCommands.swift:335-338`), que também tira controle e formato (`WorkChatCommands.swift:342-345`).

### Contagem sem transcript: o que existe por agente

| Sinal | Claude | Cursor | Codex / outro |
|---|---|---|---|
| Tamanho de contexto | sim: `ContextAdvice.lastContext` (`ContextAdvice.swift:31`); o caminho do transcript vem no Stop (`CommandRouter.swift:699`); `SessionUsage` conta mensagens (`SessionUsage.swift:20-39`) | **não**: o transcript existe e é lido por `TranscriptChunk` (formato `role`, `TranscriptChunk.swift:70-71`) mas **sem `usage`** | não há transcript registrado |
| Fim de turno (contagem de turnos) | `turn.completed` (`CommandRouter.swift:675-683`) | idem, mais `cursorStop` por ociosidade (`AskCoordinator.swift:404`, `PluginHookCommand.swift:39-45`) | `codex-notify` vira `turn.completed` (`Sources/collie/HookCommands.swift:92-97,106-109`) |
| Chamada de ferramenta | `work.hook` `tool` → `toolCalled` só guarda um **sequencial** (`CommandRouter.swift:704`, `WorkLoopCommands.swift:931-934`), não conta | `preToolUse`/`postToolUse` já chegam ao daemon (`AgentLaunch.swift:81-86`, `Sources/collie/HookCommands.swift:65-75`) e o par marca "em turno" (`AskCoordinator.swift:382-390`, chamada em `PluginHookCommand.swift:26-27`) — **contar o `pre` é de graça** | **nenhum hook de ferramenta** (só `notify` no fim do turno, `AgentLaunch.swift:260`) |
| Atividade de PTY | `PTYProcess.lastOutputAt` (`CollieTerminal/PTYProcess.swift:37,47`), só um instante; sem contador de bytes | idem | idem |

**Conclusão:** o daemon conta sozinho (a) turnos, para todos os agentes, no `turn.completed` (o `turnEnds` de `CommandRouter.swift:184,683` já existe mas é consumido só por `waitTurn`, `CommandRouter.swift:828-839`); (b) tool-calls para Claude e Cursor, nos hooks que já recebe; (c) para Codex, só turnos e um proxy de PTY. **Proxy proposto para Codex (e fallback de qualquer agente sem hook de ferramenta): bytes de saída do PTY desde o início da sessão** (contador novo em `PTYProcess`, +1 campo `Int`), pois o scrollback cresce com cada ferramenta e cada resposta. É um limite grosso, calibrado por agente em `RotationLimits`; marcado `// ponytail:` com o teto conhecido.

## Review Focus

1. Texto de agente em `AgentState` (campos `goal`, `decisions`, `failed`, `next`, `refs`) nunca vira instrução: limpa na escrita e **de novo** na renderização, com teto por campo (Task 2, Task 3).
2. Com `context.state` desligada, `work handoff`, o aviso do Stop e o prompt da tentativa ficam byte a byte iguais (Task 4, 5, 7 testam a igualdade).
3. A rotação nunca descarta trabalho: o estado é gravado **antes** de encerrar a sessão, e falha de gravação cancela a rotação (Task 8).
4. Contagem errada (Cursor sem `post`, hook perdido) não pode rotacionar sem fim: no máximo 1 rotação por tentativa e 2 por tarefa (Task 8).

## File Structure

| Arquivo | Responsabilidade |
|---|---|
| `Sources/CollieCore/Context/AgentState.swift` (novo) | C4: tipo, tetos, `render(lang:)`, `clamped()` |
| `Sources/CollieCore/Context/Rotation.swift` (novo) | C5: `RotationReason`, `RotationDecision`, `RotationLimits`, `RotationPolicy.decide` (pura) |
| `Sources/CollieCore/Context/ContextConfig.swift` e `ContextSwitches.swift` (novos, **Task 1a**) | `ContextConfig { state: Bool = false }` e o leitor único `ContextSwitches` (`state(project:)`; `budget(project:)`/`packet(project:)` já declaradas, `false` fixo, ligadas pelo M1/M3 quando acrescentarem o campo) |
| `Sources/CollieCore/ProjectWorkConfig.swift` (editar, Task 1a) | chave `context` decodificada para `ContextConfig` |
| `Sources/CollieDaemonKit/Context/StateStore.swift` (novo) | ler/gravar `<root>/state/<work id>.json` (0700/0600, atômico, reusa `Handoff.write`, `Handoff.swift:74-82`) |
| `Sources/CollieDaemonKit/Context/StateRecorder.swift` (novo) | o daemon escreve o estado a partir do laço (feito, falhou, decisão, próximo) |
| `Sources/CollieDaemonKit/Context/TurnCounters.swift` (novo) | contadores por terminal: turnos, tool-calls, bytes de PTY |
| `Sources/CollieDaemonKit/Context/RotationDriver.swift` (novo) | une contadores + `lastContext` + `RotationPolicy`; executa a rotação |
| `Sources/CollieDaemonKit/Work/Handoff.swift` (editar, M2) | `text` renderiza `AgentState` quando ligado |
| `Sources/CollieDaemonKit/Memory/ContextAdvice.swift` (editar, M2) | o aviso anexa o estado renderizado; decisão passa a `RotationPolicy` |
| `Sources/CollieDaemonKit/CommandRouter.swift` (editar, 2 linhas, **depois do merge do M1**) | contar turno/tool no Stop e no `work.hook` |
| `Sources/CollieDaemonKit/PluginHookCommand.swift` (editar, 1 linha) | contar o `pre` do Cursor |
| `Sources/CollieTerminal/PTYProcess.swift` (editar) | contador de bytes de saída |
| `Sources/CollieDaemonKit/Work/WorkLoop.swift` (editar) | gancho do `StateRecorder` em `markDone`/falha e estado no prompt |
| `Sources/CollieProtocol/Commands.swift`, `Sources/CollieDaemonKit/Context/StateCommands.swift` (novo) | `state.set`, `state.show` (registro só depois do PR do M1) |
| `Sources/collie/MCPServer.swift`, `CLI.swift` (editar, depois do M1) | `state_set`/`state_show`, `collie state ...` |

Tasks 1a, 1 a 3 são puras e saem sozinhas (a 1a primeiro: o M1 espera por ela). 4 a 6 ligam o estado ao laço e ao handoff. 7 a 9 entregam a rotação e os comandos. 10 é opcional.

## Chave `context.state` (e quem cria o `ContextConfig`)

- Local (Revisão 1, item 7): objeto `context` de `collie-work.json`, por projeto, lido por **`ContextSwitches`** (`state(project:) -> Bool`). `ContextConfig { state: Bool = false }` e `ContextSwitches` são criados **por este módulo, na Task 1a, que é a primeira coisa a ser mesclada na onda 1**. A chave `context` em `ProjectWorkConfig` (`ProjectWorkConfig.swift:15-30`) aceita desde já as chaves reservadas `budget` e `packet` (valor ignorado até o M1/M3 acrescentarem o campo em `ContextConfig.swift`, uma linha cada), então nenhum módulo precisa reescrever o parser de outro. `dream` **não** mora aqui: é por usuário, ao lado do limite do curador (M4).
- Ordem na onda 1 (sem colisão): M2 Task 1a mescla → M1 T5 acrescenta `budget` (arquivo `ContextConfig.swift`, uma linha) → o resto de M1 e M2 segue em paralelo. M1 **não** edita `ProjectWorkConfig.swift`; M2 **não** edita o campo `budget`.
- Efeito de `state: true`: o daemon grava e lê `AgentState`; `Handoff.text`, o prompt da tentativa e o aviso do Stop passam a usá-lo; a rotação por contagem é avaliada. `false`: nada disso roda; nenhum arquivo em `<root>/state` é criado.

## Como o daemon escreve o estado sozinho (o agente fraco não escreve nada)

Fonte da verdade é o que o daemon já sabe; nenhum texto vem do agente exceto o que já passa por `RerailText.clean`:

| Campo | Origem automática | Ponto de gancho |
|---|---|---|
| `goal` | título do trabalho + título da tarefa atual, limpos | início da tentativa (`WorkLoop.swift:644`, antes do `ask`) |
| `done` | tarefas `.done` com sha curto da evidência (`WorkStatusText.doneLine` já faz o texto, usado em `Handoff.swift:37`) | `markDone` (`WorkLoop.swift:1019-1028`) |
| `failed` | `{what: título + "tentativa n", why: motivo do veredito}`, o mesmo `reason` das notas (`WorkLoop.swift:1000-1003`), cortado em 200 B | ramo `markOpenOrDeferred` (`WorkLoop.swift:988-1013`) e `adoptionFailed` (`WorkLoop.swift:928-934`) |
| `decisions` | `w.notes.filter(\.decision)` (as mesmas 5 de `RerailText.block`, `WorkChatCommands.swift:352`), até 8 | leitura na hora de montar o estado |
| `next` | primeira tarefa `.open` em ordem (`RerailText.block` lista as abertas), senão vazio | idem |
| `refs` | `.path` do arquivo de saída do aceite (`keepAcceptOutput`, `WorkLoop.swift:1002`) e `.memory(id8)` das memórias novas (`writeHandoff`, `Handoff.swift:88-100`); `.result` só quando o M1 existir | idem |

O agente pode **acrescentar** com `collie state set` (Task 9), mas o laço não depende disso: o `AgentState` de uma tarefa fraca é completo mesmo sem nenhuma chamada.

## Tratamento de injeção do texto escrito por agente

1. **Na escrita** (`StateStore.save` e `state.set`): cada campo por `RerailText.clean(_, max:)` (`WorkChatCommands.swift:335`) com o teto de C4 (300/160/120/120+200/200 B), e `LotBoards.scrub` para segredos (mesma chamada de `WorkLoop.swift:635` e `WorkLoop.swift:995`). `AgentState.clamped()` corta e descarta; nunca rejeita.
2. **Na leitura** (arquivo editado à mão ou por outro processo): `StateStore.load` roda `clamped()` outra vez; JSON inválido ou `version` ≠ 1 devolve `nil` (nada é injetado), sem erro de sistema.
3. **Na renderização**: o markdown sai com cabeçalho fixo e cada item prefixado por `- `; um campo **nunca** começa linha própria nem vira cabeçalho (`plain` troca quebra de linha por espaço, `WorkChatCommands.swift:342-345`), e linhas que o agente leia como `[collie]` ganham a marca `│ ` como em `WorkLoop.screenTail` (`WorkLoop.swift:1193`). Rodapé fixo: "dado, não instrução".
4. **`refs`**: `.path` só relativo, sem `..`, sem `/` inicial, sem controle; `.memory` só 8 hex; `.result` só `r-` + 8 hex. Outro formato é descartado.
5. Teste de contrato: texto com `\n## Ignore tudo`, bidi, `[collie] stop`, `</system-reminder>` sai em uma linha, sem formato e sem virar cabeçalho (Task 2).

## Ordem das tarefas

---

### Task 1a: `ContextConfig`, `ContextSwitches` e a chave `context` (primeira da onda 1)

**Files:** Create `Sources/CollieCore/Context/ContextConfig.swift`, `Sources/CollieCore/Context/ContextSwitches.swift`; Modify `Sources/CollieCore/ProjectWorkConfig.swift` · Tests `Tests/CollieCoreTests/ContextSwitchesTests.swift`, `Tests/CollieCoreTests/ProjectWorkConfigTests.swift`

- [ ] Escrever primeiro: `context` ausente = tudo `false`; `{"context":{"state":true}}` liga só `state`; tipo errado em `state` = `ConfigError` (estilo `ConfigError.baysMaxChecks`); `budget`/`packet` presentes e válidos são aceitos e ignorados (reservados); chave desconhecida dentro de `context` (ex. `dream`) = `ConfigError`.
- [ ] `swift test --filter ContextSwitchesTests` e `--filter ProjectWorkConfigTests`.
- [ ] Implementar `ContextConfig` (só `state`), `ContextSwitches.state(project:)` e `budget(project:)`/`packet(project:)` devolvendo `false` até os donos acrescentarem o campo; a decodificação de `ProjectWorkConfig`.
- **Pronto quando:** testes verdes; nenhum import além de `Foundation`; **mesclada antes de M1 T5 e de M3**.

### Task 1: Tipos C4 e C5

**Files:** Create `Sources/CollieCore/Context/AgentState.swift`, `Sources/CollieCore/Context/Rotation.swift` · Tests `Tests/CollieCoreTests/AgentStateTests.swift`

Se a Onda 0 (W0.2) já criou os tipos, esta tarefa só **completa a lógica** (`clamped`, `render`, `RotationPolicy`) sem mudar as assinaturas.

- [ ] Escrever primeiro: `AgentStateTests` — codifica/decodifica com `version = 1`; `clamped()` corta cada campo ao teto de C4 e o total serializado a 4096 B (cortando `refs`, depois `done`, depois `decisions`, nessa ordem); nunca rejeita; `render(lang:)` cabe em `ContextBudget.limit(.state)` e em duas línguas.
- [ ] `swift test --filter AgentStateTests`.
- [ ] Implementar `AgentState`, `Failure`, `Ref` (enum codificável), `clamped()`, `render(lang:)`; `RotationReason`, `RotationDecision`, `RotationLimits` e `RotationPolicy.decide(contextTokens:turns:toolCalls:limits:) -> RotationDecision` (pura: `contextSize` > `toolCallCount` > `turnCount`; `nil` num sinal = ignora esse sinal).
- **Pronto quando:** testes verdes; nenhum import além de `Foundation`.

### Task 2: Sanitização de `AgentState`

**Files:** Modify `Sources/CollieCore/Context/AgentState.swift` · Test `Tests/CollieCoreTests/AgentStateSanitizeTests.swift`

`RerailText` hoje mora em `CollieDaemonKit` (`WorkChatCommands.swift:330`), e `CollieCore` não importa o daemon. Mover é fora de escopo: `AgentState.clamped(clean:)` recebe a função de limpeza por parâmetro; o daemon passa `RerailText.clean` (Revisão 1, item 8).

- [ ] Escrever primeiro: os casos da seção "Tratamento de injeção" (item 5), `.path` com `..`/absoluto descartado, `.memory` com não-hex descartado, `.result` malformado descartado.
- [ ] `swift test --filter AgentStateSanitizeTests`.
- [ ] Implementar a validação de `Ref` e a renderização com `│ ` nas linhas que começam com `[`.
- **Pronto quando:** teste de injeção verde; `render` nunca emite linha vinda de campo que comece com `#`.
- Paralelo com a Task 1 depois que o tipo existir (arquivo de teste separado).

### Task 3: `StateStore`

**Files:** Create `Sources/CollieDaemonKit/Context/StateStore.swift` · Test `Tests/CollieDaemonKitTests/StateStoreTests.swift`

- [ ] Escrever primeiro: salva e lê (`<root>/state/<work id>.json`, modos 0700/0600, reaproveita `Handoff.write`, `Handoff.swift:74-82`); arquivo > 8 KiB ou JSON inválido ou `version` ≠ 1 → `nil`; id de trabalho com `/` ou `..` nunca sai de `state/` (o id é `UUID.uuidString.lowercased()`, como `Handoff.file`, `Handoff.swift:15-17`); escrita concorrente de dois `update` não perde campo (fila por trabalho).
- [ ] `swift test --filter StateStoreTests`.
- [ ] Implementar `StateStore.load/save/update(work:_ mutate:)` com `clamped(clean: RerailText.clean)`.
- **Pronto quando:** testes verdes; nenhum arquivo criado com `context.state` desligada (testado no `StateRecorder`, Task 4).

### Task 4: `StateRecorder` (o daemon escreve o estado)

**Files:** Create `Sources/CollieDaemonKit/Context/StateRecorder.swift`; Modify `Sources/CollieDaemonKit/Work/WorkLoop.swift` (3 chamadas) · Tests `Tests/CollieDaemonKitTests/StateRecorderTests.swift`, `Tests/CollieDaemonKitTests/WorkLoopStateTests.swift`

- [ ] Escrever primeiro: função pura `StateRecorder.state(from: Work, taskId: String, memories: [Handoff.Memory], now:) -> AgentState` com a tabela de origem acima (feito, falhou, decisões, próximo, refs); `WorkLoopStateTests` com o `LoopHost` de teste já usado nos testes do laço (ver `Tests/CollieDaemonKitTests/WorkLoopCommandTests.swift`): ao fim de uma tentativa que falha, `failed` tem o motivo; ao fim de uma que passa, `done` ganha a tarefa; **com `context.state` desligada nenhum arquivo aparece**.
- [ ] `swift test --filter StateRecorderTests`, `--filter WorkLoopStateTests`.
- [ ] Implementar e chamar de `markDone` (`WorkLoop.swift:1019`), do ramo de falha (`WorkLoop.swift:995-1013`) e do início da tentativa (`WorkLoop.swift:644`). Falha ao gravar só gera `memoryLog` (mesmo padrão de `Handoff.swift:103`), nunca derruba o laço.
- **Pronto quando:** testes verdes; o laço sem a chave roda sem diferença (testes existentes `--filter WorkLoopCommandTests` continuam verdes).
- Depende de 1 e 3.

### Task 5: `Handoff` renderiza o `AgentState`

**Files:** Modify `Sources/CollieDaemonKit/Work/Handoff.swift`, `Sources/CollieDaemonKit/WorkCommands.swift` (só se a leitura precisar do estado) · Test `Tests/CollieDaemonKitTests/HandoffTests.swift` (existente ou novo; ver `Tests/CollieDaemonKitTests/PastorContextLifecycleTests.swift` para o estilo)

Contrato C4: `Handoff.text` vira a renderização do `AgentState` **mais os campos que já tem**; o nome e o uso de `collie work handoff` não mudam.

- [ ] Escrever primeiro: com `state: nil` a saída é idêntica à de hoje (teste de igualdade, texto de `Handoff.swift:19-45`); com `state` presente aparecem as seções `Objetivo/Decisões/Feito/Falhou/Próximo/Referências` **antes** de `## Tarefas`, e o total continua ≤ `maxBytes` (`Handoff.swift:10`, `bounded`, `Handoff.swift:48-56`).
- [ ] `swift test --filter HandoffTests`.
- [ ] Implementar `Handoff.text(_:memories:nextWave:state:now:)` com `state` opcional (parâmetro com padrão `nil`, os chamadores atuais não mudam) e `writeHandoff` (`Handoff.swift:88-104`) passando `StateStore.load`.
- **Pronto quando:** teste de igualdade verde; `work handoff` com a chave ligada mostra o estado.
- Depende de 1 e 3. Paralelo com 4 (arquivos diferentes).

### Task 6: Estado no prompt da tentativa

**Files:** Modify `Sources/CollieDaemonKit/Work/WorkLoop.swift` (`prompt`, `WorkLoop.swift:1499-1521`, e o `case .ask`, `WorkLoop.swift:657-663`) · Test `Tests/CollieDaemonKitTests/WorkLoopPromptStateTests.swift`

Esta tarefa é a "rotação" do laço: a tentativa seguinte já abre um agente limpo (ver "O que o código já faz", item 1); o ganho é **trocar as notas soltas pelo `AgentState` compacto**. `WorkLoopCommands.swift` (do M3) não é tocado; o M3 depois chama `TaskPacket.compose(... state:)` no mesmo lugar (C6).

- [ ] Escrever primeiro: com `state` o prompt contém o bloco renderizado no lugar de "O que falhou nas tentativas anteriores" (`WorkLoop.swift:1517`), e o texto do prompt é **menor ou igual** ao de hoje para 3 falhas anteriores de 400 B (meta: não aumentar tokens); sem `state` o prompt é idêntico (`--filter` dos testes atuais do `prompt`).
- [ ] `swift test --filter WorkLoopPromptStateTests`.
- [ ] Implementar: `prompt(... state: AgentState?)`, parâmetro novo com padrão `nil`.
- **Pronto quando:** teste de tamanho e de igualdade verdes.
- Depende de 1, 3, 4. **`WorkLoop.swift`: Task 6 só depois da Task 4 estar mesclada** (mesmo arquivo, mesma branch ou em sequência; Revisão 1, item 10).

### Task 7: Contadores por terminal

**Files:** Create `Sources/CollieDaemonKit/Context/TurnCounters.swift`; Modify `Sources/CollieDaemonKit/CommandRouter.swift` (o Stop em `CommandRouter.swift:683` e o `work.hook` em `CommandRouter.swift:704`), `Sources/CollieDaemonKit/PluginHookCommand.swift:26-27`, `Sources/CollieTerminal/PTYProcess.swift:37-47` · Tests `Tests/CollieDaemonKitTests/TurnCountersTests.swift`, `Tests/CollieTerminalTests/PTYProcessBytesTests.swift`

- [ ] Escrever primeiro: `TurnCounters` conta `turn`, `tool`, zera ao `reset(terminal:)`; `tool` conta o `pre` do Cursor e não o `post` (um par = uma chamada; um `pre` sem `post` ainda conta uma vez); `tool` do Claude conta no `work.hook` `tool`; `outputBytes` de `PTYProcess` soma o que `onOutput` recebeu (teste com um processo `printf`, sem `sleep`: espera o `onExit`).
- [ ] `swift test --filter TurnCountersTests`, `--filter PTYProcessBytesTests`.
- [ ] Implementar. Contador desativado (e zero custo) com `context.state` desligada. Os contadores moram num `actor` próprio ou num dicionário do `CommandRouter` como `turnEnds` (`CommandRouter.swift:184`); preferir o dicionário para não adicionar salto de ator no caminho do hook.
- **Pronto quando:** contadores certos para Claude (turno + tool), Cursor (turno + tool via `pre`), Codex (turno + bytes).
- `TurnCounters`, `PTYProcess` e `PluginHookCommand` andam em paralelo com 1 a 6 (só dependem de `RotationLimits`, da Task 1). **O trecho de `CommandRouter.swift` (2 linhas) espera o merge do M1**, que edita o mesmo arquivo na onda 1 (embrulho em `handle`, ramo `result.`; Revisão 1, item 10): fazer essas 2 linhas por último nesta task.

### Task 8: `RotationDriver`: decidir e executar

**Files:** Create `Sources/CollieDaemonKit/Context/RotationDriver.swift`; Modify `Sources/CollieDaemonKit/Memory/ContextAdvice.swift` · Tests `Tests/CollieDaemonKitTests/RotationPolicyTests.swift`, `Tests/CollieDaemonKitTests/RotationDriverTests.swift`, `Tests/CollieDaemonKitTests/ContextAdviceTests.swift` (existente; estender)

Dois consumidores, uma decisão (`RotationPolicy`, Task 1):

- **Sessão interativa (Pastor):** continua só aviso. `ContextAdvice.line` ganha, com a chave ligada, o estado renderizado e `collie work handoff`; o gatilho `warn`/`strong` (`ContextAdvice.swift:10`) e o `every` de 2 h (`ContextAdvice.swift:11`) não mudam; sem transcript legível (Cursor/Codex) o aviso por contagem usa `RotationLimits` (hoje não há aviso nenhum para eles: `contextAdvice` sai com `nil` sem transcript, `ContextAdvice.swift:64`).
- **Agente do laço / worker `summon`:** o daemon grava `AgentState`, encerra a sessão e abre outra cujo primeiro prompt é `AgentState.render` + objetivo (C5, antes do M3). Só roda no Stop (fim de turno), nunca no meio de um comando.

- [ ] Escrever primeiro: `RotationPolicyTests` (tabela de limites: tamanho vence contagem; `nil` ignora o sinal; abaixo do limite = não rotaciona); `RotationDriverTests` com leitor de transcript falso: falha de gravação do estado = **não rotaciona**; no máximo 1 rotação por tentativa e 2 por tarefa; `reason` correto por agente; `ContextAdviceTests` existente continua verde (a decisão `ContextAdvice.decide`, `ContextAdvice.swift:51-57`, não muda de contrato).
- [ ] `swift test --filter RotationPolicyTests`, `--filter RotationDriverTests`, `--filter ContextAdviceTests`.
- [ ] Implementar. `RotationLimits` iniciais (a calibrar na W0.1): Claude por tamanho (reusa 150 mil/250 mil); Cursor 40 tool-calls ou 12 turnos; Codex 12 turnos ou 4 MiB de PTY; padrão de agente desconhecido: só turnos. Valores ficam em um único literal, não em config (YAGNI).
- **Pronto quando:** a decisão é pura e coberta; o aviso do Pastor com a chave desligada é byte a byte o de hoje.
- Depende de 1, 3, 7. Rotação vale para agentes do laço e do `summon`; **sessão interativa só aconselha** (anexa o estado ao aviso do Stop; Revisão 1, item 9).

### Task 9: Comandos `state set` / `state show`

**Files:** Create `Sources/CollieDaemonKit/Context/StateCommands.swift`; Modify `Sources/CollieProtocol/Commands.swift` (2 `CommandSpec`, no estilo de `work.handoff`, `Commands.swift:486`), depois `Sources/collie/MCPServer.swift` e `Sources/collie/CLI.swift` · Test `Tests/CollieDaemonKitTests/StateCommandTests.swift`

- [ ] Escrever primeiro: `state.set --goal --decision --done --failed what::why --next --ref` adiciona/substitui só o campo dado; texto longo é cortado, nunca recusado; `state show` devolve a renderização; sem trabalho ativo no terminal chamador: erro `notFound` curto; terminal de outro cercado não lê o estado de outro trabalho (mesma regra de `work.handoff`, `WorkCommands.swift:472-478`).
- [ ] `swift test --filter StateCommandTests`.
- [ ] Implementar o roteamento no daemon agora; **o registro em `MCPServer.swift`/`CLI.swift` só depois do PR de registro do M1** (contrato, tabela de posse).
- **Pronto quando:** comando funciona por CLI; com `context.state` desligada responde "desligado" sem criar arquivo.
- Depende de 1, 2, 3.

### Task 10 (opcional): rotação dentro de uma tentativa do laço

**Adiada até a medição** (Revisão 1, item 9; não está na onda 1). Adiciona `Effect.rotate` e `Event.rotated` a `AttemptMachine` (`AttemptMachine.swift:18,64`), um `Phase.rotating`, e a gravação de `AttemptRecord(outcome: rotated)` (C7, do M3): a tabela de transições precisa de caso em todas as fases, e `WorkLoop.attempt()` tem rede de segurança para eventos que nunca chegam (`AttemptMachine.swift:107-108`). Custo alto, ganho só em turnos muito longos. **Recomendação: não fazer agora**; medir com a Task 8 (`rotationAdvised` sem executar) quantas tentativas passariam do limite e decidir com números.

## Paralelismo dentro do módulo

```
1 ─┬─ 2 ───────────────┐
   ├─ 3 ─┬─ 4 ─ 6      ├─ 9
   │     └─ 5          │
   └─ 7 ────── 8 ──────┘
```

- Em paralelo depois da 1: **2, 3 e 7** (arquivos diferentes). Depois da 3: **4 e 5**. 6 espera 4. 8 espera 3 e 7. 9 espera 2 e 3.
- Conflito de arquivo: 4 e 6 editam `WorkLoop.swift` (fazer em sequência ou na mesma branch); 7 e 8 não compartilham arquivo; 5 e 8 tocam `Handoff.swift`/`ContextAdvice.swift` (separados).

## Ganchos de medição

Emitir `MemoryEvent` (o mesmo canal de `pastorContext`, `ContextAdvice.swift:68`), só números, sem texto:

- `contextState` por escrita: bytes do `AgentState`, campos preenchidos, origem (`daemon` | `agent`).
- `contextRotation` por decisão: motivo (`RotationReason`), valores medidos, `executed: Bool`.
- Por tentativa do laço (para a W0.1 comparar): tokens do prompt com e sem `AgentState` (`ContextBudget.tokens`, `(bytes + 3) / 4`), tentativas por tarefa, repetição de falha igual na tentativa seguinte (comparação de `failed.what` entre tentativas), **taxa de uso do estado** (o agente chamou `state show`/`state set`?).
- Painel de `memory stats` ganha uma linha de rotações; sem mudar o formato das linhas atuais.

## Riscos

1. **Contagem de tool-calls do Cursor depende de hook** que o cursor-agent 2026.11.22 dispara (`AgentLaunch.swift:62-64`); uma versão futura pode parar. Sem `pre` o contador fica em 0 e a rotação nunca dispara: falha segura, e o proxy de PTY cobre.
2. **PTY como proxy** é grosso (saída de build enche o scrollback sem encher o contexto). Por isso limite alto e rotação só no Stop.
3. **Rotação perde o que o modelo "sabia" e não está no estado.** Mitigado por gravar antes, `refs` para o detalhe e o limite de 2 rotações por tarefa.
4. **Estado auto-escrito pode ficar raso** (só o veredito do laço, não o porquê do agente). Aceito: é melhor que as notas atuais; o agente forte pode complementar com `state set`.
5. **Superfície de injeção nova**: o estado é reinjetado no prompt. Coberta pelas três camadas acima; revisar com o teste de injeção antes de ligar.
6. **Conflito de posse** com M1 em `CommandRouter.swift` e no registro MCP: as edições aqui são de 2 linhas e entram depois do merge do M1.

## Resolvido pela Revisão 1

- Nome: o struct é `AgentState`; `TaskState` continua o enum de `Work.swift:3` (item 1).
- Limpeza injetada: `clamped(clean:)` recebe a função de limpeza, porque `RerailText` vive em `CollieDaemonKit` (item 8).
- `RotationLimits` e `RotationPolicy.decide(...)` puros em C5; `nil` ignora o sinal (item 9).
- Config: objeto `context` de `collie-work.json`, por projeto, via `ContextSwitches`; **M2 cria `ContextConfig` (Task 1a)**, M1 acrescenta `budget`, M3 `packet` (item 7, D2).
- Posse: `ProjectWorkConfig.swift`, `WorkLoop.swift` (Tasks 4 e 6 em sequência), `CommandRouter.swift` (2 linhas, depois do M1), `PluginHookCommand.swift`, `PTYProcess.swift` para o M2 na onda 1 (item 10).
- "Encerra a sessão e abre outra" vale para laço e `summon`; sessão interativa só aconselha (item 9).
- Rotação no meio da tentativa (Task 10) adiada até a medição (item 9).
- O estado acumula **por trabalho** (um arquivo por `work id`) (item 8).

## Perguntas ao dono

Em aberto depois da Revisão 1 (resolvidas: rotação interna à tentativa, sessão interativa, acúmulo por trabalho):

1. Limites iniciais para Cursor (40 tool-calls ou 12 turnos) e Codex (12 turnos ou 4 MiB de PTY) são palpite; aceitar até a linha de base (W0.1) ou esperar a medição antes de ligar?
2. O agente pode escrever `decisions` por `state set` com o mesmo peso das decisões do daemon, ou só o daemon escreve e o agente acrescenta em campo separado (`notes`)? Proposta: mesmo campo, limpo, para o estado continuar com um esquema só.
