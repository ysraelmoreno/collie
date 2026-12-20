# Qualidade da memória: entregar o certo, na hora certa

Data: 2026-12-10. Estado: proposta, aguardando o dono.

## 1. Objetivo

Melhorar a leitura, a busca ativa e o uso da memória dentro do Collie: menos memória fora de assunto, a memória certa
quando o agente chega num arquivo, e um jeito de saber se melhorou. O plugin do Cursor
(`2026-12-10-cursor-plugin-memory-design.md`) herda o que sair daqui.

## 2. O que se sabe

`memory stats` de 3 semanas até 2026-12-10, agente Claude: 7 560 memórias injetadas; 104 com evidência de uso em
6 120 elegíveis (1,7%; 103 citações e 1 `memory get`); 557 buscas em 2 879 prompts; 9 promoções no período. O retrato
das memórias hoje em `earned` é 289 por uso presumido contra 23 por evidência, quase todas anteriores à regra atual,
que já exige evidência (`LifecycleRules.tier`).
A evidência só conta citação e `get`, então 1,7% não prova que o resto é inútil: não há como saber o que ajuda.

No código:

- O corte é relativo ao melhor resultado (`minRelativeScore = 0.25`, `MemoryService.hits`). Se existe qualquer
  candidato, o melhor deles é entregue, mesmo sem relação com o pedido.
- Salvamento de escopo `project` fora de um repositório git vira `global` (`saveMemory`, `MemoryCommands.swift`) e
  passa a valer em todos os projetos.
- O vetor só acrescenta resultado em inglês (`vectorOnlyLangs`); em português ele reordena os achados por palavra.
- `MemoryRecord` tem um `path` só, usado por `map`. Não há ligação entre memórias além de `supersedes`.
- O hook `PreToolUse` já passa por `Edit` e `Write` e já sabe devolver contexto ao agente.

## 3. Primeiro o teste (mq-0)

Nenhuma regra muda antes de existir um teste que diga se melhorou.

**Caso:** um pedido, as memórias que **devem** vir, as que **podem** vir e, por exclusão, as que não devem. Um caso
sem memória esperada é um caso de **silêncio**.

**Conjunto:** 30 casos tirados de pedidos reais do dono (20 com memória esperada, 10 de silêncio), em português e
inglês, com uma cópia das memórias do momento. Eu proponho os rótulos, o dono corrige.

**Onde fica:** o repositório é público, então pedidos e memórias reais **não entram no git**. Ficam numa pasta do
dono, apontada por `COLLIE_MEMORY_EVAL`. No git entram o executor e um conjunto sintético pequeno.

**Executor:** uma suíte que monta um store temporário com o conjunto, chama o mesmo caminho do hook
(`promptBlock`, que divide 2 048 bytes entre retratações, regras, relevantes e documentos), fixa o estado de "já
vista" e a espera do vetor, e imprime:

| Métrica | Definição |
|---|---|
| precisão | entregues que são "devem" ou "podem" ÷ entregues |
| cobertura | "devem" entregues ÷ "devem" |
| silêncio | casos de silêncio em que nada veio ÷ casos de silêncio |
| custo | bytes injetados por pedido |

A linha de base, medida no código de hoje, é escrita nesta spec antes da fatia seguinte.

**Check que começa vermelho:** no conjunto sintético, um pedido fora de assunto não pode receber nada. Hoje recebe.

### 3.1 Linha de base (2026-12-11, `scripts/check-memory-quality.sh mq-0`, código de hoje)

1156 memórias, 30 casos, duas execuções com os mesmos totais.

| Métrica | Valor |
|---|---|
| precisão | 0,168 (20/119) |
| cobertura | 0,393 (11/28) |
| silêncio | 0,100 (1/10) |
| custo | 1 682 bytes por pedido |

A cobertura é menor que os 0,57 da simulação do §4.1. Sem o limite de bytes, com até 5 ou até 20 memórias, ela sobe só
para 12/28: o corte de bytes e o número de vagas não explicam a diferença. A causa não foi verificada. Os números do
§4.1 (nota mínima, granite) vêm da simulação e **não se comparam** com esta linha de base até rodarem neste executor.

O executor usa `memory.task` (o mesmo `promptBlock` do hook, sem a captura de correção), lê memórias de paddock como de
projeto e não copia notas de uso nem níveis.

### 3.2 Onde as memórias certas se perdem (2026-12-11)

28 memórias obrigatórias, sem o limite de bytes:

| Destino | Quantas |
|---|---|
| chegam | 12 |
| saem na junção de parecidas (`InjectionDedup`) | 9 |
| ficam fora dos 50 candidatos | 4 |
| nenhuma palavra casa | 2 |
| filtro de plataforma | 1 |
| corte relativo | 0 |

**Causa principal:** a junção trata como iguais duas memórias com cosseno ≥ 0,92 do `NLEmbedding`. Em português esse
vetor dá 0,93 a 0,96 para assuntos sem relação (títulos sem nenhuma palavra em comum). Das 9, a leitura dos títulos
mostra a maioria diferente entre si. A mesma junção vale no checklist e no foco do começo da sessão. Ela só escolhe o
que injetar; o store não muda.

| Variante (até 5 memórias, sem limite de bytes) | Obrigatórias | Úteis / entregues |
|---|---|---|
| hoje | 12/28 | 21/87 (24%) |
| junção sem o vetor | 15/28 | 28/100 (28%) |
| 500 candidatos, junção como hoje | 12/28 | 21/94 |
| 500 candidatos, sem o vetor | 14/28 | 28/100 |

**Fatia proposta, antes do mq-1 (mq-1a):** a junção só usa o vetor nas línguas de `vectorOnlyLangs`, a mesma regra que a
busca já segue; assunto igual e palavras do título continuam valendo. Check que começa vermelho: duas memórias sem
palavra em comum e vetor quase igual em português entram as duas. Os 50 candidatos ficam como estão.

## 4. Fatias depois do teste

Cada uma só fica se melhorar a sua métrica sem derrubar a cobertura em mais de 5 pontos.

| Fatia | Mudança | Métrica |
|---|---|---|
| mq-1 | **Filtro de relevância.** Um candidato precisa de um sinal próprio (quantidade ou raridade dos termos que casam, ou cosseno), não só de ficar perto do melhor. A regra e os números saem do teste, e têm de valer em português | silêncio, precisão |
| mq-2 | **Global limpa.** Memória de agente que cairia em `global` por falta de git vira proposta. O que já está na global é listado para o dono revisar | precisão |
| mq-3 | **Entrega pelo arquivo.** No `PreToolUse` de `Edit`/`Write`, as memórias ligadas àquele arquivo entram no contexto, uma vez por sessão, com os mesmos filtros de hoje (visibilidade, proveniência, `enforcedBy`; revisor do laço não recebe) | casos novos "por arquivo" |
| mq-4 | **Menos texto.** Corpo só das 2 primeiras; das outras, título e id para o agente abrir com `memory get` | custo; e o `get` passa a dizer o que interessou |
| mq-5 | **Ligações entre memórias** (§5) | cobertura |

**Busca ativa.** Os momentos em que o agente precisa são o começo da tarefa, a chegada a uma área do código e um
erro. O primeiro já existe (`memory.task` nos agentes sem hook de prompt), o segundo é o mq-3. O terceiro pode usar o
`PostToolUse` que o Claude já tem, hoje sem uso pela memória: fica fora até o teste mostrar falta. O Codex só tem MCP
com `COLLIE_CODEX_MCP=1`.

### 4.1 Modelo para português (mq-0b, antes do mq-1)

Em português o vetor só reordena o que já casou por palavra. Antes de escolher a regra do mq-1, comparar nos 30 casos
modelos de embedding multilíngues que rodem no Mac (`multilingual-e5-small`, `bge-m3`, `EmbeddingGemma`) contra a busca
por palavra e o `NLEmbedding` atual: cobertura nos 5 primeiros, separação entre casos com e sem memória, tempo por
pedido (o hook espera o vetor 150 ms) e tamanho em disco. Se um modelo valer, ele é baixado sob demanda, não vai no
bundle. Um segundo modelo que reordena os resultados só se o primeiro não bastar.

**Resultado (2026-12-10, rótulos aprovados pelo dono; simulação fora do Collie, sem dedup, corte por bytes, fator de
resultado nem visibilidade por paddock).** 30 casos, 28 ids obrigatórios, todos detectados como português.

| Candidato | Cobertura@5 | Silêncio | Com nota mínima: cobertura / silêncio | p95 CPU quente | Disco |
|---|---|---|---|---|---|
| Collie hoje (palavra + `NLEmbedding`) | 0,57 | 0,10 | não há | 30-59 ms (vetor) | sistema |
| Só palavra (bm25) | 0,54 | 0,10 | 0,43 / 0,90 | - | - |
| `granite-embedding-278m-multilingual` + palavra | 0,68 | 0,00 | 0,57 / 0,90 (leave-one-out 0,57 / 0,80) | 80-135 ms | 570 MB |
| `multilingual-e5-small` + palavra | 0,64 | 0,00 | 0,54 / 0,90 | 32-135 ms | 493 MB |
| `bge-m3` + palavra | 0,68 | 0,00 | 0,43 / 1,00 | 175-274 ms | 2,3 GB |

Leitura: o ganho do modelo é silenciar quando não há memória, com a mesma cobertura de hoje (com nota mínima); sem
nota mínima a cobertura sobe de 0,57 para 0,68.

**Granite no Swift (2026-12-10, protótipo fora do repositório, M1).** Core ML, `.cpuAndGPU`, pesos fp16, entrada fixa
de 256 tokens, modelo carregado: cabe nos 150 ms (30 pedidos: p50 35 ms, p95 41 ms, máximo 66 ms).

- Paridade com PyTorch: tokens iguais em 1186/1186 textos, cosseno 1,00000; silêncio 0,90 e cobertura 0,571 iguais.
- Entrada de tamanho variável custa ~130 ms a cada troca na GPU, por isso o tamanho fixo. Só CPU estoura em textos
  longos (220 ms com 184 tokens).
- A frio: 0,4 a 3,5 s de carga mais 0,4 a 0,7 s do tokenizador; primeira consulta 150 a 280 ms. Carregar em segundo
  plano, aquecer, e o hook nunca espera a carga.
- RAM: 330 a 345 MB em uso, 640 MB indexando; descarregado, 115 a 130 MB. Indexar 1156 memórias: ~85 s.
- Download: 426 MB comprimido (555 MB em disco) mais 9 MB de tokenizador. int8 descartado (carga lenta e mais RAM).
- Exige `swift-transformers` 1.4.0 (Apache-2.0, mais 7 pacotes Apache/MIT, só no `collied`) e o modelo convertido
  publicado como asset de release com SHA-256 no código.
- Não medido: GPU ocupada, consulta depois de muito tempo parado, indexação junto com consultas, outro Mac. O limiar
  foi ajustado em só 30 casos.

### 4.2 Busca feita pelo Collie

O agente não precisa lembrar de buscar. Três momentos: primeira edição de um arquivo (mq-3), comando ou teste que
falhou (`PostToolUse` do Claude, busca pelo erro) e começo de tarefa (busca também pelo plano e pelos arquivos
citados). Cada um entra com casos próprios no teste antes de ser ligado.

### 4.3 O que vale salvar

Além da conversa, usar sinais do projeto: depois de um merge, ler o que mudou e propor decisões e armadilhas; apontar
lacunas (arquivos muito editados ou tarefas que falharam várias vezes sem memória); anotar buscas sem resultado. Antes
de salvar: já está no código, repete outra memória, tende a acontecer de novo? Tudo começa como proposta. Depende de
mq-1 e terá spec própria.

## 5. Ligações (grafo leve)

Vale a pena, como dado e não como banco novo. Uma tabela de arestas no índice SQLite que já existe.

| Ligação | De onde vem |
|---|---|
| memória → arquivos | automática: arquivos editados na sessão que salvou (o `PreToolUse` já os vê); caminhos citados no corpo |
| memória → memória | ids citados no corpo; `supersedes`; o curador propõe "relacionada" |

Uso:

- **do arquivo para a memória** (mq-3), que é onde está a maior parte do ganho;
- **um salto** a partir de um achado direto: a vizinha entra como título, dentro do mesmo limite de bytes, e só se o
  achado direto passou no filtro do mq-1.

Limites desta fase: arquivo, não função ou símbolo (envelhece rápido demais); um salto só; sem tela de grafo; arquivo
apagado ou renomeado só marca a aresta, não apaga a memória.

O risco do grafo é trazer ruído por associação. Por isso ele vem depois do filtro e só fica se o teste mostrar ganho.

## 6. Checks

`scripts/check-memory-quality.sh <fatia>`, com `swift test --filter MemoryQuality`. Cada fatia acrescenta casos
sintéticos que falham antes dela. O resultado no conjunto real é anotado aqui a cada fatia.

## 7. Fora

Treinar modelo próprio (há 104 sinais de uso com evidência, pouco para isso), tela de grafo, símbolos de código, e as falhas do curador por sandbox (91 no período,
problema separado).

## 8. Decisões do dono (2026-12-10)

1. Os 30 casos saem de pedidos reais das sessões do dono. Ficam só na máquina, em `~/Documents/collie-memory-eval/`.
2. mq-2: memória de agente salva fora de um repositório git vira **proposta**.
