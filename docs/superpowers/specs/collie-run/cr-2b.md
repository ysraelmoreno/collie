# cr-2b: endurecer o sandbox do `collie_run` (revisao independente da cr-2)

Leia `README.md` desta pasta, `cr-2.md` (com o `## Resultado`) e `Sources/CollieRunKit/Sandbox.swift`. A revisao automatica da tentativa 2 da cr-2 nao respondeu (`prompt not delivered`); uma revisao independente, so de leitura, leu o diff `d03c2b3c..HEAD` e **nao achou fuga do JavaScript** para fora dos bindings da lista de leitura (lista imposta no pai, `MCPSchema.refusal` por chamada, ambiente e token ausentes no filho, `collie_api` sem injecao). Os achados abaixo sao de robustez e defesa em profundidade; o 1 e um bug real. Confira cada linha no codigo antes de mudar (os numeros sao do `HEAD` `23ff3f43`).

## O que corrigir (nesta ordem)
1. **`kill` num pid reciclado** (`Sandbox.swift` ~:80 e ~:73). O alarme do pai nunca e cancelado e faz `kill(pid, SIGKILL)` mesmo quando o filho ja terminou e foi colhido pelo `Foundation`: aos 20 s de **toda** execucao bem-sucedida um processo qualquer do usuario que tenha herdado o pid recebe `SIGKILL`; o `defer` da linha ~73 tem o mesmo risco. Corrija com um estado "terminou" sob o mesmo `once`/lock: so mata se o filho ainda estiver rodando (`p.isRunning` e o mesmo estado), e **cancele** o timer ao terminar (o `Alarm` ganha um retorno cancelavel ou um flag; o teste dispara o alarme a mao depois do fim e prova que `kill` nao e chamado: injete a funcao de matar como o relogio).
2. **Linhas sem teto** (~:90-91, :104). O pai le `reader.bytes.lines` e decodifica o JSON inteiro antes de qualquer teto; um script com `"x".repeat(2**27)` ou `memory.search` com `query` enorme manda uma linha de 100 MB+ e o `collie mcp` (processo compartilhado com o agente) a acumula. Leitor proprio com teto por linha (1 MB para `call`; saida + folga para `done`/`error`), erro claro `the sandbox sent an oversized line` e encerra o filho. No filho, meca o `done` e o `call` contra `start.output` antes de enviar.
3. **`_exit` do watchdog do filho preso em `out.withLock`** (~:141-142, :196-200). Se o filho esta bloqueado enviando uma linha grande com o lock `out` e o pai esta parado, o watchdog tambem bloqueia no lock e nunca chega ao `_exit`. O watchdog chama `_exit` **primeiro** (ou escreve o aviso sem lock). No pai, leitura e escrita nao podem travar uma na outra (o item 2 resolve a maior parte; teste com uma resposta > 64 KB).
4. **Concorrencia**. Cada `collie_run` roda em `group.addTask` sem limite: 20 chamadas paralelas = 20 filhos de ate 256 MB. Limite de 3 execucoes simultaneas (ator ou semaforo) e erro claro `too many collie_run at once` para as demais.
5. **Defesa em profundidade da lista**. `Sandbox.run` recebe `specs` e confia em quem chama. Dentro de `run`, filtre as funcoes por `ReadOnlyAPI.commands` (ou falhe com `internal:` se vier algo de fora): a cr-3 nao pode ampliar o poder so passando mais specs. (A cr-3 continua estacionada.)
6. **Memoria** (~:184-195). A memoria e amostrada a cada 50 ms; `'x'.repeat(1<<20); for(;;) s+=s` aloca GBs antes do primeiro teste. Amostre a cada 10 ms e adicione `setrlimit(RLIMIT_AS)`/`RLIMIT_DATA` como melhor esforco; documente no codigo que o teto e aproximado.
7. **Registro, sem codigo**: `memory.search` (via `collie_run`) emite o evento `searched` e incrementa `reads`/`lastReadAt` (`noteRead`); 50 buscas por execucao inflam a contagem que alimenta pontuacao e curadoria. Anote isso no `## Resultado` e no `cr-2.md` (a lista de leitura nao e estritamente sem efeito colateral); nao tire `memory.search` da lista nesta fatia.
8. **`collie_api` e um plug-in externo malformado** (`DtsGenerator.swift` ~:36-46): um nome fora do padrao ou colisao derruba `collie_api` inteira para o terminal. Pule a funcao ruim e devolva um aviso por funcao (o `collie_run` nao muda: ele so usa a lista embutida). O gerador continua lancando erro para o conjunto embutido (teste: todo `Commands.all` embutido gera sem erro).

## Criterios de aceite
- Suite `CollieRunHardeningTests` (>= 10), um teste por item acima que falha sem a correcao: alarme disparado depois do fim nao chama `kill`; linha acima do teto encerra com a mensagem; resposta de > 64 KB nao trava e o watchdog chega ao `_exit` (a funcao de saida e injetavel ou o filho de teste termina); a 4a execucao simultanea recebe o erro; `run` ignora/recusa uma spec fora da lista de leitura; o laco de alocacao termina dentro do teto; um plug-in externo malformado deixa as funcoes boas e avisa a ruim.
- Os testes da `CollieRunSandboxTests` e da `CollieRunDtsTests` continuam verdes (nao enfraqueca o que provavam).
- Sem relogio real, `sleep` nem porta fixa em teste novo; sem `Task.sleep`/`asyncAfter` novo em `Sources/`.
- `scripts/check-collie-run.sh cr-2b` passa; `lint.sh` e `check-architecture.sh` passam.

## Resultado
Tentativa 2 (2026-12-06): feito. `scripts/check-collie-run.sh cr-2b` passa (44 testes: 15 em `CollieRunHardeningTests`,
17 em `CollieRunSandboxTests`, 12 em `CollieRunDtsTests`); `MCPTests/mcpCollieApi` e `mcpCollieRun` passam; `lint.sh` e
`check-architecture.sh` passam. (A tentativa 1 nao deixou commit.)
1. **pid reciclado**: `Sandbox.Child` guarda sob um lock o estado da execucao (`over`, `exited` pelo `terminationHandler`)
   e so mata enquanto o filho e nosso; um alarme depois do fim nao faz nada. `kill` e injetavel (`Sandbox.Kill`, padrao
   `sigkill`). Decisao: o `Alarm` manteve a assinatura `Void` (o flag `over` no lugar de um cancelamento), entao os
   alarmes injetados da cr-2 nao mudaram; o `DispatchSourceTimer` padrao ainda acorda aos 20 s, sem efeito. Limite
   anotado no codigo: o `Foundation` colhe antes do handler, uma janela de microssegundos. Testes `lateAlarmKillsNothing`,
   `alarmBeforeTheEndKillsTheChild`.
2. **linhas com teto**: o pai le bytes com teto (1 MB por `call`, `output * 8 + 4 KB` por `done`/`error`, folga do escape
   JSON), erro `the sandbox sent an oversized line` e o `defer` mata o filho. O filho mede antes de enviar: `call` acima
   de 1 MB vira excecao no script, resultado acima do teto vira erro `over the output limit`. Testes
   `oversizedLineEndsTheChild` (filho falso em shell), `oversizedCallNeverLeavesTheChild`, `oversizedResultIsAnError`.
3. **watchdog**: `die` nunca espera o lock `out` (`try()`) nem o pipe (`O_NONBLOCK`); `_exit` sempre. No pai as respostas
   saem numa fila propria, a leitura nunca espera uma escrita. Testes `bigRepliesDoNotDeadlock` (10 x 100 KB nos dois
   sentidos), `watchdogExitsWhileStdoutIsFull` (stdout cheio, ninguem le, sai com 3).
4. **concorrencia**: `Sandbox.Gate` (`Sandbox.runs`, 3) no `MCPServer.runScript`; a 4a recebe `too many collie_run at
   once`. O gate fica no `MCPServer`, nao dentro de `run`: os testes rodam em paralelo e bateriam no limite global.
   Testes `fourthRunAtOnceIsRefused`, `mcpServerGateHoldsThree`.
5. **lista dentro de `run`**: uma spec fora de `ReadOnlyAPI.commands` falha com `internal: '<nome>' is not on the read
   list`. So a entrada `internal` (`readList:`) amplia, para o teste `ownerOnlyRefusalComesBeforeTheBinding` da cr-2 (a
   unica com `ownerOnlyParams` e `paddock.create`, fora da lista): o teste prova o mesmo. Teste `specOffTheReadListIsRefusedInRun`.
6. **memoria**: amostra a cada 10 ms (`samplePeriod`), `RLIMIT_AS`/`RLIMIT_DATA` em 2x como melhor esforco, documentado que
   o teto e aproximado; a mensagem diz quanto estava em uso. Testes `allocationLoopEndsUnderTheCeiling`, `memoryIsSampledEvery10ms`.
7. **registro**: `memory.search` via `collie_run` emite `searched` e incrementa `reads`/`lastReadAt` (`noteRead`); a lista
   de leitura nao e estritamente sem efeito colateral. Anotado na `cr-2.md`; `memory.search` continua na lista.
8. **plug-in externo malformado**: `DtsGenerator.catalog` pula a funcao ruim de um plug-in externo (nome invalido ou
   colisao; os embutidos vao primeiro e vencem) e devolve um aviso por funcao, que o `collie_api` mostra como `// warning:`.
   O conjunto embutido continua lancando. Testes `malformedExternalPluginKeepsTheGoodFunctionsAndWarns`,
   `externalCollisionLosesToTheBuiltIn`, `everyBuiltInCommandGeneratesWithoutError`.
- Swift 6.2 quebrava (`LoadableByAddress`) com um array misto de blocos `@convention(block)`: cada bloco e convertido a parte.
- Memoria: `collie memory search` para cr-2b, collie_run, cr-2 e collie-run voltou vazio; nenhum id citado.
