# de-2: iOS tela pela IOSurface do simulador (servico XPC do app)

Leia `README.md` desta pasta e `spikes/device-embed/ios/RESULTADO.md`. Hoje a tela vem do `axe stream-video` (MJPEG, 32-80 % de CPU, chegou a 3,8 GB em 2,5 min; `SimSession` mata acima de 512 MB). O de-0 leu a IOSurface direto com 8 MB e ~2 % de CPU.

## O que construir
1. **Servico XPC `CollieSimScreen.xpc`** dentro do app (`Contents/XPCServices/`), montado e assinado pelo `scripts/bundle-app.sh` (mesmas opcoes de `codesign` dos outros binarios; o codigo vem de um `executableTarget` novo). Isola a API privada: uma queda dele nao derruba o app nem o daemon.
   - Carrega CoreSimulator/SimulatorKit como no de-1, acha o `SimDevice`, pega `-[SimDevice io]` -> `ioPorts`, escolhe o descritor do display principal (conforma a `SimDisplayIOSurfaceRenderable`/`SimDisplayRenderable`; o maior `displaySize`, nao o 720x480 externo).
   - Registra `registerScreenCallbacksWithUUID:callbackQueue:frameCallback:surfacesChangedCallback:propertiesChangedCallback:` (protocolo `SimScreen`, Xcode 26) **com blocos sem parametros (`^{}`)**: com `^(id, id)` o `SimRenderServer` caiu e o CoreSimulator desligou o aparelho duas vezes no de-0. Sem `SimScreen`, usa `registerCallbackWithUUID:ioSurfacesChangeCallback:` / `damageRectanglesCallback:`. Nos callbacks le `framebufferSurface` e avisa o app.
   - Desregistra (`unregisterScreenCallbacksWithUUID:`) ao fechar.
2. **Interface XPC** (`NSXPCConnection(serviceName:)`): `attach(udid)` / `detach`; o servico manda ao app a `IOSurface` (o objeto `IOSurface` e transferivel por XPC) quando ela muda, e um aviso a cada quadro novo; nada de copiar pixels.
3. **Painel** (`DevicePanel`, iOS): poe a superficie em `CALayer.contents` (a camada `image` que hoje recebe o JPEG) e marca para redesenhar a cada aviso de quadro. A geometria (moldura, ponto do toque) usa o `displaySize` e a escala reais, nao 3 fixo.
4. **Fallback**: servico ausente, verificacao falhou, sem superficie em X avisos, ou servico caiu = o painel volta ao stream do daemon (`axe stream-video`, caminho de hoje) e mostra no rodape qual caminho esta ativo. Com a tela embutida ativa, o painel **nao** pede o stream ao daemon (o `axe stream-video` nao sobe).
5. **Verificacao na partida** do servico, igual ao de-1: simbolos, classes, seletores e protocolos conferidos antes de registrar qualquer callback; faltou = erro com a lista, sem registrar nada.

## Criterios de aceite
- Suite `SimScreenTests` (>= 8), com fake do lado privado: escolha do display principal entre varios descritores; verificacao na partida recusa quando falta seletor/protocolo e nao registra callback; o painel escolhe o caminho embutido quando o servico entrega superficie e cai para o stream quando nao entrega ou cai; com o embutido ativo o stream do daemon nao e pedido; geometria com escala 2 e 3.
- `scripts/bundle-app.sh` monta `Contents/XPCServices/CollieSimScreen.xpc` (um teste por `#filePath` confere a linha de copia e a assinatura).
- `scripts/ci/lint.sh` e `scripts/ci/check-architecture.sh` passam.

## Resultado
Feito em 2026-12-05 (laço autônomo, tentativa 1). `scripts/check-device-embed.sh de-2`: 12 testes em `SimScreenTests`, verdes; `lint.sh` e `check-architecture.sh` passam; `SimSessionTests` (com o teste novo `withoutVideoNoStreamUntilAViewerAsks`) e os testes do painel (`DevicePanelTests`, `iosPanel*`) continuam verdes. Memórias usadas: 630c7618 (superfície nil sem consumidor; display pelo maior `displaySize`), 21823427 (lógica de registro/encerramento num tipo testável, não no executável).

- **Módulos**: `CollieSimScreenKit` (alvo novo, só Foundation/IOSurface; regra nova proíbe AppKit/SwiftUI nele) tem o contrato XPC (`SimScreenService`/`SimScreenClient`, `SimScreenXPC.serviceName = dev.collie.app.SimScreen`), a verificação na partida (`SimScreenCheck`), `MainDisplay.pick` e `SimScreenServer` (registra, manda a superfície e os avisos de quadro, desregistra), atrás de `SimScreenProbe`/`SimScreenBackend`. O `executableTarget` `CollieSimScreen` é o serviço: `Runtime.swift` com as chamadas ObjC reais (`objc_msgSend` por `dlsym`, `conformsToProtocol:` porque os descritores ROCK respondem NO a `respondsToSelector:`), `main.swift` só com o `NSXPCListener.service()`.
- **Verificação**: imagens (CoreSimulator; SimulatorKit do `xcode-select -p`), classes e seletores (`SimServiceContext`, `SimDeviceSet devicesByUDID`, `SimDevice io`, `SimDeviceIOClient ioPorts`), protocolos (`SimDisplayIOSurfaceRenderable framebufferSurface`, `SimDisplayRenderable displaySize`) e o `SimScreen` com **3 argumentos de bloco** na codificação do register; sem `SimScreen` (ou assinatura diferente) usa os callbacks antigos. Faltou = erro com a lista, nada registrado.
- **Registro**: os três callbacks são blocos `^{}`; no callback de superfície/propriedades lê `framebufferSurface`; no de quadro, se ainda não mandou superfície, tenta ler (headless) e só então avisa. `detach` e a queda da conexão chamam `unregisterScreenCallbacksWithUUID:`.
- **Painel**: com o serviço no bundle, abre `ui.device` com `video: false` e mostra a `IOSurface` na camada `image`; a geometria usa pixels / `mainScreenScale` do `SimDeviceType` (pontos do daemon quando a escala não vem). Rodapé: `iosurface` ou `axe`. Fallback (por toda a vida do painel): serviço ausente, verificação falhou, 30 avisos sem superfície, ou o serviço caiu/invalidou = para o serviço e reabre `ui.device` pedindo vídeo.
- **Daemon**: `ui.device` aceita `video` (padrão true). `SimSession(video: false)` fica `streaming` depois do meta e só sobe o `axe stream-video` em `wantVideo()` (um viewer que pede vídeo).
- **Bundle**: `scripts/bundle-app.sh` compila `CollieSimScreen`, monta `Contents/XPCServices/CollieSimScreen.xpc` com `Resources/CollieSimScreen-Info.plist` (`XPC!`) e assina com as mesmas opções antes da assinatura do app.

Decisões (sem ninguém para perguntar):
- Sem timer para "o serviço não responde": a catraca do lint proíbe sleep novo. Serviço mudo numa tela parada deixa o painel em "Conectando" até o **Reconectar**.
- Redesenho por quadro: `setContentsChanged` se a camada responder, senão reatribui `contents` (não há API pública para "a IOSurface mudou").
- `unregisterCallbackWithUUID:` (caminho antigo) só se o protocolo declarar: não foi verificado no de-0.
- Hardened runtime sem `disable-library-validation`: CoreSimulator e SimulatorKit são assinados pela Apple, o que a validação aceita.

Para o teste de fumaça do Pastor: (1) o app abre o serviço e a tela aparece com `axe stream-video` ausente do `ps`; (2) a camada redesenha a cada quadro (se congelar, é o `setContentsChanged`); (3) carregar SimulatorKit com hardened runtime dentro do `.xpc`; (4) rotação: só relê a superfície no callback de propriedades, não verificado; (5) matar o `CollieSimScreen` volta para o `axe` com o rodapé em `axe`.
