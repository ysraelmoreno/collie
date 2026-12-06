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
(preencher)
