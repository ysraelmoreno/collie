# de-4: caminho embutido para o agente, rotulo no painel e limpeza

Leia `README.md` desta pasta e os `## Resultado` de de-1, de-2 e de-3.

## O que construir
1. **Agente**: `device.tap`, `device.swipe`, `device.key`/botoes do iOS (`DeviceService+iOS.swift`) passam pelo `collie-simhid` da sessao quando ele estiver pronto (sobe um se nao houver painel aberto, e para depois de um tempo ocioso, com relogio injetado); senao, `axe` como hoje. No Android emulador com gRPC, `device.tap`/`device.swipe` vao por `sendTouch`/`streamInputEvent`; aparelho fisico continua no adb/helper de hoje. `device.ui` (arvore de acessibilidade) nao muda.
2. **Rodape do painel** (`DeviceFooter`): mostra o caminho ativo como texto e cor (`embutido` / `axe` / `gRPC` / `scrcpy`), lido do `transport` do status; o tour de funcionalidades e o `docs/feature-map.md` citam o rotulo (as guardas `feature-map`/`feature-tour` do lint exigem).
3. **Vigia do simulador**: com o caminho embutido, o `pollIOS` do `DeviceService` (hoje `simctl list devices -j` a cada 2 s, que enche `~/Library/Logs/CoreSimulator/CoreSimulator.log` a ~1 GB/dia, memoria 8fff8770) passa a checar a cada 15 s quando algum painel iOS esta aberto, e nao checa quando nenhum esta; a queda do simulador continua detectada pela sessao (helper/servico que perde o aparelho avisa na hora).
4. **Documentacao**: `CHANGELOG.md` ganha a entrada em `## [Unreleased]` (Changed: painel de aparelho embutido, toque ao vivo; Added: dependencia grpc-swift).

## Criterios de aceite
- Suite `DeviceTransportTests` (>= 8), com fakes: `device.tap`/`swipe`/`key` do iOS pelo helper quando pronto e pelo axe quando nao; helper do agente para apos o ocioso (relogio injetado); Android emulador por gRPC e fisico por adb; rotulo do rodape para cada `transport`; intervalo do vigia 15 s com painel e nenhum `simctl` sem painel.
- `scripts/ci/lint.sh` e `scripts/ci/check-architecture.sh` passam.

## Resultado
(preencher)
