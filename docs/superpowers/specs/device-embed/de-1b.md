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
(preencher)
