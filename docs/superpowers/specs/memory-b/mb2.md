# mb2: o `memory stats` separa as coortes (antes e depois do `ma3`) e mostra o que ainda vive de uso frouxo

Onda memory-b (depende da mb1 só pelos campos novos; pode rodar antes). Leia `Sources/CollieDaemonKit/Memory/MemoryObservability.swift`, `LifecycleStore.swift`, `LifecycleRules.swift` (`earnedBy`, `evidencedUses`). Sem relógio real nem sleep; só `swift test --filter`. Check: `scripts/check-memory-b.sh mb2` (não o altere). Não escreva a spec nem o check; o laço preenche só `## Resultado`. **Só leitura e medida: nenhuma mudança de tier, de TTL nem de regra; nenhuma entrada é rebaixada.**

## O problema
O `stats` de 2026-11-27 mostra `earned: 298`, mas a regra do `ma3` (só `earned` com ≥ 1 uso com evidência, `earnedBy: "evidence"`) entrou em 2026-11-26 e **não rebaixa** o que já era `earned`. Os 298 são quase todos de "uso implícito" e o número não diz se a regra nova funciona. Hoje `precision.rate` (77%) conta uma memória injetada e não corrigida como "usada", o que é frouxo por construção.
## O que construir
- `lifecycle.earnedBy`: `{ "evidence": n, "implicit": n, "unknown": n }` (entrada sem `earnedBy` = `implicit` se `earned` e `earnedBy == nil`; sem entrada de tier = não conta).
- `lifecycle.byCohort`: para `provisional`, `earned`, `longTerm`, quantas nasceram **depois** da data do `ma3` (constante `LifecycleRules.evidenceRuleSince`, 2026-11-26) e quantas antes (pela `tierSince`/`createdAt` já gravados; nada de campo novo em disco).
- `usage.evidenceRate`: `evidenced / injected` ao lado de `precision.rate`, com o rótulo "(frouxo)" em `precision.rate` no texto do `stats` (o JSON mantém o nome). O texto (`collie memory stats` sem `--json`) mostra as duas linhas e a coorte.
- `lifecycle.provisionalExpiring`: quantas `provisional` vencem o TTL nos próximos 7 dias sem nenhum uso com evidência (o que a mb1 quer reduzir).
- Nada disso muda `tier(for:)`, `unusedPlan` ou a promoção.
## Critérios de aceite (testes em `MemoryStatsCohortTests`, ≥ 8)
- Entradas `earned` com `earnedBy` `evidence`, `nil` e desconhecido contam nos três baldes; `provisional` não conta em `earnedBy`.
- Coorte: tier dado antes/depois de `evidenceRuleSince` cai no balde certo; a data exata cai em "depois".
- `evidenceRate` = 0 com injeção 0 (sem divisão por zero); com 4.523 injeções e 7 evidências = 7/4523.
- `provisionalExpiring`: conta só `provisional` a ≤ 7 dias do TTL por tipo (21/60) e sem evidência; uma com evidência não conta; `feedback` (sem TTL) não conta.
- O JSON antigo (sem os campos) decodifica; o texto do `stats` mostra os campos novos e não quebra com loja vazia.
- Nenhum tier, TTL ou promoção muda: um teste roda `lifecyclePass` com e sem a medida e compara o `lifecycle.json` (igual).
## Resultado
