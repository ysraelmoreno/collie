# wg2: nenhuma espera entre a leitura e o toque (M2 e m1 da revisão `rev-fluxos-final`)

Onda g, achados M2 e m1. Hoje `device.tap` com `guard` lê a tela, classifica e só então chama `devices()` (`adb devices -l`) / `simulators()` antes de tocar: centenas de ms em que a tela pode mudar. Um passo sem `expectSig` também não espera a tela assentar. Check: `scripts/check-device-flows-wg.sh wg2` (não o altere). Sem relógio real nem sleep; só `swift test --filter`.

## O que construir
- **Resolver o aparelho antes de ler:** em `device.tap`/`device.swipe` com `guard`, o aparelho (`devices()`/`simulators()`) é resolvido **antes** da leitura de classificação; entre o fim da leitura e o toque não há `await` de I/O além do próprio toque (Android e iOS).
- **Coordenadas (`x,y`) e OCR:** com `guard`, depois do aparelho resolvido e antes de tocar, uma segunda leitura barata (a `sig`) confere que a tela é a classificada; se a `sig` mudou, recusa com `.conflict` ("a tela mudou entre a leitura e o toque").
- **Passo sem `expectSig`:** o runner espera a tela assentar (mesma regra do settle que existe para `expectSig`) antes da leitura do passo seguinte se o passo anterior foi um toque, swipe, text ou key.
- **m1:** o reencontro por path velho no Android (`DeviceService+Android.swift`, o `fresh.first(...)`) usa `refound` (`FlowRunner`), com bounds e unicidade, não a primeira correspondência.
## Critérios de aceite (testes em `FlowGuardRaceTests`, ≥ 7, com `Device` falso que conta as chamadas em ordem)
- Android e iOS: a ordem das chamadas é `devices`/`simulators` → leitura → toque (nada de I/O entre a leitura e o toque).
- `x,y` com a tela trocada entre a leitura e o toque (segunda `sig` diferente): recusa e não toca.
- Passo sem `expectSig` depois de um tap: espera assentar antes da leitura do passo seguinte (contado pelas leituras do fake), sem sleep real.
- Reencontro com dois nós iguais (mesmo cls/text/desc/id) em bounds diferentes: usa o de bounds mais próximo ou recusa, nunca o primeiro cegamente.
- Sem guard, nada muda; `FlowGuardTests`, `FlowGuardRefTests`, `FlowGuardEdgeTests`, `FlowRunnerTests` e `FlowMaskFreshnessTests` continuam passando.
## Resultado
(o laço preenche)
