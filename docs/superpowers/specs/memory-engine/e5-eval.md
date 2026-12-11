# e5: comparar os dois motores

Regras: `common.md`. Desenho: §8. Depende de e4.

- `Tests/CollieDaemonKitTests/MemoryQualityTests.swift`: cada conjunto (sintético e o de `COLLIE_MEMORY_EVAL`) roda no
  atual (modo `off`) e no motor novo (modo `on`, com `sync` antes) e imprime os quatro números lado a lado, com os
  rótulos `atual` e `motor novo`.
- Casos sintéticos novos: um por momento (`edit`, `failure`) e um de silêncio, só no motor novo.
- Tempo: imprima p50 e p95 do `recall` nos casos.
- Calibre o limiar de relevância só com os casos sintéticos; não leia `~/Documents`.
- Escreva `## 10. Resultado` no desenho: o que foi entregue, os números sintéticos, o que ficou de fora e por quê.

Aceite: `MemoryEngine*` e `MemoryQuality` passam.
