# wg4: a conferência da 2ª leitura classifica o que está sob o ponto (M-a da revisão `rev-g`)

Onda g2, achado M-a (`collie ask result 07a1a3c5`). Em `DeviceService.swift` (bloco "wg2: a point…"), um toque por `x,y`, swipe ou OCR com guard relê a tela e só compara a `sig`. A `sig` é um conjunto de rótulos sem posição: itens de lista sem id e itens OCR ficam de fora. Numa lista sem ids, "Arquivar" e "Excluir" podem trocar de lugar sob o ponto sem a `sig` mudar, e o toque acontece. Check: `scripts/check-device-flows-wg2.sh wg4` (não o altere). Sem relógio real nem sleep; só `swift test --filter`.

## O que construir
- Com guard, na releitura que já existe (ponto, swipe, OCR), rodar **`FlowClassifier.guardCheck(step, nodes: segundaLeitura, touching: nil)`** (as regras de nó sob o centro, todos os nós sob `x,y`, corte de 90 %), além da conferência de `sig`. Um destrutivo na 2ª leitura recusa com o mesmo erro `destructive:` do guard.
- Para swipe, classifica o início e o fim na 2ª leitura (o fim já é classificado na 1ª pela wg3).
- Android e iOS. Sem guard, nada muda. O custo continua sendo uma releitura (nada de segunda classificação para `ref`, que já tem identidade).
## Critérios de aceite (testes em `FlowGuardSecondReadTests`, ≥ 6, `Device` falso nos dois backends)
- Lista sem ids: 1ª leitura com "Arquivar" sob `540,1200`, 2ª com "Excluir" sob o mesmo ponto e a mesma `sig`: recusa (hoje toca).
- OCR: 2ª leitura com rótulo destrutivo sob o ponto recusa; sem rótulo recusa.
- Swipe cujo fim cai em "Lixeira" só na 2ª leitura: recusa.
- 2ª leitura igual e benigna: toca uma vez.
- Sem guard: uma leitura só, como hoje.
- `FlowGuardRaceTests`, `FlowGuardTests`, `FlowGuardEdgeTests` e `FlowGuardKeyTests` continuam passando.
## Resultado
(o laço preenche)
