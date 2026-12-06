# de-1b: sessao do daemon e painel pelo `collie-simhid` (fallback `axe`)

Leia `README.md` desta pasta, `de-1.md` (vetos 1 a 7) e o `## Resultado` da `de-1a.md` (o helper, o protocolo e o `SimHIDPump` ja existem: use-os, nao os reescreva). Hoje cada `SimInput` vira um processo `axe` (`SimSession.input`, `Sources/CollieDaemonKit/Devices/SimSession.swift`).

## O que construir
1. **`SimHIDProcess`** (daemon): sobe `collie-simhid` como `LongProcess` com stdin, grupo proprio, morre com a sessao. **Prazo do `ready`** (veto 1, relogio injetado): no prazo, `terminate()` e transporte `axe` em segundos. `missing`/saida antes do `ready` = nil; saida depois do `ready` = `onGone`. `end` cancela uma partida ainda sem `ready`.
2. **`SimSession`**: `tap`/`swipe`/`key`/`button`/`touch` pelo helper quando pronto; `text` no `axe type`. Resposta `error send-timeout`, saida `exitWedged` ou helper morto = derruba o elo (`dropHID`) e o evento vai pelo `axe` **uma vez** (veto 5). **`end()` no meio de um gesto** (veto 3): conferir `ended` sob o lock a cada passo e sair **sem** fallback quando a sessao acabou; fallback so quando o helper morreu. **Fila** (veto 7): um `move` novo substitui um `move` ainda na fila (no fim); `down`, `up` e o fim de um gesto nunca sao descartados pelo `maxPending`.
3. **Status**: quadro `StreamFrame.deviceTransport("hid"|"axe")` quando um helper foi tentado; o rodape do painel mostra o caminho no lugar de "simctl".
4. **Painel** (`DevicePanel`, iOS): manda `touch` down, move (no maximo um a cada 16 ms; o retido sai com o proximo evento ou antes do `up`) e up ao vivo. Novo caso `SimInput.touch(phase:x:y:)`; `tap`/`swipe` continuam aceitos. Gravacao de fluxos (`DeviceService.panelTap`, `viewerChangesScreen`): toque ao vivo conta no down, como no Android.

## Criterios de aceite
- Suite `SimHIDSessionTests` (>= 12), com helper fake (script em `Tests/Fixtures`) e relogio injetado, um teste por veto que falha sem a correcao: (a) `missing` e saida 3 -> nil e `axe`; (b) `ready` e depois saida -> `onGone` e `axe`; (c) nunca responde -> prazo mata o processo e transporte `axe`; `send-timeout` -> evento pelo `axe` uma vez e transporte `axe`; `end()` no meio de um swipe -> nada pelo `axe` depois do fim; inundar de moves atras de um passo bloqueado -> o `up` chega; roteamento hid/axe por tipo de evento; painel gera down/move/up ao vivo.
- Ajuste as guardas que liam o caminho antigo (ex.: `DevicePanelTests`, testes de `SimGesture`) sem enfraquecer o que provavam; liste-as no `## Resultado`.
- `scripts/ci/lint.sh` e `scripts/ci/check-architecture.sh` passam.

## Resultado
Tentativa 1 (2026-12-06). Commits fa72435c (codigo e testes) e as correcoes seguintes (compilacao, corrida do `onGone`, lint).
- `SimHIDProcess` (`Sources/CollieDaemonKit/Devices/SimHIDProcess.swift`), atras do protocolo `SimHIDLink` (`ready`/`send`/`terminate`):
  `LongProcess` com stdin (o `init` por linhas ganhou `stdin:`), grupo proprio, `--udid --width --height` do `videoMeta`.
  Prazo do `ready` por timer injetado (`after`, `DispatchSource` por padrao, como o `SimHIDPump`): no prazo, `terminate()` e `false`.
  `missing` ou saida antes do `ready` = `false`; saida depois = `onGone`; `error send-timeout` = `send` devolve `false` e mata o helper.
- `SimSession`: helper sobe depois do meta, em segundo plano (o `start` nao espera); fila de `Job` (`SimInput` + argumentos do `axe`);
  `run` confere `ended` antes de cada evento e sai sem fallback quando a sessao acabou (veto 3); falha do helper = `dropHID` e o
  `SimInput` inteiro vai pelo `axe` uma vez (veto 5); `move` novo substitui `move` no fim da fila, `down`/`up` nunca caem no
  `maxPending` (veto 7). `end()` mata o helper pronto ou ainda partindo. Toque ao vivo pelo `axe`: um tap ou swipe no `up`
  (`SimGesture.classify` desde o `down`). `inputsDone()` para os testes.
- `StreamFrame.deviceTransport(String)`: enviado quando o helper foi tentado (e a quem entra depois); o rodape iOS mostra
  "<tela> · toque hid|axe" no lugar do antigo "simctl".
- Painel: `SimLiveTouch` (sobre o `SimHIDCoalescer` do de-1a) manda down, move (1 a cada 16 ms; o retido sai com o proximo evento,
  antes do `up`) e up ao vivo. `SimInput.touch(phase:x:y:)` novo; `tap`/`swipe` seguem aceitos.
- Gravacao de fluxos: `viewerChangesScreen` conta o toque ao vivo so no `down`; `panelTap` grava um `up` a ate 16 do `down`, como no Android.
- Daemon: `DaemonConfig.simhidHelper` (collied: `collie-simhid` ao lado do `collie-ctty`) -> `DeviceService(simhid:)`.
- Testes: `SimHIDSessionTests` 16 (14 no daemon com `Tests/Fixtures/fake-simhid.sh` e link em memoria, 2 do painel em `ColliePluginsTests`);
  `scripts/check-device-embed.sh de-1b`, `lint.sh` e `check-architecture.sh` ok.

Guardas ajustadas:
- `DevicePanelTests.iosPanelSendsSimInput` / `iosPanelFollowsRotation`: o primeiro `in` agora e `touch(.down)` no mesmo ponto
  (o mapeamento e a rotacao seguem provados pelas coordenadas).
- `clickIsTap`, `dragIsSwipe`, `longPressStillTap`: inalterados; `SimGesture` mudou para `CollieDevice` (publico), agora como fallback `axe`.
- `FlowActionRecordingTests.panelTapDecodesTapsNotDrags`: inalterado (o `tap` do agente segue gravado); o toque ao vivo tem teste novo.

Decisoes (laco autonomo):
- `SimHIDProcess` e `init` + `ready()` em vez de um `start` que devolve nil: a sessao guarda o processo ainda partindo e o `end` o mata.
- Sem prazo do lado do daemon para cada resposta: o `send-timeout` do proprio helper (de-1a) cobre; helper travado sem sair fica para o Pastor.
- Gesto meio entregue quando o helper morre e refeito inteiro pelo `axe` (a morte do helper solta o dedo).
- Erro que nao e `send-timeout` (ex.: `bad-event`) conta como respondido: o `axe` nao faria melhor.
- `panelTap` iOS usa a mesma tolerancia de 16 do Android (em pontos).

Memoria: 5ea8daed (prazo estourado = helper morto: base do `send` falso e do `dropHID`).
