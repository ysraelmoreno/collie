# de-5 (spike): tela do emulador Android pela superficie da GPU, sem copia para a CPU

Leia `README.md` desta pasta e `spikes/device-embed/android/RESULTADO.md`. O painel Android em gRPC (de-3) funciona, mas o dono sente lag grande: o emulador copia o quadro da GPU para a CPU (PNG/RGB) a cada pedido, e o `qemu` fica em 150-275 % de CPU. No iOS o ganho veio de ler a IOSurface que o simulador ja mantem. Aqui a pergunta e se o emulador Android tem uma superficie equivalente que um codigo nosso, dentro do processo do emulador, consiga entregar ao app.

Fato verificado: `qemu-system-aarch64` (36.5.10.0) e assinado com hardened runtime e os entitlements `allow-dyld-environment-variables`, `disable-library-validation` e `get-task-allow`: `DYLD_INSERT_LIBRARIES` e aceito. O desenho passa por `lib64/libgfxstream_backend.dylib` e ANGLE (`lib64/gles_angle/libGLESv2.dylib`, OpenGL ES sobre Metal).

## Pergunta (so isto)
Dentro do emulador, existe um ponto onde o quadro final do display e uma textura/`IOSurface` legivel, e da para passa-la a outro processo sem copiar pixels pela CPU? Se sim, quanto custa (CPU do `qemu`, latencia do toque ate o quadro) contra o gRPC PNG de hoje?

## O que fazer
1. **Reconhecimento** (somente leitura, sem injetar): `otool -L`, `nm -gU`/`strings` em `libgfxstream_backend.dylib` e nas libs ANGLE; procurar simbolos de apresentacao do display (color buffer, `post`, `FrameBuffer`, `IOSurface`, `CVPixelBuffer`, `MTLTexture`, `eglCreatePbufferFromClientBuffer`, `EGL_ANGLE_iosurface_client_buffer`). Registre o que achou, com nomes exatos, em `spikes/device-embed/android-shim/RESULTADO.md`. O codigo-fonte aberto (AOSP `external/qemu`, `gfxstream`) ajuda a entender nomes; **o que vale e o binario instalado**.
2. **Shim minimo** (`spikes/device-embed/android-shim/`): uma dylib que, via `DYLD_INSERT_LIBRARIES`, interpõe (`DYLD_INTERPOSE` ou `dlsym` + trampolim) a chamada de apresentacao/`eglSwapBuffers` do emulador e registra em arquivo: ha `IOSurface` por baixo (`IOSurfaceGetID`, tamanho, formato), com que frequencia, em qual thread. Nao altera o desenho.
3. **Emulador de teste proprio**: um AVD **novo** (copia ou o mesmo AVD num `-read-only`/`-no-snapshot-save`), aberto pelo spike com a variavel, com `-qt-hide-window` e `-grpc-use-token` como o do dono. **Nao feche, nao reinicie e nao toque no emulador do dono (`emulator-5554`, Android Studio, porta 8554)**: se so existir ele, pare e relate.
4. **So se o passo 2 achar uma IOSurface**: prova de entrega. O shim entrega a superficie a um processo leitor (porta Mach/XPC; a IOSurface e transferivel) que a le e mostra o primeiro quadro (screenshot em arquivo). Meca, com N=20 e a mesma carga para os dois caminhos, o `qemu` CPU e a latencia do toque (app `tapapp/` ja existe em `spikes/device-embed/android/tapapp/`) pelo shim e pelo gRPC PNG 360 px; reuse `measure.py` e `results.jsonl` quando servir.
5. **Parar cedo** se: nao houver IOSurface no quadro final; o emulador cair com a dylib; ou o simbolo de apresentacao for inalcancavel (inlined, sem simbolo). Relate o que viu e pare; um "nao existe caminho" e um resultado valido.

## Regras
- Nenhum arquivo rastreado muda (so `spikes/device-embed/android-shim/**`, nao commite). Nao altere `Sources/`, `Package.swift` nem scripts.
- Nenhum teste de `swift test` e nenhuma suite completa. Sem relogio nem porta fixa novos em testes (nao ha testes neste spike).
- Nao instale nada global, nem altere o SDK do dono: copie o que precisar para dentro do diretorio do spike. O disco ja ficou cheio uma vez (ENOSPC): confira `df` antes e nao guarde quadros em disco alem do primeiro screenshot.
- O emulador usa memoria demais: nao abra mais de um por vez, feche o do spike ao terminar.
- Nao use bash com comandos de mais de 4 KB nem `cd` dinamico: escreva scripts em arquivo.

## Criterios de aceite (do spike)
- `spikes/device-embed/android-shim/RESULTADO.md` com: o que o reconhecimento achou (nomes exatos), o veredito (ha IOSurface legivel: sim/nao/parcial), as medicoes se houve, o risco por versao do emulador (36.5.10.0) e a recomendacao (seguir para uma fatia de produto, ou desistir e por que).
- O emulador do dono continua ligado e intacto.

## Resultado
(preencher)
