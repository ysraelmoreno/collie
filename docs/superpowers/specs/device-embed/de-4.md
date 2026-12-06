# de-4: caminho embutido para o agente, rotulo no painel e limpeza

Leia `README.md` desta pasta e os `## Resultado` de de-1, de-2 e de-3.

## O que construir
1. **Agente**: `device.tap`, `device.swipe`, `device.key`/botoes do iOS (`DeviceService+iOS.swift`) passam pelo `collie-simhid` da sessao quando ele estiver pronto (sobe um se nao houver painel aberto, e para depois de um tempo ocioso, com relogio injetado); senao, `axe` como hoje. No Android emulador com gRPC, `device.tap`/`device.swipe` vao por `sendTouch`/`streamInputEvent`; aparelho fisico continua no adb/helper de hoje. `device.ui` (arvore de acessibilidade) nao muda.
2. **Rodape do painel** (`DeviceFooter`): mostra o caminho ativo como texto e cor (`embutido` / `axe` / `gRPC` / `scrcpy`), lido do `transport` do status; o tour de funcionalidades e o `docs/feature-map.md` citam o rotulo (as guardas `feature-map`/`feature-tour` do lint exigem).
3. **Vigia do simulador**: com o caminho embutido, o `pollIOS` do `DeviceService` (hoje `simctl list devices -j` a cada 2 s, que enche `~/Library/Logs/CoreSimulator/CoreSimulator.log` a ~1 GB/dia, memoria 8fff8770) passa a checar a cada 15 s quando algum painel iOS esta aberto, e nao checa quando nenhum esta; a queda do simulador continua detectada pela sessao (helper/servico que perde o aparelho avisa na hora).
4. **Documentacao**: `CHANGELOG.md` ganha a entrada em `## [Unreleased]` (Changed: painel de aparelho embutido, toque ao vivo; Added: dependencia grpc-swift).

## Criterios de aceite
- Suite `DeviceTransportTests` (>= 8), com fakes: `device.tap`/`swipe`/`key` do iOS pelo helper quando pronto e pelo axe quando nao; helper do agente para apos o ocioso (relogio injetado); Android emulador por gRPC e fisico por adb; rotulo do rodape para cada `transport`; intervalo do vigia 15 s com painel e nenhum `simctl` sem painel.
- `scripts/ci/lint.sh` e `scripts/ci/check-architecture.sh` passam.

## Vetos da revisao (tentativas 1 e 2; a tentativa 2 recusou de novo os 2 primeiros)
1. **Helper do agente sem painel nunca para** (`DeviceService.swift` ~1033): sem painel aberto o `watch` cancela o poller, e `reapAgentHID` so roda dentro de `pollIOS`/`watch`; o helper que `hidLink` sobe nesse caso fica vivo ate `stop`. Corrija com um timer de ociosidade proprio do helper do agente (relogio injetado) ou mantendo o poller enquanto `agentHID` nao estiver vazio.
2. **Teste do caso sem painel**: `theAgentHelperStopsAfterItsIdleTime` registra painel e chama `pollIOS` a mao; nao cobre o agente sem painel e sem poller. Teste sem `watchIOSForTest`: o helper termina depois de `agentHIDIdle`.
3. **Esperas sem prazo** (`DeviceTransportTests.swift` ~170): `touches(link, n)` e o laco `for await` do emulador falso travam a suite se o evento nao vier. Todo espera tem prazo injetado (ou limite de iteracoes) e falha com `Issue.record` dizendo o evento que faltou. Sem relogio nem sleep reais.
4. **Vigia pela fiacao real** (tentativa 1): o teste do vigia so chamava as funcoes puras de `SimctlWatch`. Monte um `DeviceService` com `xcrun` falso que conta chamadas e `now` injetado; rode `pollIOS` com um painel iOS e com nenhum; afirme 0 chamadas sem painel e 1 a cada 15 s com painel.
5. **Roteamento pelo `DeviceService`** (tentativa 1): os testes iOS so exercitavam `SimAgentHID.send`. Chame `device.tap`/`swipe`/`key`/botao via `DeviceService.run`, com `SimAgentHID` falso e o fake-axe: pelo helper quando pronto, pelo axe quando nao.
6. A tentativa 2 teve 8 achados; so os dois acima chegaram ao aviso final. Releia o `collie work status --events` para o resto antes de comecar.

## Resultado
Tentativa 4 (2026-12-06, laço autônomo): o laço desfez o código da tentativa 3 (reflog 2057933e); reaplicado por fast-forward e corrigido o veto que sobrou: o tour não citava o rótulo do rodapé. Decisão: o rótulo entra no texto do cartão `device` (não num cartão novo), nas duas línguas.

Tentativa 3 (2026-12-06, laço autônomo). Partiu do código da tentativa 2 (b965d895 e e8cdd622, recuperados do reflog e reaplicados como a8614973 e e091ba53) e corrigiu os vetos em 3f4ee874 e no commit seguinte.
`scripts/check-device-embed.sh de-4` passa; `DeviceTransportTests` 14 (13 no daemon, 1 no painel); `lint.sh` e `check-architecture.sh` passam. Rodando junto `DevicePanelTests`, `SimWatchTests`, `SimCommandTests`, `FlowGuardTests`, `SimSessionTests` e `DeviceTransportTests` (135 testes em paralelo), 2-3 testes Android diferentes a cada rodada (FlowGuard e `emulatorTapAndSwipeGoOverGrpcNotAdb`) caem com `adb start-server failed`: o `Adb.startServer` tem prazo de 10 s, que o adb falso estoura sob essa carga. O caminho Android não mudou nesta tentativa, e o mesmo teste passa sozinho e no check.

- **Agente iOS** (`DeviceService+iOS.swift`): `device.tap` (x/y e `--ref`), `device.swipe`, `device.key` (teclas e botões Início/Bloquear) viram `SimInput` e passam por `touch` → `hidLink`: o helper da `SimSession` do painel quando pronto (`SimSession.readyLink`); sem sessão, um helper do agente por UDID (`agentHID`), lançado pela mesma fábrica do painel (`DeviceService.simHID`, `SimHIDFactory`), tamanho de `simPoints` ou de um `describe-ui`. Para depois de `agentHIDIdle` (60 s) sem uso (`reapAgentHID`, relógio injetado `now`). Veto 1: o poller do `DeviceService` agora roda enquanto houver painel **ou** helper do agente (`syncPoller`), então o helper subido sem painel aberto também para por ociosidade; fechar painéis não o mata mais (só o ocioso, uma `SimSession` do painel que assume o simulador, ou `stop`). Falha no meio = helper terminado e a entrada inteira pelo `axe` uma vez. Sem helper: `axe` como antes. `device.text` e `device.ui` não mudam.
- **Agente Android**: com a `EmulatorSession` do painel em gRPC (tamanho conhecido, sem fallback), `tap`/`swipe` vão por `agentTouch` no `streamInputEvent` aberto (pixels do aparelho, pressão 1 em cada ponto, 0 no fim; swipe com um ponto a cada 16 ms do `ms`). Senão (físico, fallback scrcpy, sem viewer), helper/adb como hoje.
- **Rodapé** (`DeviceFooter`): `DevicePath.of(ios:transport:input:)` → "embutido" (iOS `iosurface` + `hid`), `axe`, `gRPC`, `scrcpy`; verde nos caminhos diretos; o detalhe ("<tela> · toque <caminho>") vai para a dica. No Android o painel passa a ler o `transport` do `deviceStatus` (nil = scrcpy). `docs/feature-map.md` cita o rótulo, e o texto do cartão `device` do tour (`FeatureTour.swift`) cita os quatro rótulos (embutido, axe, gRPC, scrcpy).
- **Vigia** (`pollIOS`, agora interno): com `simHID` presente, `simctl list devices -j` no máximo a cada 15 s (`simctlEmbedded`) com painel iOS aberto; nenhum sem painel (como antes); a varredura de crash reports segue a cada tick. Sem helper empacotado, 2 s como antes. Ao fechar o último painel iOS, o próximo abre com uma leitura imediata.
- **CHANGELOG**: `## [Unreleased]` com Added (grpc-swift) e Changed (painel embutido, toque ao vivo, rótulo, vigia de 15 s).
- **Testes da tentativa 3** (vetos 1-3): a pausa entre ticks do poller é injetada (`pause`, padrão `Task.sleep`, a mesma linha de antes); o teste libera um tick por vez. `withNoPanelOpenTheAgentHelperStopsAfterItsIdleTimeByThePoller`: sem `watchIOSForTest`, o tap liga o poller real; a 59 s o helper continua, a 60 s termina, o poller para e nenhum `simctl list` além do `requireBooted` do tap. Toda espera (streaming do emulador, toques no gRPC, pausa do poller, término do helper) passa por `bounded`: limite de `Task.yield`, sem relógio nem sleep, e `Issue.record` dizendo o evento que faltou.
- **Testes** (pedidos da revisão da tentativa 1): pelo `DeviceService.run` com xcrun/axe/adb falsos por teste e helper em memória: tap/swipe/key/botão pelo helper quando pronto; pelo `axe` com helper não pronto e sem helper; falha no meio → `axe` uma vez; sessão do painel sem helper pronto → `axe` e nenhum segundo helper; ocioso de 60 s com relógio injetado e o `pollIOS`; vigia pelo `pollIOS` contando `simctl list` (1 por 15 s com painel, 0 sem painel, 1 por tick sem helper); emulador por gRPC (nada no adb) e físico pelo `adb shell input tap`.

Decisões (sem ninguém para perguntar):
- Sessão do painel ainda subindo o helper, ou já no `axe`, dá `axe` ao agente: sem segundo cliente HID no mesmo simulador.
- Ocioso do helper do agente: 60 s; conferido a cada tick do poller (2 s), que fica vivo enquanto houver helper do agente, em vez de um timer próprio (nenhum sleep novo em Sources; um laço só).
- Uma `SimSession` de painel que sobe para o mesmo simulador termina o helper do agente (um cliente HID por simulador).
- A queda do simulador com o caminho embutido é ouvida pela sessão (helper que sai = `onGone` → `axe`, de-1b) e, no pior caso, pelo `simctl list` em até 15 s, que encerra as sessões.
- Swipe do agente no emulador: os pontos saem de uma vez, sem ritmo (o lint proíbe sleep novo); se o emulador ler como fling, ritmar com timer injetado.
- `requireBooted` antes de cada comando do agente continua chamando `simctl list` (por comando, não por polling).

O veto 6 pedia o resto dos 8 achados da tentativa 2 em `collie work status --events`; neste cercado ele responde `No active work.`, então só os vetos escritos acima foram tratados.

Para o teste de fumaça do Pastor: (1) `collie device tap` com o painel aberto não deixa `axe` no `ps`; sem painel, um `collie-simhid` aparece e some ~60 s depois; (2) rodapé "embutido" em verde no iOS, `gRPC` no emulador, `scrcpy` no físico; (3) `CoreSimulator.log` cresce ~7x menos com o painel aberto; (4) swipe do agente no emulador rola sem virar fling.

Memória: DE2D92BC (polling só com painel aberto e intervalo maior quando ninguém observa: base do vigia de 15 s); 5ea8daed (helper que não responde/morre cai para o `axe`: base do fallback do agente).
