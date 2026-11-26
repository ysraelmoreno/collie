# mg2: no laço, citação e `get` viram evidência; só se estaciona o que um laço julga (achados 2 e 7)

Onda g da memória (`collie ask result d21609ba`, achados 2 e 7; leia `ma2.md`). Hoje `endSession` zera `cited[terminal]` antes de estacionar, e `settleParked` só chama `addUse`, nunca `addEvidence`: no laço a citação e o `memory get` não viram evidência, o que deixa o autoflag como único caminho a earned. Cada prompt de máquina no meio da sessão também faz `cited.removeValue` e descarta o que foi citado. E `parked` guarda sessões de revisores e de terminais humanos que ninguém liquida. Check: `scripts/check-memory-g.sh mg2` (não o altere). Sem relógio real nem sleep; só `swift test --filter`.

## O que construir
- **Citação sobrevive ao prompt de máquina:** `resolvePending(user: false)` não apaga `cited`; só o prompt do usuário (consumindo) e o `endSession` (estacionando) o fazem.
- **`endSession` estaciona a citação:** `parked` guarda, junto dos ids, as marcas `cite`/`get` por id.
- **`settleParked(firstTryPassed: true)`** aplica `addUse` e depois `addEvidence` nos ids marcados (mesma `UseKey`); com outro veredito, nada é contado como hoje (`reason: "loop"`).
- **Só estaciona terminal que um laço roda:** `endSession` só estaciona se o terminal está registrado como terminal de laço (o `RouterLoopHost`/`WorkLoop` o informa ao iniciar a tentativa e o desinforma no `settleParked`/`discard`); revisores e terminais humanos não ocupam `parkedCap`.
## Critérios de aceite (testes em `MemoryLoopEvidenceTests`, ≥ 6)
- Tarefa passa na 1ª tentativa e o agente citou X: X ganha uso e evidência; com `get`, o mesmo.
- Citou X, mas o laço reprovou ou passou na 2ª: nada contado.
- Prompt de máquina no meio da sessão não descarta a citação anterior.
- Terminal que não é de laço: `endSession` não estaciona (nada em `parked`).
- Duas lanes em paralelo: o veredito de uma não consome a outra (chave por terminal).
- `MemoryUseSignalTests`, `LifecycleEarnedEvidenceTests`, `LifecyclePassTests`, `WorkLoopTests` e `MemoryHookTests` continuam passando.
## Resultado
(o laço preenche)
