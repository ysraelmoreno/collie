# mg3: `reads` congelados não privilegiam memória antiga (achado 3)

Onda g da memória (`collie ask result d21609ba`, achado 3). O multiplicador de ranking é `1 + 0.1·min(reads, 10)` (`MemoryIndex.swift`, `multiplier`). Antes do ma1 a injeção dava `noteRead`, então as memórias antigas encheram `reads` (muitas no teto: bônus 2×); as novas só ganham `reads` com `get`/`search`. O ciclo foi cortado, mas o viés ficou congelado. Check: `scripts/check-memory-g.sh mg3` (não o altere). Sem relógio real nem sleep; só `swift test --filter`.

## O que construir
- **Migração única e idempotente:** na abertura do índice (`stats`), se o marcador `readsMigrated` (tabela de meta do índice, ou `PRAGMA user_version`) não existe, zerar `reads` de todas as linhas (mantém `lastReadAt` e `missingSince`) e gravar o marcador. Nunca roda duas vezes; nunca toca os arquivos markdown.
- **Decaimento:** o termo de leituras só conta `reads` quando `lastReadAt` está nos últimos 30 dias (`reads` efetivo = 0 se `lastReadAt` é mais velho ou nulo); injetar `now` por parâmetro (nada de relógio real).
- O resto do ranking (bm25, recência, pinned ×1.5, mistura de vetor) não muda.
## Critérios de aceite (testes em `MemoryReadsMigrationTests`, ≥ 6)
- Índice com `reads = 10` e sem marcador: depois de abrir, `reads == 0`, marcador gravado, `lastReadAt` preservado.
- Abrir de novo: não zera `reads` ganhos depois (idempotente).
- Memória nova relevante (reads 0) vence a antiga de bm25 menor que só tinha o bônus 2× (ranking após a migração).
- `lastReadAt` com mais de 30 dias: o bônus some; com menos: vale.
- Índice novo (sem linhas): marcador gravado, sem erro.
- `MemoryIndexTests`, `MemoryRankingTests` (se existir), `MemoryDedupDurableTests` e `MemoryObservabilityTests` continuam passando.
## Resultado
(o laço preenche)
