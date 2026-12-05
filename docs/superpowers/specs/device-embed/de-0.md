# de-0: protótipo da tela embutida (iOS e Android), sem transmissão de vídeo

Decisão do dono (2026-12-05): o toque do dono no painel de aparelho demora para registrar e agir. Pergunta do dono: "é realmente necessário fazer transmissão de vídeo para ver os emuladores?". Para simulador e emulador **na mesma máquina**, não deveria ser: o Xcode e o Android Studio embutem a tela. Esta fatia é um **protótipo que mede**, antes de qualquer fatia de produto. Confira cada nome no código e nas APIs antes de usar; os nomes abaixo marcados *(a verificar)* vêm de memória e podem estar errados.

## Como é hoje (lido no código em 2026-12-05)
- **iOS** (`Sources/CollieDaemonKit/Devices/SimSession.swift`): a tela é `axe stream-video` (MJPEG no stdout) repartido em JPEGs para o painel. Cada entrada do painel (`SimInput`) vira **um processo `axe` novo**, em fila, com prazo de 10 s (`input(_:from:)`, ~:131). O painel (`Sources/ColliePlugins/DevicePanel.swift`, `mouse(_:at:)`) só manda o toque quando o dedo sobe, e um arrasto vira um único swipe ao soltar. Medido: `axe describe-ui` levou 2,4–3,2 s por chamada, e um `axe key 225` ficou travado mais de 2 min (máquina com carga ~26; não repetido). O `axe stream-video` já cresceu a 27 GB e derrubou o Mac (memória ea7620b6); hoje o `SimSession` mata o stream acima de 512 MB.
- **Android** (`DeviceSession`, scrcpy): a tela é H.264 do scrcpy, codificado no aparelho e decodificado no app (`AVSampleBufferDisplayLayer`, já com `DisplayImmediately`). O toque vai direto pelo canal de controle do scrcpy. A demora aqui tende a vir do vídeo de volta, não do toque.

## O que construir (protótipo, fora do produto)
Tudo em `spikes/device-embed/` (pacote Swift próprio ou executáveis soltos). **Nenhum arquivo de `Sources/` nem de `Tests/` muda.** Nada disso entra no bundle.

1. **Medidor comum** (`spikes/device-embed/measure`): mede o **tempo do toque até o primeiro quadro diferente** na tela recebida (comparação de pixels numa região), com N >= 20 toques por caminho, e imprime mediana e p95. Os toques vão num ponto inofensivo combinado antes (uma tela de teste própria, por exemplo um app de exemplo com um botão que muda de cor, ou Ajustes). Sem tocar em app do dono.
2. **iOS, tela embutida:** mostrar a tela do simulador ligado direto da superfície que o próprio simulador desenha (IOSurface), sem codificar vídeo. Caminho provável: os frameworks privados `CoreSimulator` e `SimulatorKit` *(a verificar)*: o `SimDevice` do UDID, o cliente de IO da tela e o callback de nova superfície *(a verificar: nomes como `SimDeviceIOClient`, `ioPorts`, `IOSurface` do display principal)*. Referência de código aberto: o FBSimulatorControl do idb (`FBFramebuffer`, `FBSimulatorHID`), que o próprio `axe` usa por baixo *(a verificar)*.
3. **iOS, toque direto:** um cliente de toque (HID) que **fica aberto** e manda toque e arrasto sem abrir processo por evento *(a verificar: `SimDeviceLegacyHIDClient` / mensagens Indigo, como no `FBSimulatorHID`)*. Medir também o arrasto ao vivo (eventos de movimento, não um swipe no fim).
4. **Android, tela embutida:** o emulador oficial com gRPC ligado (`-grpc <porta>` *(a verificar)*), lendo a tela pelo `streamScreenshot` do `emulator_controller.proto` *(a verificar)* em formato cru, de preferência por memória compartilhada se a versão do emulador oferecer *(a verificar: transporte mmap)*; toque e tecla por `sendTouch`/`sendKey` *(a verificar)*. É o caminho do painel "Running Devices" do Android Studio. Celular físico continua no scrcpy.
5. **Comparação:** o medidor roda contra o caminho de hoje (painel do Collie com `axe`/scrcpy) e contra o protótipo, na mesma máquina, com a carga anotada (`uptime`).

## Critérios de aceite
- `spikes/device-embed/RESULTADO.md` com, por plataforma: mediana e p95 do toque até o quadro, hoje e no protótipo; quadros por segundo; CPU e memória do processo que lê a tela; versão do Xcode/simulador e do emulador; carga da máquina.
- Para cada nome marcado *(a verificar)*: o nome real encontrado (classe, método, flag, mensagem do proto) ou "não existe", com a fonte (header gerado, `class-dump`, proto, código do idb).
- Riscos registrados: API privada da Apple (o que quebra numa versão nova do Xcode e como detectar), versão mínima do emulador Android com gRPC, permissões e assinatura (o app e o daemon conseguem carregar `SimulatorKit`?), o que acontece com o fluxo do agente (`device.ui`, `device.tap`, gravação de fluxos), que hoje usa o mesmo `axe`/helper.
- Recomendação **vai / não vai** por plataforma, e, se vai, a lista de fatias de produto (por exemplo: de-1 iOS tela, de-2 iOS toque, de-3 Android gRPC, de-4 escolha automática entre embutido e scrcpy).
- Nenhum arquivo de `Sources/` ou `Tests/` mudou; `scripts/ci/lint.sh` e `scripts/ci/check-architecture.sh` passam.

## Como rodar
Não é tarefa de laço: precisa de simulador e emulador ligados e de frameworks fora do sandbox do agente. Roda num terminal comum do cercado, com o dono por perto para ligar os aparelhos. O Pastor revisa o `RESULTADO.md` antes de propor fatias.

## Resultado
(preencher)
