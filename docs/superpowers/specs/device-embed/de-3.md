# de-3: Android emulador por gRPC (tela e toque), scrcpy para aparelho fisico

Leia `README.md` desta pasta e `spikes/device-embed/android/` (`measure.py`, `results.jsonl`, `RESULTADO.md` quando existir). Hoje o painel Android usa o scrcpy (`DeviceSession`, H.264 decodificado no app). O emulador oficial tem gRPC desde a 29.0.3 e o Android Studio mostra a tela por ele.

Decisao do dono: **grpc-swift oficial**. Adicione ao `Package.swift` so o necessario (grpc-swift 2, o transporte HTTP/2 por NIO e grpc-swift-protobuf + swift-protobuf; confira nomes e versoes nos repositorios e fixe com `exact:` como as outras dependencias). A dependencia entra so no alvo do daemon (`CollieDaemonKit` ou um alvo novo usado por ele), nunca no app.

## O que construir
1. **Proto e codigo gerado commitados**: so o `emulator_controller.proto` (do SDK, `emulator/lib/`) e o que ele importa, em `Sources/<alvo>/Proto/`; o `.pb.swift`/`.grpc.swift` gerado fica commitado, com `scripts/gen-emulator-grpc.sh` para regerar. Nada de protoc no build nem na CI.
2. **Descoberta** (pura, testavel): para o serial `emulator-<porta>`, acha o arquivo de descoberta do emulador em execucao (`~/Library/Caches/TemporaryItems/avd/running/pid_<pid>.ini` nesta maquina; confira se ha outros lugares, ex. `$TMPDIR`) cuja porta de console bate, e le `grpc.port` e `grpc.token`. Sem arquivo, sem `grpc.port` ou processo morto = sem gRPC (fallback). Chaves vistas no de-0: `port.serial`, `grpc.port`, `grpc.token`, `grpc.jwks`. Com `grpc.token` (emulador aberto pelo Android Studio, `-grpc-use-token`), o token vai no cabecalho `authorization: Bearer <token>`. **Sem `grpc.token`** (emulador aberto pela linha de comando: o padrao e JWT, via `grpc.jwks`, nao testado no de-0) = **scrcpy** nesta fatia, com o motivo no status; JWT fica para uma fatia propria se o dono pedir.
   - Riscos do de-0 a respeitar: `-idle-grpc-timeout 300` (o Android Studio usa) desliga o emulador apos 300 s sem gRPC; nao dependa de manter o emulador vivo. O MMAP tem bug citado no Apple Silicon: esta fatia usa a imagem inline (PNG), sem MMAP.
3. **`EmulatorSession`** (mesmo papel do `DeviceSession`, mesmo `ViewerSession`): `streamScreenshot` com `ImageFormat` PNG na largura do painel (no de-0 o PNG de 360 px foi o mais rapido: 140 ms de mediana) e `streamInputEvent` aberto para toque (down/move/up), tecla e texto. As entradas do painel (`in`, mensagens de controle do scrcpy que o painel ja gera) sao traduzidas para `InputEvent`; o app nao muda o que manda.
4. **Frame novo `image(Data)`** em `StreamFrame` (`Sources/CollieCore/StreamFrames.swift`): uma imagem inteira (PNG ou JPEG) que o app decodifica pelo ImageIO, no mesmo caminho de camada de imagem que hoje mostra o JPEG do iOS. `jpeg` continua aceito.
5. **Escolha**: o `DeviceService.attach` usa o `EmulatorSession` quando o serial e de emulador e a descoberta acha gRPC; senao, o `DeviceSession` (scrcpy) de hoje. gRPC que falha na partida ou cai = volta ao scrcpy, com o caminho ativo no status do painel (`transport: "grpc"|"scrcpy"`).

## Criterios de aceite
- Suite `EmulatorGrpcTests` (>= 10), com servidor gRPC **fake em processo** (transporte em memoria do grpc-swift, sem porta fixa) ou cliente fake: descoberta (achou, sem arquivo, porta errada, processo morto, sem token); traducao de toque/tecla/texto do scrcpy para `InputEvent`; frames PNG viram `image`; token no cabecalho; falha na partida e queda no meio caem para scrcpy; emulador sem gRPC e aparelho fisico ficam no scrcpy.
- Codigo gerado commitado e o script de geracao existe; o build nao chama protoc.
- `scripts/ci/lint.sh` e `scripts/ci/check-architecture.sh` passam.

## Resultado
(preencher)
