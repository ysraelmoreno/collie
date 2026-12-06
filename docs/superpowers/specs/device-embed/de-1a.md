# de-1a: helper `collie-simhid` e a logica pura do toque (sem o daemon)

Decisao do dono (2026-12-06): a de-1 foi recusada duas vezes em duas rodadas (vetos em `de-1.md`); ela vira **de-1a** (este helper) e **de-1b** (sessao do daemon e painel). Leia `README.md` desta pasta, `de-1.md` inteira (o que construir e os vetos 1 a 7) e `spikes/device-embed/ios/RESULTADO.md`. Esta fatia **nao mexe** em `SimSession`, `DeviceService` nem `DevicePanel`.

## O que construir
1. **Protocolo puro em `CollieDevice`**: `SimHIDEvent` (`touch(phase: down|move|up, x, y)` em pontos, `key(usage, down)`, `button(name, down)`), `SimHIDReply` (`ready`/`missing`/`ok`/`error` com motivo), `SimHID.ratio` (ponto -> 0..1 pelo tamanho da tela, com corte), `SimHID.events` (tap/swipe/key/button do `SimInput` viram eventos; `text` nao), `SimHIDCoalescer` (movimento a menos de 16 ms retido, o ultimo vence, sai antes do `up`; relogio injetado).
2. **`SimHIDPump` puro em `CollieDevice`** (veto 6): o laco do helper com envio, temporizador e saida **injetados**. Regras: o `ok` de um evento so sai na **conclusao** do envio (nao na escrita); envio sem conclusao no prazo (2 s) = responde `error` com motivo `send-timeout` **e encerra com codigo proprio** (`SimHID.exitWedged`), porque um cliente travado nao volta (veto 5, lado do helper); no EOF da entrada espera as conclusoes pendentes e sai, ou sai no prazo se elas nao vierem (veto 4).
3. **Executavel `collie-simhid`** (`executableTarget` so com `CollieDevice`; copiado para `Contents/Helpers/` no `scripts/bundle-app.sh` e incluido onde a assinatura dos helpers e conferida): `--udid U --width W --height H`. Carrega CoreSimulator e SimulatorKit por `dlopen`, confere classes, seletores e simbolos **antes** de abrir o `SimDeviceLegacyHIDClient`; faltou algo = `{"missing":[...],"xcode":...}` e sai com `SimHID.exitMissing`. Primeira linha boa: `{"ready":true,"xcode":"..."}`. Usa o `SimHIDPump`. Nomes verificados no de-0 e na tentativa anterior: `IndigoHIDMessageForMouseNSEvent` (alvo 0x32), teclado por `IndigoHIDMessageForKeyboardArbitrary(usage, 1|2)`, botoes por `IndigoHIDMessageForButton(fonte, 1|2, 0x33)` (home 0x0, lock 0x1; nao medidos no aparelho).

## Criterios de aceite
- Suite `SimHIDHelperTests` (>= 12): codificacao/decodificacao do protocolo; razao com tamanhos diferentes e corte; `events` de tap/swipe/key/button; coalescer com relogio injetado (ultimo vence, nada perdido no `up`); `SimHIDPump` com envio fake: `ok` so depois da conclusao, conclusao que nao vem = `error send-timeout` e saida `exitWedged`, EOF com envio pendente nao sai antes da conclusao, EOF sai no prazo sem conclusao. Cada regra com um teste que falha sem ela.
- O bundle copia o `collie-simhid` e a conferencia de assinatura o inclui (teste por `#filePath`).
- `scripts/ci/lint.sh` e `scripts/ci/check-architecture.sh` passam.

## Resultado
Tentativa 1 (2026-12-06). Commits 7b20e5ae (codigo e testes) e o seguinte (nome da flag de EOF).
- `Sources/CollieDevice/SimHID.swift`: `SimHIDEvent`, `SimHIDReply` (linhas `{"ready":true,"xcode":…}`, `{"missing":[…],"xcode":…}`, `{"ok":true}`, `{"error":…}`), `SimHID.ratio`/`events`/`line`, `SimHIDCoalescer`, `SimHIDPump`.
- `Sources/collie-simhid/main.swift`: `executableTarget` so com `CollieDevice`; confere os 2 frameworks, 5 seletores e 3 simbolos Indigo antes de abrir o `SimDeviceLegacyHIDClient`; usa o `SimHIDPump` na fila principal (timers por `DispatchSourceTimer`).
- Bundle: `scripts/bundle-app.sh` compila e copia para `Contents/Helpers/`; `CodeSignature.appAndHelpers` confere `collie-simhid`.
- Testes: `SimHIDHelperTests`, 17 passando (`scripts/check-device-embed.sh de-1a` ok); `lint.sh` e `check-architecture.sh` ok.
- Fumaça local (sem toque): UDID falso -> `{"missing":["SimDevice …"]}` e saida 3; simulador ligado (iPhone 16e, Xcode 26.3) -> `{"ready":true,"xcode":"26.3 (17C529)"}` e saida 0 no EOF. Toque, teclas e botoes ficam para o teste do Pastor.

Decisoes (laco autonomo):
- Uma resposta por linha da entrada, na ordem da entrada; o movimento coalescido e respondido junto com o que o substituiu.
- Envio sem conclusao em 2 s: toda linha sem resposta recebe `error send-timeout` e o helper sai com `exitWedged` (4); faltou algo = `exitMissing` (3); argumentos ruins = 2.
- EOF: o movimento retido sai, e o helper sai com 0 quando tudo concluir ou depois de `eofGrace` (1 s, menor que o prazo de envio: o daemon fechou a entrada, e saida ordenada, nao travamento).
- O argumento do bloco de conclusao e ignorado (tipo nao verificado): conclusao = entregue. Linha que nao decodifica = `error bad-event`.
- Ponto enviado ao Indigo em pontos ja cortados pelo `SimHID.ratio` com o tamanho real (como o probe medido no de-0), nao razao com tamanho 1.

Memoria: 5ea8daed (prazo estourado = helper morto: base do `exitWedged`).
