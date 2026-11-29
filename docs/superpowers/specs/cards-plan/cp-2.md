# cp-2: plano das fatias 2 a 5 dos cards e perguntas ao dono

Tarefa de **planejamento**: só um documento. Nada em `Sources/`, `Tests/`, `Package.swift`. Check: `scripts/check-cards-plan.sh cp-2` (não o altere). O laço preenche só `## Resultado` deste arquivo.

Leia antes: `docs/superpowers/specs/2026-11-29-agent-cards-design.md`, `docs/superpowers/specs/cards-1/cd1-1.md` (feita na cp-1; use os mesmos nomes de tipos, ações e limites), `Sources/CollieApp/LoopFloat.swift`, `Sources/CollieDaemonKit/PaddockApps.swift`, `Sources/CollieDaemonKit/AppServices.swift`. Confira no código cada afirmação sobre o que existe; cite `arquivo:linha`.

## O que entregar: `docs/superpowers/specs/cards-1/plano.md`
Em pt-BR, **uma página** (no máximo 1100 palavras), com estas seções (títulos exatos):
- `## Fatia 2: daemon` (`ui.show|update|close`, registro por terminal, fechamento com o terminal e no reinício, aviso `ui.action` como dado, limites de cards por terminal e por cercado, taxa de update que descarta o excesso).
- `## Fatia 3: renderer SwiftUI` (catálogo nativo, ancorado como o `LoopFloat`; laço sempre no topo; livres abaixo em ordem de criação; com mais de 2 os antigos viram pílulas; "gerado por <terminal>").
- `## Fatia 4: card process` (ligado a um App aprovado; "aguardando aprovação" sem App; nenhum modelo de processo novo).
- `## Fatia 5: escape HTML` (`--html`, painel isolado, CSP fechada, só a ponte `window.collie`).
Cada fatia: o que construir (3–6 linhas), onde mora no código, a suíte nova e o mínimo de testes proposto, e uma subseção `### Riscos` com pelo menos 2 riscos concretos e a mitigação de cada.
- `## Perguntas ao dono`: lista numerada com **pelo menos 4** perguntas que ainda precisam do dono (só o que a decisão dele muda; nada já decidido no design: efêmero, LoopFloat não migra, `process` exige App, catálogo genérico é o núcleo, HTML por último). Para cada uma, a sua recomendação.
- `## Resultado` com só a linha `(o laço preenche)`.

## Critérios de aceite
`scripts/check-cards-plan.sh cp-2` passa. Nada muda em `Sources/`, `Tests/`, `Package.swift`.

## Resultado
(o laço preenche)
