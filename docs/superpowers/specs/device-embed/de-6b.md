# de-6b: painel Android usa o servico (IOSurface), com fallback em cadeia e bundle

Leia `README.md` desta pasta, `de-6a.md` e o `## Resultado` dele (o servico, o contrato XPC e o `EmuScreenTests` ja existem: use-os), e o `## Resultado` do `de-2.md` (`DevicePanel.startEmbedded`, o prazo de 5 s, o fallback, o rodape).

## O que construir
1. **`DevicePanel` (Android emulador)**: com o `CollieEmuScreen.xpc` no bundle e o serial de emulador (`emulator-<porta>`), o painel conecta ao servico (`attach(serial, widthPx)`), poe a `IOSurface` em `CALayer.contents` (a camada `image` que ja recebe o PNG do gRPC pelo daemon) e redesenha a cada aviso de quadro (mesma tecnica do iOS no de-2). A geometria do toque usa o tamanho do aparelho em pixels vindo do servico. As mensagens de controle do scrcpy que o painel ja gera (`in`) vao ao servico (`input`), **nao** ao daemon, enquanto o embutido estiver ativo. Redimensionar o painel muda `widthPx`: reabra o `attach` (no maximo um por mudanca assentada, sem timer real novo nos testes).
2. **Fallback em cadeia**, por toda a vida do painel, sempre com o caminho ativo no rodape: embutido -> gRPC pelo daemon (hoje) -> scrcpy (hoje). Cai para o gRPC do daemon quando: servico ausente, `attach` respondeu com motivo (sem token, sem arquivo...), sem superficie em 5 s (o mesmo prazo e agendador injetavel do de-2, por geracao de conexao), 30 avisos sem superficie, o servico caiu ou invalidou. Com o embutido ativo o painel **nao** abre `ui.device` para video/imagem (o daemon nao sobe `EmulatorSession` nem `DeviceSession`); ao cair, abre `ui.device` como hoje.
3. **Rodape** (`DeviceFooter`/`DevicePath`): novo rotulo `embutido` para o Android quando o caminho e a IOSurface (verde), alem de `gRPC` e `scrcpy`; `docs/feature-map.md` e o tour citam o rotulo (as guardas do lint exigem; confira os nomes no codigo).
4. **Bundle**: `scripts/bundle-app.sh` compila `CollieEmuScreen`, monta `Contents/XPCServices/CollieEmuScreen.xpc` com `Resources/CollieEmuScreen-Info.plist` (`XPC!`) e assina com as mesmas opcoes antes da assinatura do app (copie as linhas do `CollieSimScreen`). Um teste por `#filePath` confere a linha de copia e a assinatura, como o do de-2.
5. **CHANGELOG** `## [Unreleased]`: Changed (painel Android: tela e toque direto do emulador por IOSurface, sem passar pelo daemon).

## Criterios de aceite
- Suite `EmuPanelTests` (>= 10), com servico fake: o painel escolhe o embutido quando o servico entrega superficie; cai para o gRPC do daemon por cada uma das causas acima (um teste por causa, scheduler a mao, sem relogio real); com o embutido ativo `ui.device` nao e aberto; `in` do scrcpy vai ao servico e nao ao daemon; o rodape mostra o rotulo de cada caminho; geometria do toque no tamanho do aparelho; reabre o `attach` ao mudar a largura assentada; `attach` com motivo mostra o motivo no rodape.
- Ajuste as guardas que liam o caminho antigo sem enfraquecer o que provavam; liste-as no `## Resultado`.
- `scripts/check-device-embed.sh de-6b` passa; `scripts/ci/lint.sh` e `scripts/ci/check-architecture.sh` passam.

## Para o teste de fumaça do Pastor (nao faca no laco)
(1) com o painel aberto, `ps` nao mostra gRPC no daemon para a tela; (2) a camada redesenha a cada quadro (se congelar, e o `setContentsChanged`); (3) matar o `CollieEmuScreen` volta para o gRPC do daemon com o rodapé em `gRPC`; (4) emulador sem token (aberto pela linha de comando) cai no gRPC/scrcpy com o motivo.

## Resultado
Tentativa 1 (2026-12-06, laço autônomo). `scripts/check-device-embed.sh de-6b` passa (`EmuPanelTests` 15 + `EmuScreenTests` + `SimScreenTests`); `lint.sh` e `check-architecture.sh` passam; `DevicePanelTests`, `iosPanel*` e `DeviceTransportTests` (painel e daemon) verdes. Memórias usadas: ff1e2758 (cadeia embutido → gRPC → scrcpy, rótulo no rodapé), 96df74ae (desenho do painel iOS do de-2 copiado: serviço por `NSXPCConnection`, fallback por toda a vida), 5ea8daed (serviço que para ou não responde cai no fallback na hora).

- **Painel** (`DevicePanel` + `Sources/ColliePlugins/EmuScreenEmbed.swift`): Android com serial `emulator-<porta>` e `CollieEmuScreen.xpc` no bundle (`XPCEmuScreen.make`) não abre `ui.device`: `startEmu` chama `attach(serial, widthPx)`; `attached(w, h)` vira `videoSize` (o toque scrcpy sai nesse tamanho em pixels do aparelho); `surfacesChanged` guarda o par; cada `frame(i)` põe a superfície em `image.contents` (a mesma: `setContentsChanged`, como no iOS) e manda `consumed(i)`. `send` (todo `in` do scrcpy: toque, rolagem, teclas, botões, texto) vai a `emu.input` enquanto o embutido está ligado, nunca ao daemon.
- **Largura**: `emuWidthPx` = largura do palco × `backingScaleFactor` (sem janela: 2), no máximo a largura do aparelho depois do `attach`. Em `layout`, largura diferente da do `attach` agenda `resizeSettle` (300 ms) no mesmo agendador injetável do prazo; só o último agendamento age (contador), e reabre por `reconnect` (para o serviço e faz novo `attach`, geração nova).
- **Fallback** (`EmuScreenPath`, `emuFallBack`): serviço ausente (`CollieEmuScreen.xpc missing`), `attach` com motivo, sem quadro mostrado em 5 s (`surfaceDeadline` por geração), 30 avisos seguidos sem superfície (`noSurface` ou índice sem par), `ended`/interrupção/invalidação = para o serviço e abre `ui.device` como hoje (gRPC do daemon, que cai no scrcpy sozinho). Aparelho físico nunca tenta o serviço.
- **Rodapé**: com o embutido o `transport` é `iosurface` e `DevicePath.of(ios: false, ...)` dá `.embedded` ("embutido", verde); depois da queda, o `transport` do status do daemon (`gRPC`/`scrcpy`). O motivo da queda vai no detalhe do rodapé (dica e rótulo de acessibilidade, `Screen.note`).
- **Bundle**: `scripts/bundle-app.sh` compila `CollieEmuScreen` e monta/assina `Contents/XPCServices/CollieEmuScreen.xpc` com `Resources/CollieEmuScreen-Info.plist` (`XPC!`, `dev.collie.app.EmuScreen`) antes da assinatura do app; `bundleScriptBuildsCopiesAndSignsTheService` confere por `#filePath`.
- `ColliePlugins` liga só `CollieEmuScreenXPC` (sem gRPC no fecho do app). CHANGELOG (Changed), `docs/feature-map.md` e o cartão `device` do tour citam o embutido do Android.

Guardas ajustadas (sem enfraquecer): `SimScreenTests.bundleScriptBuildsCopiesAndSignsTheService` (a linha do laço de build agora termina em `CollieSimScreen CollieEmuScreen; do`); `DeviceTransportTests.footerLabelForEachTransport` ganhou o caso Android `iosurface` → `.embedded` (os casos antigos ficam).

Decisões (sem ninguém para perguntar):
- `widthPx` pelo palco, não pela tela da moldura: não depende do aspecto do aparelho (que só chega no `attach`), então não reabre logo depois da primeira resposta; o teto na largura do aparelho evita pedir mais pixels que ele tem.
- O prazo de 5 s conta até o primeiro **quadro mostrado** (não só o par de superfícies): superfícies sem aviso de quadro também é tela parada.
- 30 avisos **seguidos** sem superfície (zera a cada quadro mostrado), porque o serviço pode mandar `noSurface` depois de já ter superfícies.
- O motivo fica no detalhe do rodapé (dica), onde o de-4 já põe o detalhe por parte; o rótulo visível continua curto.

Para o teste de fumaça do Pastor: os quatro itens acima; também (5) a tela não fica esticada ao redimensionar (a camada usa `resizeAspect`) e reabre o `attach` uma vez ao soltar.

