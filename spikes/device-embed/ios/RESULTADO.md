# de-0 iOS: resultado (tela embutida + toque direto)

Medido em 2026-12-05, entre 20:58 e 21:08, por um agente do cercado. Código: `probe.m` (um arquivo ObjC) e `build.sh` nesta pasta. Nada em `Sources/` nem em `Tests/` mudou.

## Resumo

| Caminho | Toque até o quadro: mediana | p95 | N | Carga (1 min) |
|---|---|---|---|---|
| **Hoje**: `axe tap` (um processo por toque) + `axe stream-video` MJPEG (15 fps, q70, escala 0,5) | **6628 ms** | **9455 ms** | 19 (+1 estouro de 12 s) | 165 → 198 |
| Híbrido: `axe tap` + leitura direta da IOSurface | 2986 ms | 9980 ms | 20 | 198 → 131 |
| **Protótipo**: cliente HID aberto + leitura direta da IOSurface | **183 ms** | **247 ms** | 20 | 155 → 165 |
| Arrasto ao vivo (protótipo): evento de movimento até o próximo quadro mudado | **15,5 ms** | **34 ms** | 174 movimentos (6 arrastos) | 114 → 102 |
| Arrasto hoje: `axe swipe` (0,5 s) até o primeiro quadro mudado | 1536 ms | 1958 ms | 6 | 102 → 82 |

**O que pesa hoje é a entrada.** Trocar só a tela (linha do híbrido) ainda deixa segundos, porque cada `axe tap` abre um processo novo e conecta de novo ao simulador. O toque direto com cliente aberto corta para cerca de 0,2 s, mesmo com a máquina em carga de 150 a 165. Os 183 ms incluem o atraso do próprio Ajustes (o realce da célula e o início da animação da navegação); num app que reage no toque-down o número deve ser menor. O arrasto ao vivo acompanha o dedo quadro a quadro (mediana de 15,5 ms, mais ou menos um quadro a 60 Hz).

## Quadros por segundo, CPU e memória do leitor da tela

| Leitor | Situação | CPU | Memória (phys_footprint) | Quadros/s |
|---|---|---|---|---|
| `axe stream-video` (hoje) | bateria de toques, 152 s | 32,5 % | **3822 MB** | 4,0 entregues |
| `axe stream-video` | arrasto, 22 s | 79,5 % | 90 MB | 10,7 |
| `axe stream-video` | parado, 10 s | 54,5 % | 179 MB | 7,6 (manda quadro mesmo com a tela parada) |
| `probe` (IOSurface lida a cada 4 ms + HID) | toques, 25 s | 2,6 % | 8,3 MB | 21,8 mudanças/s |
| `probe` | arrasto, 22 s | 2,3 % | 8,1 MB | 22,4 mudanças/s |
| `probe` | parado, 10 s | 1,4 % | 8,4 MB | 0 (sem mudança, sem trabalho) |

Notas:
- O `axe stream-video` passou de **3,8 GB em 2,5 minutos** com a máquina carregada. É a mesma fila sem limite da memória ea7620b6; o limite de 512 MB do `SimSession` mataria esse stream no meio do uso.
- "Mudanças/s" do probe conta as leituras de 4 ms em que a grade amostrada mudou. Não é a taxa de quadros do simulador. O Ajustes não anima o tempo todo.
- O probe lê a superfície da memória compartilhada (IOSurface), sem codificar nem copiar a tela inteira: amostra 24×48 pixels. Um painel de verdade mostraria a IOSurface direto num `CALayer.contents`/Metal, também sem cópia.

## Como foi medido

- **Alvo:** Ajustes (com.apple.Preferences). O toque A abre "Geral" em (200, 323) pt e o toque B usa o "voltar" em (30, 90) pt, alternados; assim todo toque muda a tela. O arrasto vai de y=650 a y=300 pt em x=200 (rolagem da lista), alternando o sentido. Nenhum app do dono foi aberto e nenhum app foi compilado.
- **Detecção:** grade de 24×48 pontos (pula os 8 % de cima, onde fica o relógio). "Mudou" significa 6 ou mais células com diferença acima de 24 num canal. Antes de cada toque, a tela tem de ficar 0,6 s parada. O tempo começa no envio (lançamento do `axe tap` ou envio do HID down; no protótipo o up vai 30 ms depois, como o painel de hoje, que só manda o toque ao soltar).
- **Hoje:** o probe sobe o `axe stream-video` com os argumentos do `SimSession.swift:198`, corta os JPEGs (FFD8…FFD9) do stdout em memória e lança `axe tap -x -y --udid` por toque, como o `SimSession.input`. É o equivalente em linha de comando do painel: não deu para cronometrar dentro do painel sem mexer em `Sources/`.
- **Nenhum quadro nem vídeo gravado em disco.** Só logs de texto no rascunho. Disco livre durante as medições: 42 a 74 GB.
- **Ressalvas:** carga altíssima (76 a 226) e variando entre as rodadas, o que afeta mais o caminho de hoje (processos novos). Um valor de 31,9 ms no caminho de hoje é quase certamente um quadro atrasado do toque anterior chegando no stream; fica nos números, mas é ruído. No protótipo, o primeiro movimento de cada arrasto não muda a tela (fica dentro da folga de pan do UIScrollView) e por isso não entra na estatística ("first move: no samples"); os 174 são os movimentos 2 a 30.
- **Brutos (ms):** proto-tap: 258, 171, 198, 172, 247, 183, 202, 160, 180, 174, 165, 186, 222, 156, 236, 157, 200, 149, 194, 147. today-tap: 8047, 8343, 8590, 9037, 5577, 6661, 4689, 5632, 4564, 6628, 32, 5562, estouro, 6503, 5422, 6728, 5635, 8676, 6908, 9455.

## Versões

Xcode 26.3 (17C529); simulador iPhone 16e com iOS 26.3 (UDID 000BA2AE…); CoreSimulator 1051.17.8; SimulatorKit 16.0; axe 1.8.0; macOS 15.6.1 (24G90), Apple M1, 16 GB.

## Nomes verificados

| Nome na spec (a verificar) | Nome real | Fonte |
|---|---|---|
| `CoreSimulator` | `/Library/Developer/PrivateFrameworks/CoreSimulator.framework` | disco |
| `SimulatorKit` | `/Applications/Xcode.app/Contents/Developer/Library/PrivateFrameworks/SimulatorKit.framework` (fica dentro do Xcode) | disco |
| `SimDevice` do UDID | `[SimServiceContext sharedServiceContextForDeveloperDir:error:]` → `defaultDeviceSetWithError:` → `devicesByUDID[NSUUID]` | strings + runtime |
| `SimDeviceIOClient` | Existe: classe de runtime devolvida por `-[SimDevice io]` | runtime (`probe info`) |
| `ioPorts` | Existe: `-[SimDeviceIOClient ioPorts]`; cada porta tem `descriptor`. As portas e os descritores são proxies ROCK (`ROCKRemoteProxy-…`) que respondem NO a `respondsToSelector:`. | runtime |
| IOSurface do display principal | O descritor conforma a `SimDisplayIOSurfaceRenderable` (`framebufferSurface`, `maskedFramebufferSurface`, `registerCallbackWithUUID:ioSurfacesChangeCallback:`), a `SimDisplayRenderable` (`displaySize`, `registerCallbackWithUUID:damageRectanglesCallback:`) e, **novo no Xcode 26**, ao protocolo `SimScreen`: `registerScreenCallbacksWithUUID:callbackQueue:frameCallback:surfacesChangedCallback:propertiesChangedCallback:` e `unregisterScreenCallbacksWithUUID:`. Há dois renderáveis: o principal (displaySize 1170×2532, BGRA, 4736 bytes por linha) e um de 720×480 (externo/CarPlay). `displayClass` não existe no descritor (dá exceção "unrecognized selector"); o simctl mostra o valor como propriedade da porta. `framebufferSurface` devolve nil até haver um consumidor registrado; o `surfacesChangedCallback` entrega `(IOSurface, IOSurface)`. | `protocol_copyMethodDescriptionList`, `simctl io enumerate`, runtime |
| `SimDeviceLegacyHIDClient` | `_TtC12SimulatorKit24SimDeviceLegacyHIDClient` (classe Swift exposta ao ObjC): `initWithDevice:error:`, `sendWithMessage:freeWhenDone:completionQueue:completion:` | nm + runtime |
| Mensagens Indigo | `IndigoHIDMessageForMouseNSEvent(CGPoint *p, CGPoint *p2, uint32 target, NSEventType type, long edge, CGSize size)`: divide o ponto por `size` (razão 0..1), usa o alvo `0x32`, e **devolve NULL** para eventos de arrasto a menos de 16 ms do anterior. Também existem `IndigoHIDMessageForButton`, `ForKeyboardNSEvent`, `ForScrollEvent` e `IndigoHIDTargetForScreen`. | `otool -arch arm64e -tV` (prólogo: x0–x4 + d0/d1) |
| `FBFramebuffer` (idb) | Existe no FBSimulatorControl embutido no axe 1.8.0, agora em Swift: `FBFramebuffer.attachConsumer:onQueue:` e o protocolo `FBFramebufferConsumer` (`didChangeIOSurface:`, `didReceiveDamageRect`). | swiftinterface |
| `FBSimulatorHID` (idb) | Existe, só em Swift (não é @objc): `sendPurpleEvent`, transportes `indigo` e `dtuhid`. | swiftinterface |
| "o axe usa FBFramebuffer por baixo" | **Não para o stream:** a ajuda do `axe stream-video` diz "using screenshot capture". Daí o custo e a fila de memória. | `axe stream-video --help` |

## Riscos

1. **API privada, e quebra feio.** Com o callback de quadro registrado como `^(id, id)`, o `SimRenderServer` caiu (EXC_BAD_ACCESS em `objc_retain` dentro de `ROCKBlockProxy _forwardStackInvocation`; relatórios `SimRenderServer-2026-12-05-205407.ips` e `-205949.000.ips`). O CoreSimulator **desliga o aparelho** quando isso acontece ("bundle reloading is not implemented yet so shutting device down instead"). Isso derrubou o simulador **duas vezes** durante o spike; religuei com `simctl boot` (ele já tinha sido desligado uma vez antes, durante a limpeza de disco). A causa: o servidor invoca o bloco remoto com a assinatura do **nosso** bloco. Com blocos sem parâmetros (`^{}`) não houve mais queda (cerca de 90 toques e arrastos). **Para o produto:** isolar o leitor num processo auxiliar (um crash nosso não pode cair no app nem no daemon), conferir protocolos e assinaturas na partida (`protocol_copyMethodDescriptionList` com as assinaturas esperadas; se diferirem, voltar ao axe) e ter um teste de fumaça por versão do Xcode. O protocolo `SimScreen` é novo no 26; o caminho antigo (`registerCallbackWithUUID:…`) ainda existe.
2. **Versão do Xcode.** SimulatorKit fica dentro do Xcode.app; um Xcode novo pode mudar assinaturas (o `IndigoHIDMessageForMouseNSEvent` já mudou várias vezes ao longo dos anos). Detecção: `dlsym` mais teste de fumaça de um toque com um quadro de resposta. Se falhar, axe.
3. **Assinatura e carga.** O probe é um binário sem sandbox, assinado ad hoc, e carregou os dois frameworks com `dlopen` sem erro. Um app com sandbox ou hardened runtime precisa de `com.apple.security.cs.disable-library-validation` (ou de um helper fora do sandbox); o daemon, que já roda o axe fora do sandbox, carrega sem problema. Não testei de dentro do Collie.app.
4. **Fluxo do agente.** `device.ui` (`describe-ui`) continua no axe: não há leitura de acessibilidade aqui. `device.tap` e a gravação de fluxos podem passar a usar o mesmo cliente HID aberto (o ganho também vale para o agente). A gravação de fluxos grava toques, não vídeo, então não muda.
5. **Ponto e tamanho.** O probe assume escala 3 (pontos = pixels/3). O produto deve ler a escala pelo `SimDeviceType` ou pelo `displaySize` da porta.

## Recomendação: **VAI** (iOS)

O ganho é de uma ordem de grandeza no toque (cerca de 6,6 s para cerca de 0,18 s na mediana, sob carga), com arrasto ao vivo e um leitor de 8 MB e 2 % de CPU no lugar de um processo de 54 a 80 % de CPU que já chegou a 3,8 GB. O risco é real (API privada que derruba o aparelho se usada errado) e se controla com processo isolado, verificação na partida e fallback para o axe.

Fatias sugeridas:
- **de-1 iOS toque:** helper `collie-simhid` (processo longo, um por simulador) com `SimDeviceLegacyHIDClient` e Indigo; o painel manda down, move e up ao vivo (fim do "um swipe ao soltar"); `device.tap` usa o mesmo helper; fallback para axe se o `dlsym` ou o teste de fumaça falhar. **Sozinha já tira os segundos**, porque a entrada é o gargalo.
- **de-2 iOS tela:** o mesmo helper (ou outro) registra `SimScreen` com blocos `^{}`, recebe a IOSurface e a passa ao app por mach port/XPC (`IOSurfaceCreateMachPort`); o painel põe a superfície num `CALayer`. Sem JPEG e sem fila: some o risco de 27 GB.
- **de-3 verificação por versão:** na partida, conferir protocolos e assinaturas e um toque com quadro de resposta; registrar a versão do Xcode e cair para o axe.
- **de-4 escolha automática:** embutido no simulador local, axe como reserva, scrcpy no Android físico (junto com a fatia do Android).

## Limpeza

Nenhum processo meu ficou rodando (`pgrep` sem `axe` nem `probe`). O simulador ficou ligado, com o Ajustes aberto. O binário `probe` é gerado pelo `build.sh` e foi apagado; os screenshots de orientação ficaram só no rascunho da sessão. Não rodei `scripts/ci/lint.sh` nem `check-architecture.sh`: a pasta tem só `.m`, `.sh` e `.md`, fora de `Sources/`.
