# cr-2c: achados restantes da segunda revisao independente da cr-2b

Leia `README.md` desta pasta, `cr-2b.md` (com o `## Resultado`) e `Sources/CollieRunKit/Sandbox.swift`. A segunda revisao independente (so leitura) confirmou os 8 pontos da cr-2b como corrigidos, sem achado alto ou critico e sem fuga do sandbox. Sobraram os itens abaixo; confira cada linha no codigo antes de mudar (numeros do `HEAD` apos a cr-2b).

## O que corrigir
1. **Task do `drive` e escritas em `replies` nao sao canceladas depois do alarme** (`Sandbox.swift` ~:154, :183). Com um `binding` pendurado (daemon sem resposta) o alarme encerra a execucao, mas a `Task` de `drive` continua viva presa a `reader`/`writer` e a uma thread do GCD; o gate libera o slot mesmo assim. Varias execucoes travadas vazam fds e threads. Guarde a `Task` no `Child` e cancele-a no `finish`; feche o `writer` (e o `reader`) ao terminar, de modo que a fila `replies` nao fique bloqueada numa escrita. Teste: um `binding` que nunca responde, alarme disparado a mao, e depois do fim os descritores do pipe estao fechados e a task terminou (sem relogio real).
2. **Remova o `RLIMIT_AS`** (~:300-302). No Darwin atual nao e imposto, e se uma versao futura impuser, o `JSContext()` do JavaScriptCore reserva muito espaco virtual e todo `collie_run` falharia com "ended without an answer". Mantenha `RLIMIT_CPU` e a amostragem de `phys_footprint` a cada 10 ms (o teto real). Cuidado com `rlim_t(start.memory) * 2` que estoura se `memory > 2^63`: se algum `rlim_t` restar, use `multipliedReportingOverflow` ou limite o valor.
3. **Retorno entre ~528 KB e 1 MB vira erro total e perde os logs**: antes de 23ff3f43 era truncado. A descricao da ferramenta (`MCPServer.swift` ~:181, "64 KB of output") nao diz isso. Duas opcoes; escolha a menor: (a) acima do teto da saida (64 KB) trunque o valor e **mantenha os logs** com a marca `[collie: output truncated]`, so virando erro acima do teto de linha de 1 MB; ou (b) diga na descricao que um retorno acima de X vira erro e perde os logs. Registre a escolha e o motivo no `## Resultado`.
4. **Testes fracos** (nao enfraqueca nada que passa hoje):
   - `memoryIsSampledEvery10ms` e `mcpServerGateHoldsThree` so conferem constantes: troque por testes de comportamento (o gate recusa a 4a execucao pelo caminho do `runScript`; remova o gate do `runScript` e o teste falha), ou apague o teste tautologico se o comportamento ja e coberto por `fourthRunAtOnceIsRefused`.
   - O flag `exited` do `Child` e o `defer` com pid reciclado nao tem teste: um teste de `Child.stop()` com `exited = true` e um `kill` injetado que prova que nao e chamado (se remover o `exited`, falha).
   - `allocationLoopEndsUnderTheCeiling` depende de tempo e pode ser instavel com a maquina carregada: torne-o deterministico (o limite de memoria injetavel e a amostra disparada a mao) ou ajuste a folga para nao depender de 50 ms.
   - A integracao do aviso de plug-in malformado em `MCPServer.api` (o `note +`) nao e testada em lugar nenhum: um teste pelo caminho do `collie_api` com um plug-in externo de comando invalido mostra `// warning:` e as funcoes boas.
5. **Lembrete para a cr-3** (so no `## Resultado`, sem codigo): o gate de 3 e por processo `collie mcp`, nao global, e fica fora de `Sandbox.run`; um chamador novo que chame `run` direto o contorna. A cr-3 precisa do limite dentro de `run` ou de um estado compartilhado antes de abrir bindings que mudam estado.
6. **`die` do filho** (~:228-234) poe `O_NONBLOCK` no stdout compartilhado e usa o `encoder` estatico de outra thread: termina em `_exit`, sem efeito hoje. So deixe um comentario curto dizendo isso; nao mude o codigo.

## Criterios de aceite
- Suite nova `CollieRunCleanupTests` (>= 6, em `Tests/CollieRunKitTests/`) com os testes novos dos itens 1, 3 e 4 (descritores fechados e task terminada depois do alarme; retorno grande conforme a escolha do item 3; gate pelo `runScript`; `Child.stop()` com `exited` sem `kill`; aviso de plug-in malformado em `collie_api`; limite de memoria deterministico), cada um falha sem a correcao. Os testes tautologicos de `CollieRunHardeningTests` (item 4) sao trocados ou apagados la; a soma de testes de `CollieRunHardeningTests` + `CollieRunCleanupTests` nao fica abaixo de 15.
- `CollieRunSandboxTests` e `CollieRunDtsTests` continuam verdes.
- Sem relogio real, `sleep` nem porta fixa em teste novo; sem `Task.sleep`/`asyncAfter` novo em `Sources/`.
- `scripts/check-collie-run.sh cr-2c` passa; `lint.sh` e `check-architecture.sh` passam.

## Resultado
Tentativa 1 (2026-12-06): feito. `scripts/check-collie-run.sh cr-2c` passa (20 testes: 7 em `CollieRunCleanupTests`,
13 em `CollieRunHardeningTests`); com `CollieRunSandboxTests` e `CollieRunDtsTests` sao 49, todos verdes;
`MCPTests/mcpCollieApi` e `mcpCollieRun` passam; `lint.sh` e `check-architecture.sh` passam.
1. **task do `drive`**: o `Child` guarda a task (`keep`, que cancela na hora se o alarme ja disparou) e `finish` a
   cancela. O `binding` roda numa task propria e `bind` espera a primeira entre a resposta e o cancelamento (`Race`):
   um daemon que nunca responde segura so essa task, nao a da execucao (o `Client.call` nao precisa ouvir o
   cancelamento). Depois do `drive` o pai fecha o `reader` e, na fila `replies` atras das respostas pendentes, o
   `writer` (o filho ja foi morto: uma escrita presa no pipe falha). Teste `hungBindingLeavesNoTaskNorPipeAfterTheAlarm`
   (binding que ignora o cancelamento, alarme a mao, a task termina e os fds mudam de identidade `dev`/`ino`).
2. **sem `RLIMIT_AS`**: sairam `RLIMIT_AS` e `RLIMIT_DATA` (decisao: o `DATA` tinha o mesmo risco e o mesmo
   `rlim_t(memory) * 2`; sem eles nao sobra conta que estoure). Ficam `RLIMIT_CPU` e a amostra de `phys_footprint` a
   cada 10 ms, agora em `Sandbox.sample` (testavel).
3. **retorno grande: opcao (a)**. Um valor acima do que os logs deixam do teto (64 KB) vira texto cortado com
   `[collie: output truncated]`, os logs ficam e nao e erro; o erro so sobra como rede acima do teto de linha.
   Motivo: e menor que parece (3 linhas no filho), volta ao comportamento de antes de 23ff3f43 e da um teste de
   comportamento; a (b) so daria um teste de texto da descricao. O valor e cortado na metade do espaco livre (aspas
   podem dobrar o JSON) para o corte do pai na resposta inteira nunca quebrar o JSON. A descricao do `collie_run`
   diz isso. `oversizedResultIsAnError` virou `oversizedResultStaysUnderTheLimit` (a linha de 1 MB continua sem sair).
   Teste `bigReturnIsCutAndKeepsTheLogs`.
4. **testes**: `mcpServerGateHoldsThree` e `memoryIsSampledEvery10ms` apagados. O caminho do `runScript` e do
   `collie_api` saiu do `MCPServer` para o kit (`Sandbox.script`: argumento `code` + `Sandbox.runs`;
   `DtsGenerator.answer`: o texto com `// warning:`), para a suite do kit alcancar. Testes `scriptPathRefusesTheFourthRun`,
   `scriptWithoutCodeIsRefused`, `stopKillsOnlyAChildNotReaped` (`exited` com `kill` injetado que so anota),
   `memorySampleIsDeterministic`, `collieApiWarnsAboutAMalformedPlugin`. `allocationLoopEndsUnderTheCeiling` ficou
   como integracao com folga maior (`< 64 * 16` MB); a parte exata e o teste deterministico.
5. **lembrete para a cr-3**: o gate de 3 e por processo `collie mcp`, nao global, e fica fora de `Sandbox.run`
   (agora em `Sandbox.script`); quem chamar `run` direto o contorna. A cr-3 precisa do limite dentro de `run` ou de um
   estado compartilhado antes de abrir bindings que mudam estado.
6. **`die`**: comentario `ponytail` (O_NONBLOCK no stdout compartilhado, `encoder` estatico de outra thread, sem
   efeito por causa do `_exit`); codigo igual.
- Swift 6.2.4 quebrava (assert no type checker) com `async let` + closure final no teste do item 1: virou `Task`.
- Memoria: `5162a287` (limites conhecidos da cr-2b: itens 2, 3 e 5) e `7e526e7d` (cancelar task e fechar fds depois
  do alarme: item 1).
