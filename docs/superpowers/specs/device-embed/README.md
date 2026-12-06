# device-embed: tela e toque embutidos (iOS e Android), sem transmissao de video

Decisao do dono (2026-12-05), depois do de-0 (`spikes/device-embed/ios/RESULTADO.md`, `spikes/device-embed/android/`): embutir **as duas plataformas agora**. Android por gRPC do emulador com **grpc-swift oficial** (dependencia nova aprovada pelo dono).

Medido no de-0 (toque ate o quadro, mediana): iOS hoje 6,6 s -> prototipo 0,18 s (o gargalo e o `axe tap` por processo); Android hoje (scrcpy) 0,17-0,72 s conforme a carga -> gRPC 0,14-0,45 s.

| fatia | o que | depende |
|---|---|---|
| de-1 | iOS toque: helper `collie-simhid` com cliente HID aberto; toque, arrasto ao vivo, teclas e botoes; fallback `axe` | - |
| de-2 | iOS tela: servico XPC do app entrega a IOSurface do simulador ao painel; fallback `axe stream-video` | de-1 (formato do toque ao vivo no painel) |
| de-3 | Android emulador: gRPC (`streamScreenshot` + `streamInputEvent`) no daemon; scrcpy fica para aparelho fisico e fallback | - |
| de-4 | escolha do caminho por painel, rotulo no rodape, `device.tap`/`device.swipe` do agente pelo caminho embutido | de-1, de-2, de-3 |

Regras comuns: confira cada nome no codigo e nas APIs antes de usar (os nomes verificados estao nos resultados do de-0). Testes so por `swift test --filter`, sem a suite inteira, sem `SandboxGrantTests`/`SandboxProfileTests`, sem relogio real, sleep ou porta fixa novos. O laco roda sem simulador/emulador nem frameworks privados: **toda logica testavel fica atras de um protocolo com fake**; o Pastor faz o teste de fumaca no aparelho real depois de cada fatia. Check: `scripts/check-device-embed.sh de-N` (nao o altere).
