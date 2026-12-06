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
(preencher)
