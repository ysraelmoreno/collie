# de-0 Android: resultado (2026-12-05)

Spec: `docs/superpowers/specs/device-embed/de-0.md`, item 4. A decisão do dono já veio antes deste relatório: embutir o Android por gRPC (grpc-swift). Este texto registra o que as medições deram e os nomes verificados para a implementação.

## Resumo
- Nesta máquina e com esta carga, **o gRPC não foi mais rápido que o scrcpy** no tempo do toque até o quadro. As medianas dos dois caminhos ficaram na mesma faixa (rodada 2: 140 a 220 ms), e os mínimos ficaram entre 63 e 108 ms nos dois.
- O tempo é dominado pelo emulador sob carga (qemu de 150 a 275 % de CPU durante o arrasto), não pelo transporte. No gRPC, do quadro pronto no emulador (`timestampUs`) até chegar ao leitor, a mediana foi de 87 a 154 ms e o p95 de 236 a 323 ms (rodada 3, só no gRPC).
- O gRPC ganha em outros pontos: o aparelho não codifica vídeo, nada é enviado ao aparelho (sem push do jar), não precisa de `adb forward`, e o Android Studio já usa esse mesmo caminho. Ele perde em autenticação (token ou JWT), no prazo de ociosidade e em volume de dados (RGB cru).
- A carga da máquina foi o fator dominante: 160 a 230 na rodada 1 e ~40 na rodada 2, num M1 de 8 núcleos com swap de 16,8 de 17,4 GB. O "toque lento" do dono provavelmente vem em boa parte daí.

## Como foi medido
- `measure.py` (Python, venv fora do repositório com grpcio 1.86.0, grpcio-tools, numpy 2.5.5, PyAV 19.0.2 / libavcodec 63.1.102, Pillow). Tudo fica em memória: nenhum quadro vai para o disco. O `--mmap` usa um único buffer de um quadro, num arquivo temporário apagado no fim.
- Alvo dos toques: app de teste próprio, `tapapp/` (`dev.collie.de0tap`), construído sem Gradle com `tapapp/build.sh`. A tela fica branca sem dedo, preta enquanto há dedo, e cinza proporcional ao x durante o arrasto. Foi instalado só para medir e desinstalado no fim.
- Por que não Ajustes com o "mostrar toques": no Android 17, o ponto do "mostrar toques" **não aparece no espelho do scrcpy**, só no framebuffer do emulador (gRPC). Comparar os dois caminhos com ele seria injusto. Foi preciso um app que mude de cor por conta própria.
- Latência = do envio do toque (down) até o primeiro quadro recebido em que a região do toque fica preta. Antes de cada toque, o medidor espera ver a tela branca, para que nenhum quadro atrasado conte como resposta. N = 20 por caminho e por rodada, ponto (720, 1520) numa tela de 1440x3040.
- "fps" = quadros recebidos por segundo durante 3 s de arrasto ao vivo (movimentos a 60 Hz, app mudando de cor a cada movimento).
- CPU e memória do leitor = `getrusage` do processo Python (CPU média na rodada inteira, RSS máximo). "qemu" = `ps %cpu` do emulador durante o arrasto.
- **Caminho de hoje, sem passar pelo painel:** foi medido o equivalente por linha de comando. É o mesmo `scrcpy-server` 5.0.1 (`vendor/scrcpy-server`), com os mesmos argumentos de `Scrcpy.serverArgs` (H.264, `max_size=1280`, 60 fps, 4 Mb/s) e as mesmas mensagens de toque de `Scrcpy.touch`, inclusive `pointerId -1` (mouse), como o painel manda. O vídeo é decodificado pacote a pacote, sem parser, com o config juntado ao pacote seguinte (como o `AVSampleBufferDisplayLayer` recebe). Ficam de fora o salto app → daemon → socket do Collie e a decodificação por hardware. O painel não foi medido diretamente porque exigiria dirigir a interface do app do dono.
- Tentativa descartada: o `ffmpeg` por pipe segura um quadro (o parser H.264 espera o próximo pacote) e, com a tela parada, não entrega nada.

## Números
Arquivo bruto: `results.jsonl`. Latência em ms, do toque até o quadro.

### Rodada 1: carga 149 a 227 (uptime, carga de 1 min antes e depois de cada caminho)
| caminho | mediana | p95 | mín | fps arrasto | CPU leitor | RSS leitor | qemu no arrasto | MB recebidos |
|---|---|---|---|---|---|---|---|---|
| hoje: scrcpy, pointer mouse (-1) | 717.7 | 1681.2 | 92.5 | 3.3 | 4.8 % (+0.3 % filhos) | 52 MB | 202 % | 0.5 |
| hoje: scrcpy, pointer dedo (-2) | 287.6 | 1200.5 | 89.1 | 10.3 | 5.1 % | 52 MB | 203 % | 0.6 |
| gRPC RGB888 360 px | 385.7 | 721.7 | 63.0 | 4.5 | 1.7 % | 87 MB | 200 % | 132 |
| gRPC RGB888 360 px + MMAP | 282.5 | 620.2 | 93.3 | 9.3 | 1.7 % | 60 MB | 196 % | 0 (mmap) |
| gRPC RGB888 720 px | 450.4 | 646.6 | 117.6 | 6.7 | 4.9 % | 115 MB | 228 % | 708 |
| gRPC PNG 360 px | 352.5 | 493.3 | 89.2 | 6.4 | 3.3 % | 57 MB | 215 % | 1.4 |

### Rodada 2: carga 38,6 a 44,4
| caminho | mediana | p95 | mín | fps arrasto | CPU leitor | RSS leitor | qemu no arrasto | MB recebidos |
|---|---|---|---|---|---|---|---|---|
| hoje: scrcpy, pointer mouse (-1) | 165.2 | 265.7 | 78.7 | 8.2 | 5.4 % (+0.8 % filhos) | 52 MB | 188 % | 0.6 |
| hoje: scrcpy, pointer dedo (-2) | 182.2 | 656.6 | 107.6 | 8.1 | 5.4 % | 54 MB | 263 % | 0.6 |
| gRPC RGB888 360 px | 211.8 | 316.1 | 93.0 | 9.6 | 2.6 % | 73 MB | 209 % | 201 |
| gRPC RGB888 360 px + MMAP | 219.1 | 341.9 | 81.1 | 4.0 | 1.9 % | 58 MB | 154 % | 0 (mmap) |
| gRPC RGB888 720 px | 207.2 | 585.8 | 75.0 | 12.9 | 6.6 % | 161 MB | 276 % | 883 |
| gRPC PNG 360 px | 140.2 | 273.0 | 62.8 | 10.1 | 4.2 % | 74 MB | 265 % | 1.8 |

Nota: houve uma rodada 3 (round 3 no `results.jsonl`), antes do pedido de fechar. A carga subiu de 17 a 92 durante ela, e as medianas ficaram de 345 a 577 ms em todos os caminhos. Dela fica só o tempo de trânsito do gRPC citado no resumo. Não serve para comparar caminhos.

### Leitura
- Nenhum caminho venceu de forma consistente. A ordem muda entre as rodadas, e a diferença entre caminhos é menor que a diferença entre rodadas (carga).
- Mouse (-1) contra dedo (-2) no scrcpy: sem diferença sistemática (rodada 1 a favor do dedo, rodada 2 a favor do mouse).
- O fps no arrasto fica entre 3 e 13 em todos os caminhos: com essa carga, o emulador não renderiza a 60.
- O RGB cru custa banda: 720 px chegaram a 883 MB em ~35 s (~25 MB/s). Com 360 px ou MMAP, a memória do leitor fica entre 58 e 73 MB.
- O CPU do leitor é baixo em todos (2 a 7 %). O custo está no emulador, que no scrcpy também codifica H.264 dentro do aparelho emulado. Pelo `ps`, a diferença de qemu entre os caminhos não ficou clara sob essa carga.

## Versões e máquina
- MacBookPro17,1 (Apple M1, 16 GB), macOS 15.6.1 (24G90).
- Android Emulator 36.5.10.0 (build 15081367). AVD "Pixel 4 XL" com `sdk_gphone64_arm64`, Android 17 (API 37), `CP21.260330.012`, tela 1440x3040.
- Emulador aberto pelo **Android Studio 2026.1** (processo pai `studio`): `-qt-hide-window -grpc-use-token -idle-grpc-timeout 300`. O Android Studio mantém a própria conexão gRPC aberta (`lsof` na porta 8554).
- adb 1.0.41, scrcpy-server 5.0.1.
- Carga por rodada: veja as tabelas. Swap de 16,8 de 17,4 GB em uso durante as medições. Antes delas, o emulador mostrava "System UI isn't responding" e "Pixel Launcher isn't responding". Toquei em "Wait" nos dois, sem fechar nada.

## Nomes verificados (*a verificar* na spec)
| nome na spec | encontrado | fonte |
|---|---|---|
| `-grpc <porta>` | existe: `-grpc <port>` "TCP ports used for the gRPC bridge". Também `-grpc-use-token`, `-grpc-use-jwt` (o padrão: "default, disable with -grpc flag"), `-grpc-allowlist <file>`, `-grpc-tls-key/-cer/-ca`, `-idle-grpc-timeout <s>` ("Terminate the emulator if there is no gRPC activity") | `emulator -help` (36.5.10.0) |
| arquivo de descoberta (porta e token) | `~/Library/Caches/TemporaryItems/avd/running/pid_<pid>.ini`. **Não** existe `~/Library/Android/avd/running/`. Chaves: `grpc.port` (8554), `grpc.token`, `grpc.jwks` (pasta de JWKs), `grpc.jwk_active`, `grpc.allowlist`, `port.serial` (5554, casa com `emulator-5554`), `port.adb`, `avd.id`, `avd.name`, `cmdline`, `emulator.version` | arquivo lido no Mac |
| cabeçalho do token | metadado gRPC `authorization: Bearer <grpc.token>`. Funcionou com `-grpc-use-token`. Com o padrão (JWT), o cliente precisa assinar um JWT com a chave da pasta `grpc.jwks`, e isso **não foi testado** | `measure.py` (`GrpcPath`) |
| `emulator_controller.proto` | `~/Library/Android/sdk/emulator/lib/emulator_controller.proto`, `package android.emulation.control`, serviço `EmulatorController`. Na mesma pasta: `ui_controller_service.proto`, `snapshot_service.proto`, `adb_service.proto`, `emulator_stats.proto` | SDK |
| `streamScreenshot` | existe: `rpc streamScreenshot(ImageFormat) returns (stream Image)` (proto :323). Também `getScreenshot(ImageFormat) returns (Image)` (:300). Só manda quadro quando a tela muda: o primeiro quadro pode vir vazio (0x0) | proto |
| formato cru | `ImageFormat.ImgFormat`: `PNG = 0`, `RGBA8888 = 1`, `RGB888 = 2`. `ImageFormat.width/height` escalam a imagem mantendo a proporção. `Image.seq` e `Image.timestampUs` (µs Unix, "before the frame is copied and transformed") | proto :1335–1415 |
| transporte mmap | `ImageFormat.transport` = `ImageTransport{channel: MMAP (=1), handle}`. O handle é "a shm region, or a mmap", com mmap como `file:///…`. Com MMAP, `Image.image` vem vazio e cada mensagem só avisa que há quadro novo. **Funcionou aqui** com `file://` e um buffer de w×h×3. O proto avisa: "the mmap can result in tearing" | proto :1302–1318; medido |
| `sendTouch` | existe: `rpc sendTouch(TouchEvent) returns (Empty)` (:180). `TouchEvent{repeated Touch touches; int32 display}`. `Touch{x, y, identifier, pressure (0 = soltou), touch_major, touch_minor, expiration, orientation}`, em pixels do aparelho | proto :925–1012 |
| `sendKey` | existe: `rpc sendKey(KeyboardEvent) returns (Empty)` (:172). Também `sendMouse(MouseEvent)` (:188) e `injectWheel(stream WheelEvent)` (:196) | proto |
| (extra) entrada por stream aberto | `rpc streamInputEvent(stream InputEvent) returns (Empty)` (:219): um stream do cliente para toque, tecla e mouse. **É o que o Android Studio usa** | proto; classes do AS |
| painel "Running Devices" do AS | usa `streamScreenshot` com `RGB888` e `streamInputEvent`/`sendMouseEvent`. Não achei MMAP nas classes de `com/android/tools/idea/streaming/emulator/` | `plugins/android/lib/android.jar` do AS 2026.1 (strings das classes) |
| versão mínima com gRPC | gRPC desligado por padrão, ligado com porta na linha de comando, desde o **emulador 29.0.3 (abril de 2019)**. Não achei a versão exata em que o `streamScreenshot` com MMAP apareceu | [blog emulator 29.0.3 canary](https://androidstudio.googleblog.com/2019/04/emulator-2903-canary.html), [docs android-grpc no AOSP](https://android.googlesource.com/platform/external/qemu/+/72862398a2b2055d8ac902a092648d89bf2c08a4/android/android-grpc/docs/) |

## Riscos
1. **Autenticação varia conforme quem abriu o emulador.** O Android Studio abre com `-grpc-use-token` (Bearer do `.ini`). Pela linha de comando, o padrão é **JWT** (assinar com a chave de `grpc.jwks`, respeitando `grpc.allowlist` = `emulator/lib/emulator_access.json`). Com `-grpc <porta>`, o gRPC fica sem autenticação. O cliente precisa tratar os três casos ou abrir o emulador ele mesmo.
2. **`-idle-grpc-timeout 300`:** o emulador aberto pelo AS **se encerra** depois de 300 s sem atividade gRPC. Se o dono fechar o AS e o Collie não mantiver uma chamada viva, o emulador some. Um stream aberto do Collie conta como atividade.
3. **Emulador sem gRPC** (aberto à mão sem `-grpc`, ou versão < 29.0.3): não há arquivo `grpc.port` e é preciso cair no scrcpy. Detecção: chave `grpc.port` ausente no `.ini` do `port.serial`.
4. **MMAP no Apple Silicon:** as release notes do emulador citam um caso de "streamScreenshot with ImageTransport MMAP crashes emulator engine / silently never writes frames on Apple Silicon" ([release notes](https://developer.android.com/studio/releases/emulator?hl=en)). No 36.5.10 deste M1 funcionou. Sugestão: começar com RGB888 pela própria mensagem e deixar o MMAP como otimização, com retorno automático para a mensagem se nenhum quadro chegar.
5. **Banda do RGB cru:** é preciso pedir a largura do painel (360 a 720 px), não a tela inteira (1440x3040, ~13 MB por quadro). Com 720 px, foram ~25 MB/s durante o arrasto.
6. **Dois clientes de tela ao mesmo tempo:** o AS já mantém o próprio stream. O emulador serve os dois, mas isso dobra a cópia e a conversão no emulador.
7. **Fluxo do agente (`device.ui`, `device.tap`, gravação de fluxos):** no Android, ele hoje usa adb/uiautomator e o canal do scrcpy, e não muda com isso. O gRPC dá `sendTouch`/`sendKey` como alternativa para o toque, mas a árvore de UI continua no adb. **Celular físico continua no scrcpy**: o gRPC só existe no emulador.
8. **Observado no spike:** num dos fechamentos, matar o `adb shell` local **não** encerrou o `app_process` do scrcpy no aparelho, e ele e o `adb forward` ficaram vivos até eu matá-los. O `DeviceSession` encerra do mesmo jeito (`LongProcess` terminate + `forward --remove`). Vale conferir se o servidor do Collie também pode ficar órfão no aparelho.
9. **Ponto do "mostrar toques" fora do espelho do scrcpy (Android 17):** não é risco do produto, mas um teste automático que dependa dele só funciona pelo gRPC.

## Recomendação e o que a mudaria
- **Android emulador → gRPC: vai**, já decidido pelo dono. Mas a razão não é "toque mais rápido": nestas medições não houve ganho de latência. O que justifica é a simplicidade (sem codificar no aparelho, sem jar, sem forward, o mesmo caminho do AS) e o arrasto ao vivo pelo mesmo canal. Expectativa honesta para o dono: com a máquina carregada, o toque continua lento, porque o gargalo é o emulador sem CPU.
- **Celular físico:** continua no scrcpy.
- O que mudaria a recomendação:
  - Medir de novo com a máquina ociosa (carga < 5, swap baixo). Se aparecer ganho de ≥ 30 % na mediana para o gRPC, ele vira também argumento de velocidade. Se o scrcpy ganhar, o gRPC fica só pela simplicidade.
  - Se o JWT der trabalho no grpc-swift: abrir o emulador pelo Collie com `-grpc-use-token`, ou ficar só com o token do AS.
  - Se o MMAP falhar em outra versão do emulador: fica só a mensagem RGB888 na largura do painel.
- Fatias sugeridas:
  - **de-3a:** cliente grpc-swift. Descoberta pelo `.ini` (`port.serial` → `grpc.port`, `grpc.token`), Bearer, `streamScreenshot` RGB888 na largura do painel, desenho num `CALayer`/`IOSurface`.
  - **de-3b:** toque e tecla por `streamInputEvent`, com o stream aberto (como o AS). Arrasto ao vivo.
  - **de-3c:** JWT (`grpc.jwks`) para emulador aberto sem o AS. Manter atividade por causa do `idle-grpc-timeout`.
  - **de-3d:** MMAP opcional, com retorno automático.
  - **de-4:** escolha automática: emulador com `grpc.port` → gRPC; senão → scrcpy (inclui o físico).

## Arquivos
- `measure.py`: medidor (`grpc [--fmt rgb|png] [--mmap] [--width N]` ou `scrcpy [--finger]`). Imprime uma linha JSON.
- `run.sh`: uma rodada com os 6 caminhos, N=20 cada, anexada a `results.jsonl`. Para se o disco livre ficar abaixo de 5 GB.
- `tapapp/`: app de teste (`AndroidManifest.xml`, `Tap.java`, `build.sh`, que compila fora do repositório).
- `results.jsonl`: números brutos das rodadas 1 a 3 (com `lat_ms` de cada toque).

## Limpeza feita
`dev.collie.de0tap` desinstalado. Aparelho de volta à tela inicial (Pixel Launcher). `show_touches` de volta ao valor original (não definido). Jar `de0-scrcpy-server.jar` removido do aparelho. Servidor scrcpy órfão (meu) encerrado. `adb forward --list` vazio. Nenhum processo meu no Mac (`pgrep` vazio). Temporários apagados. Nada mudou em `Sources/` nem em `Tests/`.
