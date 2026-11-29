# cp-1: spec da fatia 1 dos cards (núcleo puro) e o check dela

Tarefa de **planejamento**: escreva documentos e um script de check. **Não escreva código de produção nem testes** (nada em `Sources/`, `Tests/` ou `Package.swift`). Check desta tarefa: `scripts/check-cards-plan.sh cp-1` (não o altere). O laço preenche só `## Resultado` deste arquivo.

## Leia primeiro, nesta ordem
1. `docs/superpowers/specs/2026-11-29-agent-cards-design.md` (design aprovado; as decisões do fim são do dono e não se reabrem).
2. `docs/superpowers/specs/2026-11-15-app-adopt-and-generative-ui-design.md` (fase 2 original).
3. `Sources/CollieApp/LoopFloat.swift`, `Sources/CollieApp/LoopSection.swift` (o card do laço: **não muda**, fica sempre no topo da pilha).
4. `Sources/CollieDaemonKit/PaddockApps.swift`, `Sources/CollieDaemonKit/AppServices.swift` (aprovação com SHA fixado, pin, supervisão que o `process` reaproveita).
5. `Sources/CollieDaemonKit/PushOutput.swift` (`acceptedURL`, `cut`: o rigor de texto hostil a copiar), `Sources/CollieProtocol/JSONValue.swift`, `Sources/CollieCore/L10n.swift` (`tr("pt","en")`).
6. Formato a copiar: `docs/superpowers/specs/ci-11/c11-1.md` e `scripts/check-ci-11.sh`.

## O que entregar

### A. `docs/superpowers/specs/cards-1/cd1-1.md` (a spec da fatia 1)
Mesmo formato de `ci-11/c11-1.md`, em pt-BR, com estas seções (títulos exatos):
- `## O problema`: por que um núcleo puro antes de daemon/UI; texto do agente é hostil.
- `## O que construir`: tipos e funções puras (texto → valor, sem UI, sem rede, sem arquivo, sem relógio). Proponha onde mora (recomendação: `Sources/CollieCore/AgentCard*.swift`, porque o CLI, o daemon e o app o ligam e `CollieCore` não importa UI: `scripts/ci/architecture-rules.txt`) e a assinatura pública (ex.: `AgentCardSpec.parse(_ data: Data) -> Result<AgentCardSpec, AgentCardError>`, `AgentCardSpec.applying(update:)`, `AgentCardText.clean(_:limit:lines:)`, `AgentCardAction`).
- `## Schema v1`: o formato **exato**. Para o topo e para **cada** tipo de nó: campos, tipo JSON, obrigatório/opcional, valores permitidos e limite numérico. Obrigatório cobrir:
  - topo: `v` (só `1`), `kind` (`"card"` | `"process"`), `title`, `nodes` (só em `card`), `app`/`show`/`logLines`/`actions` (só em `process`), campos desconhecidos (recusa ou ignora: decida e justifique);
  - nós do catálogo: `text`, `status`, `list`, `table`, `code`, `progress`, `chart`, `form`, `buttons`, `checklist`; mais o tipo `process`;
  - `id` de nó: regex, tamanho, único no card (nó repetido = erro);
  - ações registradas, **lista fechada**: `notify-agent`, `process.start`, `process.stop`, `process.restart`, `open-url` (só `http`/`https` para `127.0.0.1`, `localhost`, `::1`; sem credencial; porta 1–65535; mesmo rigor de `PushOutput.acceptedURL`), `copy` (texto limitado), `dismiss`. Nenhuma ação recebe comando livre; `process.*` só vale em `kind: "process"`;
  - update: formato do `update` por `id` (troca dados de nós existentes; não cria tipo novo nem muda `kind`/`app`), e o que acontece com `id` desconhecido;
  - limites numéricos em uma tabela: tamanho da spec (64 KiB = 65536 bytes) e do update, profundidade máxima de aninhamento JSON, nós por card, itens por lista/checklist, linhas e colunas de tabela, linhas de `code`, pontos de `chart`, campos de `form`, botões, comprimento de `title`/rótulo/texto, linhas por texto. (Limites de cards por terminal/cercado e taxa de update vão para a fatia 2: cite-os como "fatia 2" com o valor proposto.)
  - texto: o que `clean` faz (remove C0/C1 exceto `\n` em campos multilinha, remove bidi `U+202A–U+202E`, `U+2066–U+2069`, `U+200E/F`, `U+061C`, zero-width; normaliza; corta com `…`; limita linhas); nenhum texto vira link (só `open-url` validado vira algo clicável).
- `## Erros`: tabela com **um código estável por erro** (formato `card.<snake_case>`, ao menos 14 códigos distintos, ex.: `card.too_large`, `card.bad_json`, `card.too_deep`, `card.bad_version`, `card.unknown_kind`, `card.unknown_node`, `card.duplicate_id`, `card.bad_id`, `card.unknown_action`, `card.action_not_allowed`, `card.url_not_loopback`, `card.too_many_nodes`, `card.field_too_long`, `card.missing_field`, `card.bad_update`...), e para cada um a mensagem em **pt** e em **en** (colunas `pt` e `en`), com o caminho do campo (`nodes[3].items[0].label`) na mensagem.
- `## Critérios de aceite (testes em CardSpecTests, >= N)`: suíte nova `CardSpecTests` em `Tests/CollieCoreTests/`, com N ≥ 20 e a lista dos testes, incluindo os de hostilidade: spec enorme (> 64 KiB), profundidade excessiva, controle e bidi limpos, ação desconhecida, `process.*` em `kind: "card"`, URL fora do loopback (inclua `http://127.0.0.1@evil.com`, `http://localhost.evil.com`, `http://[::1]:0`, `file://`, `javascript:`), nó repetido, `id` inválido, update de `id` desconhecido, update que tenta mudar `kind`, cada exemplo do design (dev server e checklist de release) aceito, e um teste por tipo de nó válido. Regras do projeto no texto: só `swift test --filter`; sem git, hostname, porta fixa ou relógio real; nada de closure literal com `throws(...)` nem `await` como operando de `??` ou argumento aninhado de init.
- `## Resultado` com só a linha `(o laço preenche)`.

### B. `scripts/check-cards-1.sh`
Cópia do formato de `scripts/check-ci-11.sh`: `set -euo pipefail`, `suite()` e `swift_min()` iguais, `case` com `cd1-1)` que exige `suite CardSpecTests`, confere que os arquivos de produção propostos existem e roda `swift_min <N> --filter CardSpecTests` (N = o da spec). Nunca `SandboxGrantTests`, nunca a suíte inteira. Executável (`chmod +x`). Ele **deve falhar hoje** (a suíte não existe).

## Critérios de aceite
`scripts/check-cards-plan.sh cp-1` passa. Nada muda em `Sources/`, `Tests/`, `Package.swift`.

## Resultado
(o laço preenche)
