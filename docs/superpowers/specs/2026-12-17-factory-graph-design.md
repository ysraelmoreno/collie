# Fábrica de agentes como grafo, sobre YAML — design

Data: 2026-12-17 · Base: `eba970c8` (v1.4.0) · Estado: **para aprovação do dono, nada implementado**

## Intenção

O dono quer que o Collie seja um caminho rápido, prático e que funcione de verdade para montar uma software factory:
desenhar o fluxo de trabalho de agentes de IA como um grafo (estilo Blueprint da Unreal), com critérios de aceite em
linguagem natural ou em checks, decisões que mandam o fluxo de volta ao começo, e o laço rodando esse desenho.

O desenho é um arquivo YAML no repo (revisável, compartilhável, como os rebanhos). A tela é um editor desse arquivo:
arrastar um fio altera o YAML, editar o YAML move o fio.

## Como é hoje

- `collie work`: tarefas com `spec`, `check`, `needs`, `scope`; laço com `--gate`, `--max`, `--tries`, `--budget`,
  faixas em paralelo (`--parallel`), cartão de Allow do dono para começar, `work plan apply` que cria tarefas por onda.
- O laço decide por **check** (comando que sai 0 ou não). Um agente novo por tentativa, worktree reiniciado entre elas.
- Revisão independente em rodadas existe como prática (personas), não como recurso do motor.
- Rebanho em YAML/JSON (`HerdDoc`): descreve o **time** (terminais, regras, contexto, leashes), não o fluxo.
- `WorkPanel` é uma lista; não há grafo.
- `factory.land` é lido da base do cercado; o pré-check de aterrissagem guarda o hash da árvore.

## Objetivos

- Um documento `factory` em YAML (e JSON) que descreve passos, dependências, critérios e desvios.
- Critério de dois tipos, combináveis no mesmo passo: `check` (comando) e `criterion` (linguagem natural, avaliado por
  um agente juiz).
- Desvios por resultado, inclusive **voltar a um passo anterior**, sempre com contador e teto.
- Um orquestrador que roda o grafo usando as peças que já existem (tarefa, check, gate, faixas, Allow, aterrissagem).
- Uma tela de grafo: ver o andamento de uma execução e editar o arquivo arrastando nós e fios.
- Todo grafo termina: tetos por fio de volta, orçamento global, prazo global.

## Fora do escopo

- Uma linguagem de programação geral: nada de variáveis, expressões ou laços livres. Os tipos de nó são uma lista fechada.
- Substituir o laço atual: `collie work run` e os planos existentes continuam iguais.
- Aplicar ou editar a factory por agente sem o Allow do dono.
- Linux (o app visual do Linux é um trabalho à parte).

## O que seria um fracasso mesmo funcionando

- Um ciclo que roda sem parar e gasta tokens.
- A saída de um agente virando instrução para o próximo nó (injeção entre agentes).
- O juiz ler o que o agente julgado escreveu na memória e ser influenciado por isso.
- Um YAML que a tela reescreve perdendo comentários e ordem do autor.

## Restrições herdadas (não mudam)

- O dono é quem começa uma execução (cartão de Allow, que mostra o grafo inteiro). Nenhum agente aprova a si mesmo.
- `factory.land` continua lido da base do cercado; o pré-check do hash da árvore continua valendo.
- Todo texto de agente é tratado como hostil: dado, nunca instrução. Entre nós viajam **arquivos e vereditos
  estruturados**, nunca texto que vire prompt sem moldura.
- Sem `Task.sleep`, relógio real ou porta fixa em testes novos; sem comentários de código adicionados.

## Abordagens consideradas

| | O quê | Custo / risco |
|---|---|---|
| A | Editor visual que só **compila** o desenho em tarefas com `needs`, usando o motor atual | Rápido e seguro. Não cobre desvios nem volta ao começo |
| B | Motor de grafo novo e completo, com condições, laços e passagem de dados | Poderoso. Risco alto: ciclos, custo, segurança |
| C | **Orquestrador novo, de tipos fechados, sobre o YAML**, que **dirige** as peças atuais; tela e motor crescem juntos | Médio. Cobre desvios e voltas sem reescrever o laço |

**Escolhida: C** (dono, 2026-12-17). O orquestrador decide *o que roda agora*; quem executa cada passo continua sendo
a tarefa do laço, com seu check, seu gate e seu worktree.

## Desenho

### 1. O documento

Arquivos em `<projeto>/.collie/factories/*.{yaml,yml,json}` e colagem no app, como os rebanhos. Chaves em inglês, como
`needs`, `check`, `scope` e o rebanho. Esboço:

```yaml
name: Feature com revisão
team: { herd: feature-checkout }
budget: { attempts: 12, tokens: 3M, minutes: 180 }
gate: scripts/ci/lint.sh
steps:
  plan:
    agent: shepherd
    spec: docs/plan.md
  code:
    needs: [plan]
    agent: backend
    scope: services/**
    check: swift test --filter Pay
  decide:
    needs: [code]
    check: scripts/ci/check-architecture.sh
    criterion: "The diff does not touch authentication and every new function has a test"
    on:
      fail: { goto: plan, max: 3, then: human }
  review:
    needs: [decide]
    review: { persona: security, rounds: 3, until: no-major }
    on:
      fail: { goto: code, max: 2, then: human }
  ship:
    needs: [review]
    land: true
```

Campos de cada passo:

- **Tipo do nó** (um só por passo): `agent`+`spec` (tarefa), `check`/`criterion` (decisão), `review`, `human`, `land`.
  Um passo de tarefa pode ter `check` próprio, como no `work task add`.
- `needs`: ordem. Passos sem `needs` entre si e com `scope` que não se sobrepõe rodam em paralelo (regra atual).
- `on.fail`: para onde ir se o passo falhar, `{ goto, max, then }`. `then` ∈ `human` | `defer` | `stop`. O caminho de
  "passou" é implícito: é o `needs` dos passos seguintes. Sem `on.fail`, falhar chama o humano.
- `reset: true` no `goto` devolve o worktree ao estado do início da execução; o padrão é manter o trabalho.

### 2. Critérios

- **`check`:** comando no worktree, sai 0 ou não. O mais forte; é como o laço decide hoje.
- **`criterion`:** texto em linguagem natural. Um **agente juiz** avalia e devolve JSON fixo
  `{ "pass": bool, "reason": string, "evidence": string }`. Resposta fora do formato, vazia ou que estoure o prazo
  conta como `fail`.
- Os dois no mesmo passo: ambos precisam passar. Nesse caso o check roda primeiro e o juiz só é chamado se ele passar.

**Isolamento do juiz (o Collie garante o isolamento, não a qualidade do critério):**

- Agente novo, só leitura, sem rede e sem escrita no worktree.
- **Sem hooks de memória:** não lê `memory hookContext/hookRelevant` nem o que o agente julgado salvou (o vazamento
  de memória do julgado para o juiz é um defeito conhecido).
- Entrada: o diff, os arquivos de evidência declarados, a saída do check e o texto do critério, em arquivos, numa moldura
  que diz que o conteúdo é dado. Não recebe o relato do agente julgado.
- O critério vem do YAML no git. Nenhum agente o reescreve durante a execução.

**Decisão do dono (2026-12-17): um juiz sozinho pode liberar o `land`.** Para o risco ficar visível, não escondido:

- O cartão de Allow mostra o grafo e marca em destaque cada `land` cujo caminho não tem `check` nem `human`
  ("aterrissagem decidida só por juiz").
- O nó, o grafo e o resumo da execução trazem o selo **juiz** onde só um juiz decidiu.
- O pré-check do hash da árvore e o `factory.land` da base continuam obrigatórios; o juiz só libera o passo.

### 3. O orquestrador

Um ator no daemon, uma instância por execução. Estado persistido (reinicia sem perder o ponto):

- Por passo: `waiting | ready | running | passed | failed`, número da visita, tentativas.
- Por fio de volta: contador de voltas. Global: tentativas, tokens, minutos gastos.

Funcionamento: um passo `ready` vira uma **tarefa do laço** (com `spec`, `check` e `scope` do passo, e o motivo da
falha anterior em arquivo na volta); o resultado da tarefa alimenta `on`. Cada visita a um mesmo passo é uma tarefa
nova (`code#1`, `code#2`). Decisão, revisão e juiz são execuções do juiz/revisor sobre o resultado do passo anterior.

**Garantia de término:** ao carregar, o validador recusa o documento se houver destino inexistente, passo sem caminho
para o fim, `land` inalcançável, fio de volta sem `max`, ciclo sem `then`, ou `budget` ausente. Em execução, estourar
`max`, o orçamento ou o prazo leva a `then` (padrão `human`) ou encerra a execução.

### 4. A tela

Uma aba "Fábrica" com o grafo e o texto lado a lado. **A tela é um editor, não só um visualizador** (pedido do dono em
2026-12-17); a prévia interativa `2026-12-17-factory-graph-preview.html` mostra a interação:

- Paleta de nós (botão direito no fundo, ou soltar um fio no vazio, que já cria o nó ligado) com busca.
- Arrastar de um pino de saída (`done`/`pass`/`fail`) até outro nó cria o fio; o fio `fail` é único por nó, tracejado
  e roteado por baixo do grafo, com `n/max` e teto editável no inspetor.
- Mover nós, mover o fundo, zoom, "Alinhar" (camadas pela ordem dos `needs`), "Ajustar", apagar com Del, desfazer e
  refazer.
- Inspetor por nó e por fio; o YAML é regenerado a cada mudança; lista de problemas clicável (nó sem entrada,
  inalcançável, ciclo em `needs`, volta sem teto, decisão sem critério, aterrissagem só por juiz, orçamento ausente).
- Na versão real o texto também é editável e move o grafo (ida e volta, preservando comentários).

Esboço estático:

```
┌ Fábrica: Feature com revisão ──────── 4/6 passos · 2 voltas · 38% do orçamento ┐
│  ┌plan ✔┐      ┌code ●────┐      ┌decide ◆─┐ pass ┌review ◇┐      ┌ship ⛨┐  │
│  │shep. ├─────▶│backend   ├─────▶│check+juiz├────▶│seg. 1/3 ├─────▶│land  │  │
│  └──▲───┘      └──────────┘      └────┬─────┘     └────┬────┘      └──────┘  │
│     └──────── fail (1/3) ─────────────┘                └── fail (0/2) ─▶code  │
└──────────────────────────────────────────────────────────────────────────────┘
 ✔ feito  ● rodando  ◆ decisão  ◇ revisão  ⛨ aterrissagem   selo "juiz" onde só o juiz decide
```

- Nós com pino de entrada (`needs`) e saídas por resultado; fio de volta tracejado, com `n/max`.
- Em execução: cor por estado, agente atual e há quanto tempo, commits e evidência (abre como hoje no `WorkPanel`).
- Editar: arrastar fio cria `needs`/`on`; arrastar nó para um grupo muda `scope`; validação ao vivo; desfazer/refazer.
- O editor usa um modelo de documento que **preserva comentários e ordem** do YAML (como o `HerdDoc`).

### 5. Entrega em fatias (cada uma entrega valor sozinha)

1. **F1:** documento, leitor YAML/JSON, validador e a aba com o grafo **somente leitura** (sem executar).
2. **F2:** orquestrador para `agent`/`check`/paralelo e `on` com `goto`, `max`, `then`; cartão de Allow com o grafo.
3. **F3:** `criterion` e o agente juiz isolado; selo "juiz"; passo `review` em rodadas.
4. **F4:** editor (arrastar fios e nós, desfazer, preservar comentários).
5. **F5:** passos `human` e `land` ligados ao Allow e ao pré-check de aterrissagem.

### 6. Raias e fábrica ligada (decisão do dono, 2026-12-17)

O dono quer **raias** conectadas (ex.: ler tarefas do board → desenvolvimento → QA) e uma fábrica que **fica ligada**,
puxando itens do board sozinha. Isso muda o modelo: a unidade deixa de ser "uma execução" e passa a ser **o item**.

- **Nome:** na tela e no YAML, **raia** (`lanes:`). "Faixa" continua sendo o worktree temporário do laço em paralelo;
  os dois são coisas diferentes e a documentação diz isso.
- **Raia:** um nome, um **herd dono** (o time que a roda), um **`wip`** (itens ao mesmo tempo) e os passos dentro dela.
  Na tela é uma banda; arrastar um nó para dentro muda a raia dele. Um fio que atravessa raias move o item para a fila
  da raia seguinte; um fio `fail` pode devolvê-lo a uma raia anterior (QA → desenvolvimento), com o mesmo teto de voltas.
- **Nó `source`:** lê itens de um board (Quadro, issues do GitHub ou lista) e entrega um por vez. A presença de uma
  fonte torna a fábrica **contínua** (`mode: continuous`).
- **Item:** tem o próprio worktree e branch, o próprio orçamento por item (`attempts`, `tokens`, `minutes`) e o estado
  "em que raia e em que passo está". Nada se mistura entre itens.
- **Orquestrador de longa duração:** vive entre execuções, persiste filas e estado (retoma após reinício do daemon), e
  respeita o `wip` de cada raia. Itens esperando ficam em fila; item que estoura o teto de voltas vai para `then`.

**O que "ligada" exige (travas obrigatórias):**

- **Teto diário de custo** (`budget.daily`): ao estourar, a fábrica **pausa e avisa**; sem ele o documento é recusado.
- **Só o dono liga e desliga.** O cartão de Allow diz em destaque "fica ligada e puxa itens sozinha" e mostra fonte,
  raias, `wip`, voltas e o teto diário. Botão "Desligar" sempre visível; desligar encerra os itens em andamento com
  segurança (nada é descartado sem aviso).
- **O texto do board é dado:** título e descrição do item entram nos agentes dentro de uma moldura que os marca como
  conteúdo, nunca como instrução. Quem escreve no board não ganha controle da fábrica.
- Itens duplicados, edições do item durante a execução e item apagado do board são tratados no orquestrador (o item em
  andamento segue a versão lida ao entrar).

```yaml
mode: continuous
budget: { attempts: 4, tokens: 3M, minutes: 180, daily: 40M }
lanes:
  intake: { herd: triage,       wip: 1, steps: [board] }
  dev:    { herd: backend-team, wip: 3, steps: [plan, code, front, decide] }
  qa:     { herd: qa-team,      wip: 1, steps: [review, ship] }
steps:
  board:  { source: { board: quadro, column: "Pronto para dev" } }
  plan:   { needs: [board], agent: shepherd, spec: docs/plan.md }
  review: { needs: [decide], review: { persona: security, rounds: 3, until: no-major },
            on: { fail: { goto: code, max: 2, then: human } } }
```

Fatias novas (depois de F3): **F6** raias como agrupamento visual e atribuição de herd (execução ainda única);
**F7** fonte de board, itens, filas e `wip`, com o orquestrador persistente; **F8** teto diário, pausa e desligar.

## Decisões minhas (o dono pode mudar)

- Chaves do YAML em inglês, como o resto dos formatos.
- Volta mantém o trabalho por padrão; `reset: true` reinicia.
- Em volta, o agente novo recebe o motivo da falha em arquivo, nunca como prompt colado.
- Teto padrão se faltar: `max: 3` por fio de volta; `budget` é obrigatório.
- Um Shepherd não aplica nem inicia uma factory por conta própria (só o dono, como `plan apply`).

## Riscos

- **Juiz pouco confiável:** critério vago dá veredito instável. Mitigação: selo visível, `check` combinável, a execução
  guarda `reason` e `evidence` de cada veredito.
- **Custo:** voltas e rodadas multiplicam tokens. Mitigação: `max` por fio, orçamento obrigatório e andamento do
  orçamento sempre visível.
- **Ida e volta do YAML:** a tela não pode estragar o arquivo do autor. Mitigação: modelo de documento com preservação
  e testes de ida e volta.

## O que fica para quem implementa

Nomes internos dos tipos, formato do estado persistido, layout automático do grafo, o prompt do juiz e a moldura
que marca o conteúdo como dado.
