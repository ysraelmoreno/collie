# Camada de contexto: linha de base das medições (W0.1, antes dos módulos 1-4)

Data: 2026-12-18. Branch `feat/factory-triage`, HEAD `9b7722ec` (só docs). Leitura só via CLI/MCP do daemon em execução (`collie memory stats`, `collie work history`, `collie work usage`, `collie work status`); nenhum arquivo do daemon foi lido, nenhum comando mudou estado. Só contagens: nenhum texto de memória, nenhum segredo.

## Versão medida

O daemon medido é o **instalado**, não esta branch. `/Applications/Collie.app` informa `CFBundleShortVersionString` **0.1.0** (a mesma string da linha de base de 17/11: o número não anda), binário `collie` de **2026-12-17 19:37**. `collie --version` não existe (`unknown command`). Esta branch só acrescenta docs depois do build instalado; a diferença que importa é de **funcionalidade**, não de data: o instalado já tem `precision` e `evidence` (Leva 1 e fase de evidência da memória, `byAgent` com `claude`, `codex`, `cursor`), mas **não** tem nada da camada de contexto: não existe `metrics/context.jsonl` (plano M1 T4), `AttemptRecord`/`attempts/*.jsonl` (M3), eventos `contextState`/`contextRotation` (M2) nem `dream` (M4). Logo, esta linha de base é tudo o que o daemon de hoje consegue dizer sobre o contexto, e é pouco; as lacunas estão na última seção.

Janelas: o relatório usa o relógio do daemon (`until` ≈ 2026-12-19T02:46Z). O log de eventos de memória começa em 2026-11-19T02:48Z, então 30d cobre quase tudo. Os números se movem durante a leitura (agentes ativos); cada coluna veio de uma chamada só. A chamada de 30d falhou uma vez com `timeout: timed out waiting for daemon` e foi repetida com sucesso.

## Comandos

```
collie memory stats --since 24h     # também via MCP memory_stats; o texto do CLI traz só 6 linhas, o JSON completo vem do MCP
collie memory stats --since 7d
collie memory stats --since 14d
collie memory stats --since 30d
collie work history --limit 50            # lista; depois: collie work history --id <id>  (campo loopSummary)
collie work usage --limit 10
collie work status
```

Sem `--project`/`--lot`: todo o escopo do chamador (paddock `collie`; `work history` é por paddock).

## Números: memória e injeção

| | 24h | 7d | 14d | 30d |
|---|---|---|---|---|
| prompts | 20 | 1486 | 1818 | 4590 |
| prompts com memória | 19 | 1052 | 1306 | 3415 |
| **cobertura** | 95,0% | 70,8% | 71,8% | 74,4% |
| tokens injetados (estimativa bytes ÷ 4; todos os canais somados) | 12 701 | 471 623 | 657 985 | 2 417 794 |
| sessões (claude + codex + cursor) | 6 (6+0+0) | 69 (63+2+4) | 195 (186+2+7) | 1184 (1159+2+23) |
| tokens injetados por sessão (derivado: linha 4 ÷ linha 5) | ≈ 2 100 | ≈ 6 800 | ≈ 3 400 | ≈ 2 000 |
| sessões com injeção de início (`sessionsWithStart`, soma dos agentes) | 4 | 44 | 117 | 904 |
| buscas (`searches`) / acertos (`searchHits`) | 0 / 0 | 38 / 169 | 165 / 486 | 626 / 1775 |
| tarefas concluídas (`completedTasks`) | 26 | 54 | 57 | 106 |
| tokens de sessão por tarefa (`sessionTokensPerTask`) | 0 (não medido) | 0 (não medido) | 0 (não medido) | 3 665 723 |
| tokens do curador | 2 618 | 450 430 | 600 564 | 1 549 226 |
| precisão (usadas ÷ candidatas) | 115,9% (51/44, borda de janela) | 23,3% (389/1669) | 25,7% (634/2465) | 57,3% (4802/8382) |
| com evidência (`evidenced`/candidatas) | 0 (0/44) | 0 (0/1669) | 0,6% (14/2465) | 1,2% (104/8382) |
| correções / repetidas | 0 / 0 | 7 / 1 | 8 / 1 | 18 / 1 |
| flags useful / wrong / outdated | 0 / 0 / 1 | 0 / 0 / 5 | 0 / 0 / 9 | 3 / 11 / 33 |
| verify valid / invalid | 4 / 0 | 26 / 4 | 35 / 4 | 89 / 11 |

Estado dos tiers (independe do período): provisional 939 · earned 320 (35 por evidência, 285 implícitas) · longTerm 12 · contestadas abertas 3 · provisórias a expirar em 7 dias sem evidência 68 (67 no relatório de 14d).

Leituras que importam para a camada de contexto:

- **Tokens injetados por sessão**: 2 000 a 6 800 conforme a janela, em média. É a conta que o módulo 1 quer reduzir **sem** subir; o piso de comparação (anti-meta) é este número por agente (ver abaixo), não o total.
- A precisão de 7d (23,3%) e de 14d (25,7%) é bem menor que a de 30d (57,3%): o código é o mesmo e a causa não foi investigada aqui (7d tem 1258 candidatas não resolvidas de 1669). Comparar sempre a mesma janela.
- `sessionTokensPerTask` só aparece em 30d (≈ 3,67 milhões de tokens de sessão por tarefa concluída, contando cache). Em janelas curtas o campo vem 0: é "sem dados", não "zero".

## Por agente

`memory stats` separa agente (`byAgent`: `claude`, `codex`, `cursor`). O Cursor aparece só como `cursor`; **não separa Composer 2.5 de outros modelos do Cursor**. Nenhum agente tem hoje tokens injetados por agente: `injectedTokens` é um total só.

| | claude | codex | cursor |
|---|---|---|---|
| sessões 24h / 7d / 14d / 30d | 6 / 63 / 186 / 1159 | 0 / 2 / 2 / 2 | 0 / 4 / 7 / 23 |
| sessões com injeção de início, 30d | 881 | 0 | 23 |
| injetadas (ids de memória) 24h / 7d / 14d / 30d | 79 / 3110 / 4028 / 11351 | 0 | 0 |
| precisão 7d / 30d | 23,3% / 57,3% | `candidates` 0, taxa nula | `candidates` 0, taxa nula |
| evidência (`evidenced`) 30d | 104 | 0 | 0 |
| puxadas de memória (`pulls`) 30d | 0 | 1 | 15 (0,65 por sessão) |
| `tasksWithPull` 30d | 70,9% (524 pulls de tarefa) | 0 | 0 |
| asks entregues 30d | 5390 | 0 | 58 (obediência 19,0%) |
| correções por agente | não medido | não medido | não medido |

Nota: em 30d o `byKind` de evidência do claude é `cite` 104 e `get` 1; `evidenced` é 104 (o `get` fica fora da taxa).

Só o Claude tem hook de prompt e Stop, então só ele gera injeção por relevância, precisão e evidência. Codex e Cursor mostram `candidates` 0: o sinal deles é pull/ask, não injeção. **Isso significa que a comparação "tokens injetados por agente" do contrato não tem linha de base para Codex nem Cursor: não medido.**

## Números: laço de trabalho (tentativas por tarefa)

`collie work history --limit 50` listou **11** works fechados do paddock `collie`; só **4** têm resumo de laço (`loopSummary`), todos de 2026-11-29/30; os outros 7 mostram `0/0 done` (sem laço ou sem tarefas registradas). `collie work usage --limit 10` respondeu `tokens: no number` para os 10 mais recentes (todos fechados, 2026-12-05 a 12-17). `collie work status`: nenhum trabalho ativo.

| Work (resumo do laço) | tarefas feitas | na 1ª tentativa | tentativas médias |
|---|---|---|---|
| AI Onboarding: ob-1 | 4/4 | 4 | 1,0 |
| Cards: fatia 3 (renderer SwiftUI) | 3/3 | 2 | 1,7 |
| Cards: fatia 4 (card process) | 3/3 | 2 | 1,3 |
| Cards: planejamento da v1.1.0 | 8/8 | 6 | 1,3 |
| **Total (4 laços)** | **18/18** | **14 (77,8%)** | **≈ 1,3** (ponderada por tarefa) |

Limites: 18 tarefas, 4 laços, todas de fim de novembro; nada de dezembro (os works de dezembro não deixaram resumo de laço). Em 24h, 7d e 14d: **não medido**. Em 30d: só estes 18. **Por agente: não medido.** O resumo não grava o agente; só o campo `tokens.model` por tarefa mostra `claude-opus-5-5`, então estas 18 tarefas são Claude, e **não há uma única tentativa de Codex ou de Cursor/Composer 2.5** registrada no histórico visível. Tokens por tarefa existem só em `work history --id` (`tokens` por tarefa e `attempts[].tokens` quando há), não em `work usage` hoje; não agreguei por não haver amostra relevante.

## Números: repetição de erro em 14 dias

`learning` de `memory stats --since 14d`: **8 correções, 1 repetida** (a repetida é a mesma de 7d e 30d: um assunto corrigido 2 vezes). 30d: 18 correções, 1 repetida. 24h: 0 / 0. Taxa de repetição: 1/8 = 12,5% (14d), 1/18 = 5,6% (30d). **Por agente: não medido.** `learning` não tem `byAgent`; a precisão tem `corrected` por agente (claude 31 em 14d, 57 em 30d; codex e cursor 0), que é outra coisa (ids descartados por um prompt que foi correção, não erro repetido). Cursor e Codex não geram correções detectáveis (sem hook de prompt).

## Tamanho médio de saída dos comandos `collie`

**Não medido.** Nenhum comando da CLI nem do MCP expõe tamanho de saída por comando. A única métrica de bytes por saída é o `fetched`/`returned` de `collie_run` em `metrics/collie-run.jsonl` (cita o plano M1, `Sandbox.swift:262`), só para `collie_run`, em arquivo do daemon que esta medição não leu (regra: só CLI). Para os demais comandos (`work status`, `memory search`, `field list`, etc.) não há nada. É exatamente o buraco que `metrics/context.jsonl` do módulo 1 (T4) preenche.

## Lacunas (o que a linha de base precisa e hoje não tem)

| Métrica | Estado hoje | Quem passa a gravar |
|---|---|---|
| Tokens injetados **por canal** (orientation, memory start/compact, rules, checklist, focus) | só o total (`injectedTokens`); por canal: não medido | M1 T4 (`ContextMetrics`) e T10 (uma linha por canal no SessionStart), `metrics/context.jsonl` |
| Tokens injetados **por agente** (Codex, Cursor, Composer 2.5) | não medido (só ids injetados do Claude; Codex/Cursor 0) | M1 T4, campo `agent` |
| Tamanho médio de saída por comando `collie`/MCP | não medido | M1 T4 (`tokensIn` por `source`) |
| O que o embrulho do M1 tirou da janela | não existe | M1 T4 (`tokensIn − tokensOut` com `wrapped`) |
| Taxa de recuperação `result get` por camada | não existe | M1 T4/T6 (linha por `result.get`) |
| Tamanho da regra do terminal e do bloco de orientação (bytes) | não medido | M1 T10 |
| Tentativas por tarefa e tarefas na 1ª tentativa, **recentes e por agente** | só 18 tarefas de nov., Claude; resto não medido | M3 Tarefa 12 (`AttemptRecord`, `attempts/*.jsonl`, por agente incl. Composer 2.5) |
| Tokens do prompt por tentativa, com e sem pacote | não medido (`work usage` devolve `no number`) | M3 Tarefa 12 (`tokensIn`, `packetTokens`, `packet`) |
| Repetição de falha igual na tentativa seguinte (`failed.what`) | não medido | M2 "Ganchos de medição" (por tentativa) |
| Taxa de uso do estado (`state show`/`state set`) e rotações | não existe | M2 "Ganchos de medição" (`contextState`, `contextRotation`) |
| Repetição de erro em 14 dias **por agente** | só total (1/8); sem `byAgent` em `learning` | M4 Medição (a), painel por agente; depende de M3 gravar `injected`/`store` em `AttemptRecord` para a fase 2 |
| Precisão das propostas do sonho (aprovadas ÷ aprovadas+descartadas) | não existe | M4 Task 8 (`DreamPrecisionTests`) e fonte `dream` no log |
| Tokens e chamadas do sonho por dia | não existe (só o curador: 1 549 226 tokens em 30d) | M4 Task 8 (`curatorRun`, fonte `dream`) |
| Tokens por tarefa em janelas curtas | `sessionTokensPerTask` 0 em ≤ 14d (sem dado) | M3 Tarefa 12 |
| Separar Composer 2.5 dos outros modelos do Cursor | não separa (`byAgent.cursor`) | M3 Tarefa 12 (por agente e modelo) |
| Precisão/evidência para Codex e Cursor | `candidates` 0 (sem hook de prompt/Stop) | nenhum módulo da camada; fora de escopo |

## Como usar

Antes de ligar qualquer chave (`context.budget`, `context.state`, `context.packet`, `context.dream`), repetir os mesmos comandos depois de ≥ 14 dias com o código do módulo instalado e comparar as linhas acima. Ponto fraco declarado: as linhas de laço (18 tarefas) e de repetição (1 caso) são amostras minúsculas; sem a medição por tentativa de M3 não dá para afirmar queda. As linhas de tokens injetados por sessão e de cobertura têm amostra de milhares e já servem.

## Leitura do registro de tentativas (M3 Tarefa 12)

Cada fim de tentativa do laço grava uma linha em `<root>/attempts/<work id>.jsonl` (C7), com a chave `context.packet` ligada ou não. Braço: `packet == null` é o prompt de hoje; senão, `packet` é o marcador do pacote (8 hex) e `packetTokens` a estimativa `bytes ÷ 4`. `tokensIn` é `input + cacheWrite + cacheRead` do transcrito do agente (nulo sem transcrito legível). A nota `[loop] context: packet N tok (… cortada, K mem)` do trabalho diz, por tentativa, que seções o pacote cortou; `context: packet recuado` marca o recuo para o prompt de hoje.

```sh
# por braço, agente e modelo: tentativas, tarefas, tarefas feitas na 1ª tentativa, média de tokensIn e de packetTokens
cat "<root>"/attempts/*.jsonl | jq -s '
  group_by([(.packet != null), .agent, (.model // "?")]) | map({
    packet: (.[0].packet != null), agent: .[0].agent, model: (.[0].model // "?"),
    attempts: length,
    tasks: (map([.work, .task]) | unique | length),
    firstTry: (map(select(.attempt == 1 and .outcome == "done")) | length),
    tokensIn: ((map(.tokensIn // empty) | add // 0) / ((map(.tokensIn // empty) | length) | if . == 0 then 1 else . end)),
    packetTokens: ((map(.packetTokens // empty) | add // 0) / ((map(.packetTokens // empty) | length) | if . == 0 then 1 else . end))
  })'
```

Critério de ligar `context.packet` (plano M3): ≥ 20 tarefas em cada braço, tarefas na 1ª tentativa não piores e `tokensIn` por tentativa menor com o pacote.
