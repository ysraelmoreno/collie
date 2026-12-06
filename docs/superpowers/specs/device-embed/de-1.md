# de-1: iOS toque por cliente HID aberto (helper `collie-simhid`)

Leia `README.md` desta pasta e `spikes/device-embed/ios/RESULTADO.md` (nomes verificados, riscos). Hoje cada `SimInput` vira um processo `axe` novo (`SimSession.input`, `Sources/CollieDaemonKit/Devices/SimSession.swift` ~:131), de 2 a 9 s por toque; o painel (`Sources/ColliePlugins/DevicePanel.swift`, `mouse(_:at:)`) so manda o gesto ao soltar.

## O que construir
1. **Executavel `collie-simhid`** (novo `executableTarget` no `Package.swift`, sem dependencia nova; copiado para `Contents/Helpers/` no `scripts/bundle-app.sh` como o `collie-ctty`). Um processo longo por simulador: `collie-simhid --udid <UDID>`. Carrega por `dlopen` o CoreSimulator (`/Library/Developer/PrivateFrameworks/CoreSimulator.framework`) e o SimulatorKit (do Xcode ativo, `xcode-select -p` + `/Library/PrivateFrameworks/SimulatorKit.framework`), acha o `SimDevice` (`SimServiceContext sharedServiceContextForDeveloperDir:error:` -> `defaultDeviceSetWithError:` -> `devicesByUDID`) e abre um `SimDeviceLegacyHIDClient` (`initWithDevice:error:`). Le do stdin uma linha JSON por evento e manda mensagens Indigo (`IndigoHIDMessageForMouseNSEvent`, `...ForButton`, `...ForKeyboardNSEvent`) por `sendWithMessage:freeWhenDone:completionQueue:completion:`. Responde uma linha JSON por evento (`ok` ou erro) no stdout.
2. **Verificacao na partida**: antes de dizer `ready`, confere com `dlsym`/runtime que cada simbolo, classe e seletor usado existe (e as assinaturas esperadas, quando o runtime as expoe). Faltou algo = sai com codigo proprio e a lista do que faltou; o daemon cai para o `axe`. Escreve na primeira linha a versao do Xcode e `ready`.
3. **Protocolo** (puro, em `CollieDevice`, testavel): `SimHIDEvent` = `touch(phase: down|move|up, x, y)` em pontos, `key(usage, down)`, `button(name, down)`; codificacao JSON de ida/volta. A conversao ponto -> razao 0..1 usa o tamanho em pontos da tela (o `videoMeta` que o `SimSession` ja le), nao uma escala fixa. Respeite o limite do Indigo: movimento a menos de 16 ms do anterior e descartado por ele; o helper so manda o ultimo movimento pendente a cada 16 ms (coalescer, sem relogio real nos testes: relogio injetado).
4. **Daemon**: o `SimSession` sobe o `collie-simhid` na partida (um por sessao, morre com ela, `LongProcess` como o stream) e manda por ele `tap`, `swipe` (como down, moves, up), `key` e `button`; `text` continua no `axe type`. Helper ausente, falhou na verificacao ou morreu = volta ao `axe` sem perder o evento, e o status do painel diz qual caminho esta ativo (`transport: "hid"|"axe"`).
5. **Painel**: no iOS, manda `down`, `move` (coalescido) e `up` ao vivo, como no Android (fim do "um swipe ao soltar"). Novo caso em `SimInput` para o toque ao vivo (`touch(phase:x:y:)`); `tap`/`swipe` continuam aceitos (agente e compatibilidade).

## Criterios de aceite
- Suite `SimHIDTests` (>= 10): codificacao/decodificacao do protocolo; razao do ponto com tamanhos diferentes; coalescer de movimento com relogio injetado (ultimo vence, nada perdido no `up`); `SimSession` com helper fake roteia tap/swipe/key/button pelo helper e `text` pelo axe; helper que sai na verificacao ou morre no meio = fallback para axe com o evento entregue uma vez; painel gera down/move/up ao vivo.
- Ajuste as guardas que liam o caminho antigo (ex.: testes de `SimGesture`) sem enfraquecer o que provavam; liste-as no `## Resultado`.
- `scripts/ci/lint.sh` e `scripts/ci/check-architecture.sh` passam.

## Resultado
(preencher)
