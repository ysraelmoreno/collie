# mg4: citação que sobrevive de verdade, sessão que zera e migração atômica (M-b, m6, m8 da revisão `rev-g`)

Onda g2 da memória. Check: `scripts/check-memory-g2.sh mg4` (não o altere). Sem relógio real nem sleep; só `swift test --filter`.

## O que construir
- **M-b (`MemoryService.swift`, `resolvePending` e `endSession`):** o prompt de máquina mantém `cited` mas descarta os ids pendentes, e o `endSession` só estaciona as marcas dos ids pendentes **desde então**. Resultado: no laço, X injetado no prompt 1 e citado, depois um nudge, e a tarefa passa na 1ª tentativa: X não ganha uso nem evidência. Corrija: o `resolvePending(user: false)` **estaciona os pendentes junto com as marcas** (não os descarta), e o `endSession`/`settleParked` junta o que foi estacionado em todos os prompts de máquina da sessão com os pendentes finais. A regra de contar uso e evidência só no veredito `firstTryPassed` do laço (mg2) não muda; fora de laço, o descarte `reason: "machine"` continua.
- **m6 (mg1):** `noteSession` com transcript novo, sem `endSession`, zera `userPrompted` e `usefulCounted`. O contador do teto só incrementa quando o `useWithEvidence` realmente conta (UseKey nova), nunca em repetição.
- **m8 (mg3):** a migração do `MemoryIndex.swift` (`user_version` 4) roda dentro de uma transação que **faz rollback se o `UPDATE` falhar** (hoje `exec("BEGIN; …; COMMIT;")` deixa a transação aberta). Documente em comentário que o decaimento olha `lastReadAt` do último uso, não os 30 dias de cada leitura (limite conhecido).
## Critérios de aceite (testes em `MemoryLoopEvidenceFixTests`, ≥ 7)
- Laço: X injetado, citado, nudge de máquina, tarefa passa na 1ª: X ganha uso **e** evidência (teste pelo fluxo real, sem recriar o pendente à mão).
- O mesmo com outro veredito: nada contado. Fora de laço: o prompt de máquina descarta com `reason: "machine"`, como antes.
- Troca de sessão sem `endSession`: `userPrompted` e `usefulCounted` zeram.
- Três `flag --useful` repetidos na mesma UseKey gastam 1 do teto, não 3.
- Falha injetada no `UPDATE` da migração: rollback, `user_version` continua 3, o índice abre na vez seguinte.
- `MemoryLoopEvidenceTests`, `MemoryFlagUsefulTests`, `MemoryReadsMigrationTests`, `MemoryUseSignalTests` e `LifecycleEarnedEvidenceTests` continuam passando.
## Resultado
(o laço preenche)
