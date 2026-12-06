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
(preencher)
