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
- **Limites são do usuário** (2026-12-17): teto por fio de volta, orçamento por item (tentativas, tokens, minutos) e
  teto diário são **opcionais**; vazio = sem limite, e o usuário pode querer um laço que rode até passar. O Collie
  nunca recusa um grafo por falta de limite: avisa na validação e em destaque no cartão de Allow. A única coisa que
  continua obrigatória é o que mantém o grafo bem formado (destinos existentes, caminho até o fim).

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

**Término:** ao carregar, o validador recusa o documento se houver destino inexistente, passo sem caminho para o fim,
`land` inalcançável ou ciclo em `needs`. **Fio de volta sem `max` e `budget` ausente não são recusados**: viram avisos
("o laço roda até passar", "sem orçamento"), porque o limite é escolha do usuário. Se `max`, o orçamento ou o prazo
forem definidos, estourar um deles leva a `then` (padrão `human`) ou encerra a execução. Sem limite, só o usuário
(botão Parar) ou o check/juiz passando encerra o item.

### 4. A tela

Uma aba "Fábrica" com o grafo e o texto lado a lado. **A tela é um editor, não só um visualizador** (pedido do dono em
2026-12-17); a prévia interativa `2026-12-17-factory-graph-preview.html` mostra a interação:

- Paleta de nós (botão direito no fundo, ou soltar um fio no vazio, que já cria o nó ligado) com busca.
- Arrastar de um pino de saída (`done`/`pass`/`fail`) até outro nó cria o fio; o fio `fail` é único por nó, tracejado
  e roteado por baixo do grafo, com `n/max` e teto editável no inspetor.
- Mover nós, mover o fundo, zoom, "Alinhar" (camadas pela ordem dos `needs`), "Ajustar", apagar com Del, desfazer e
  refazer.
- Inspetor por nó e por fio; o YAML é regenerado a cada mudança; lista de problemas clicável (nó sem entrada,
  inalcançável, ciclo em `needs`, decisão sem critério; avisos: volta sem teto, aterrissagem só por juiz, orçamento
  ausente, delegação sem limite).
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

O dono quer **raias** conectadas (ex.: ler tarefas de um sistema de tarefas → desenvolvimento → QA) e uma fábrica que
**fica ligada**, puxando itens sozinha. Isso muda o modelo: a unidade deixa de ser "uma execução" e passa a ser **o item**.

**A fábrica é uma funcionalidade entregue aos usuários do Collie** (2026-12-17), não um fluxo interno do projeto. Nada
nela depende de peças que o produto não entrega: o Quadro de exemplo do repositório **não** é parte do contrato, e a
fonte é um **ingest genérico** (seção 7).

- **Nome:** na tela e no YAML, **raia** (`lanes:`). "Faixa" continua sendo o worktree temporário do laço em paralelo;
  os dois são coisas diferentes e a documentação diz isso.
- **Criar herd no editor, reaproveitando o que existe:** o campo de herd da raia lista os rebanhos disponíveis (salvos
  e do repositório) e tem o botão **"+ Criar herd"** (no inspetor da raia e no assistente). Ele **abre a página "Rebanhos"
  que já existe** (a folha `HerdsSheet` com o `HerdEditorView`: nome do rebanho, terminais, mapa, agente, Pastor,
  regras, contexto, prompt inicial, e o arquivo YAML lado a lado, com "Salvar rebanho"), sem formulário novo. Ao salvar, a folha fecha pelo `onClose(saved:)` que ela já tem, a lista é
  relida e a raia passa a usar o herd salvo (guardado onde o `HerdStore` já guarda). A fábrica só precisa de dois
  pontos de contato: abrir a folha (novo ou editando um existente) e receber o id salvo. Herd inexistente na raia
  vira aviso. Na prévia a página é uma réplica da tela real, feita a partir de uma captura (não é o código do app).
- **Raia:** um nome, um **herd dono** (o time que a roda), um **`wip`** (itens ao mesmo tempo) e os passos dentro dela.
  Na tela é uma banda; arrastar um nó para dentro muda a raia dele. Um fio que atravessa raias move o item para a fila
  da raia seguinte; um fio `fail` pode devolvê-lo a uma raia anterior (QA → desenvolvimento), com o mesmo teto de voltas.
- **Nó `source`:** lê itens de um sistema de tarefas, por um provedor (seção 7), e entrega um por vez. A presença de
  uma fonte torna a fábrica **contínua** (`mode: continuous`).
- **Item:** tem o próprio worktree e branch, o próprio orçamento por item (`attempts`, `tokens`, `minutes`) e o estado
  "em que raia e em que passo está". Nada se mistura entre itens.
- **Orquestrador de longa duração:** vive entre execuções, persiste filas e estado (retoma após reinício do daemon), e
  respeita o `wip` de cada raia. Itens esperando ficam em fila; item que estoura o teto de voltas vai para `then`.

**O que "ligada" exige:**

- **Teto diário de custo** (`budget.daily`) é **opcional**, escolha do usuário: se definido, ao estourar a fábrica
  **pausa e avisa**. Sem ele a fábrica gasta até ser desligada; a validação avisa e o cartão de Allow mostra
  "sem limite de gasto" em vermelho. (Recomendado, não imposto.)
- **Só o dono liga e desliga.** O cartão de Allow diz em destaque "fica ligada e puxa itens sozinha" e mostra fonte,
  raias, `wip`, voltas e o teto diário. Botão "Desligar" sempre visível; desligar encerra os itens em andamento com
  segurança (nada é descartado sem aviso).
- **O texto do item é dado:** título e descrição entram nos agentes como **arquivo** (`item.md`) numa moldura que os
  marca como conteúdo, nunca como instrução. Quem escreve na fonte não ganha controle da fábrica.
- Itens duplicados, edições do item durante a execução e item apagado na fonte são tratados no orquestrador (o item em
  andamento segue a versão lida ao entrar; `on-edit: ignore | note | restart`, padrão `note`).

```yaml
mode: continuous
budget: { attempts: 4, tokens: 3M, minutes: 180, daily: 40M }
lanes:
  intake: { herd: triage,       wip: 1, steps: [intake], status: { enter: claimed } }
  dev:    { herd: backend-team, wip: 3, steps: [plan, build, decide],
            status: { enter: in-progress, done: in-review, fail: rework } }
  qa:     { herd: qa-team,      wip: 1, steps: [review, ship], status: { enter: in-review, done: done, fail: rework } }
steps:
  intake: { source: { provider: github, query: "label:ready-for-dev", accept: { authors: [maintainer-a, maintainer-b] } } }
  plan:   { needs: [intake], agent: shepherd, spec: docs/plan-prompt.md, produces: plan.json,
            delegate: { workers: 3, agents: [sonnet] } }
  build:  { needs: [plan], expand: { from: plan.json, agent: backend, max: 6 },
            delegate: { workers: 2, agents: [sonnet, haiku] } }
  review: { needs: [decide], review: { persona: security, rounds: 3, until: no-major },
            on: { fail: { goto: build, max: 2, then: human } } }
```

### 7. Ingestão genérica de tarefas (a fonte e o retorno de status)

A fonte é um **contrato**, não uma integração fixa. Um provedor implementa estas operações:

| Operação | O que faz |
|---|---|
| `discover()` | descreve o que o provedor tem: status, rótulos/colunas, campos e capacidades (o que ele aceita escrever) |
| `list(query)` | devolve itens novos ou atualizados que casam com o filtro |
| `claim(item)` | reivindica o item (evita rodar duas vezes) |
| `report(item, evento)` | comunica o andamento (status, comentário, evidência) |
| `close(item, resultado)` | encerra o item na origem |

**Item normalizado** (versionado): `id` (do provedor), `title`, `body`, `labels[]`, `url`, `author`, `version`,
`fields{}`. O motor só conhece esse formato; nunca o do sistema de origem.

**Provedores previstos:**

- `github`: issues e Projects, por `gh` ou token. A descoberta lê rótulos e colunas do repositório.
- `command`: o usuário informa comandos (`discover`, `list`, `claim`, `report`, `close`) que falam JSON; serve
  **qualquer** sistema que tenha um CLI ou script. É a porta universal. **Descoberta:** `discover` é um comando que
  imprime um JSON `{ statuses, labels, fields, capabilities }`; sem ele o provedor funciona, mas o editor não valida
  status nem filtros (aviso na validação).
- `mcp`: usa as ferramentas de um servidor MCP já configurado no Collie (Linear, Jira, Notion…). **Descoberta
  automática:** o Collie lê `tools/list` do servidor e o editor sugere o mapeamento `list/claim/report/close` a partir
  dos nomes e dos schemas; o usuário confirma. Só as ferramentas mapeadas podem ser chamadas; o resultado é dado, nunca
  instrução; as credenciais ficam na configuração do servidor MCP.
- `folder`: arquivos `.md` numa pasta do repo, para quem não tem sistema nenhum.
- O Quadro do repositório pode ser um exemplo de `command`; não é dependência.

**Descoberta no editor:** o botão "Descobrir" do nó `source` chama `discover()` e guarda o resultado. Com ele, os
campos `status: { enter, done, fail }` das raias passam a oferecer os status reais da origem, e um status que não
existe vira aviso (por exemplo `in-reveiw`). O cartão de Allow lista o que foi descoberto. Também ajuda a descobrir o
que há na máquina: o editor propõe provedores a partir dos CLIs conhecidos no `PATH` (`gh`, `glab`, `jira`, `linear`) e
dos servidores MCP já configurados no Collie.

```yaml
intake:
  source:
    provider: mcp
    server: linear
    tools: { list: list_issues, claim: update_issue, report: create_comment, close: close_issue }
    query: "team:ENG state:Ready"
    accept: { authors: [maintainer-a] }
```

Um provedor pode ser **só de leitura** (sem `report`/`close`): nesse caso o motor guarda o próprio estado e o painel
mostra o andamento, sem escrever na origem.

**Status comunicado pelo motor, não pelo agente.** O motor emite eventos neutros: `claimed`, `entered(raia)`,
`step.passed`, `step.failed`, `lane.passed`, `lane.failed`, `blocked`, `done`, `failed`. Cada raia traduz isso em
palavras do sistema de origem com `status: { enter, done, fail }` (um rótulo no GitHub, uma coluna, um campo), e o
provedor aplica. "Resolvido" só existe quando o check ou o juiz do grafo passou; o agente dizer "terminei" não vale.
O agente tem um canal restrito ao próprio item, `collie item note | block | ask`: deixa comentário, manda o item ao
humano ou pergunta; nenhum deles encerra o item nem dispensa um check.

**Segurança da ingestão (genérica, vale para todo provedor):**

- `accept` é avaliado **pelo motor** sobre o item normalizado (`authors`, `labels`): quem não está na lista é ignorado.
  Um provedor que não informa o autor exige `accept: { unverified: true }`, que aparece em vermelho no cartão de Allow.
- Tamanho máximo do corpo e dos campos; dados do provedor nunca viram instrução.
- Os comandos do provedor `command` rodam no sandbox e são listados no cartão de Allow.
- Credenciais ficam nas configurações do Collie, nunca no YAML.

### 8. Delegação (o limite é do usuário)

Delegar é o núcleo do Collie, e na fábrica **quem fixa os limites é o usuário**, no editor; o Collie não impõe teto.

- **Por passo:** `delegate: { workers: N | unlimited, agents: [...] }` no inspetor de uma tarefa ou de um `expand`.
  Vazio = o agente não delega. `agents` restringe presets/modelos que os workers podem usar (vazio = quaisquer).
- **Terminais:** por padrão, efêmeros por passo (agente novo do herd da raia, descartado no fim, como o laço faz hoje);
  um herd com Pastor fixo por raia também é possível, e a delegação passa por ele.
- **O que o Collie garante mesmo sem teto de quantidade:** os workers ficam dentro do `scope` do passo, só usam os
  `agents` permitidos, rodam no sandbox, e o gasto deles conta no orçamento do item e no teto diário.
- **Visibilidade, não trava:** o cartão de Allow mostra a conta do pior caso (soma, por raia, de
  `wip × (1 + workers)`, e o máximo de subtarefas do `expand`) e marca em vermelho "sem teto" quando há `unlimited`.
- Um `max-terminals` global é **opcional**, escolhido pelo usuário (recomendado quando a máquina é a única fonte de
  capacidade, para não repetir a carga de várias compilações frias ao mesmo tempo).
- Esta delegação é a da fábrica, concedida pelo Allow do dono ao ligar; ela não passa pelos limites fixos de
  `summon --shepherd` (profundidade 2, 6 terminais), que continuam valendo para o uso manual.

### 9. Planejamento dinâmico (`expand`)

- **Plano como artefato por item:** um passo `produces: plan.json` lê `item.md` e escreve o plano dentro do worktree do
  item; os passos seguintes o leem. A spec do passo é o **modelo do prompt do planejador**, não o plano.
- **Nó `expand`:** lê `plan.json` (formato fixo: `[{ id, title, spec, scope, needs?, agent? }]`), **valida** e o motor
  cria um passo de tarefa por subtarefa, no mesmo herd da raia, respeitando `needs` entre elas e rodando em paralelo as
  independentes. Depois que todas passam, o fluxo segue para o passo seguinte do grafo.
- **Curingas:** `from` (no `expand`) e `produces` (na tarefa) aceitam curinga (`*` e `?`, sem `**`), por exemplo
  `plan-*.json`, para vários planejadores ou vários arquivos de plano. O motor lê todos os arquivos que combinam,
  **dentro da pasta da tarefa**, em ordem alfabética, valida cada um e junta as subtarefas; os `id` precisam ser únicos
  entre os arquivos (repetido = falha). Nenhum arquivo combinando = o `expand` falha e segue o `on.fail`. O caminho é
  sempre relativo: começar com `/` ou conter `..` é erro de validação, e o curinga nunca sai da pasta da tarefa. A
  validação avisa quando nenhuma ação anterior escreve um arquivo que combine com o `from`. O `max` de subtarefas vale
  para o total, somando os arquivos.
- **Invariantes (não são tetos de quantidade):** a subtarefa só pode ser tarefa (nunca `land`, `human` nem fio de volta),
  seu `scope` precisa caber no `scope` do passo, e seu agente precisa estar em `agents`. Fora do formato, o `expand`
  falha e segue o `on.fail`. `max` é um limite que **o usuário** escolhe (vazio = sem limite, com aviso na validação).
- Voltar a um `expand` (por exemplo, falha na revisão) refaz o plano ou reaproveita o anterior, conforme `reset`.

### 10. Criação guiada (o caminho fácil; o grafo é o caminho avançado)

O primeiro contato não pode exigir que o usuário entenda grafo, `needs`, `wip` ou `steps`. A criação tem **duas
portas para o mesmo arquivo**: o **assistente** (simples, linear) e o **editor visual** (completo, qualquer grafo).
O assistente grava o mesmo `factory.yaml`; "Abrir no editor visual" está sempre à mão.

**Vocabulário da tela** (o YAML mantém os termos técnicos):

| Na tela | No arquivo | Em uma frase |
|---|---|---|
| Etapa | `lanes` (raia) | uma fase do processo, como Desenvolvimento ou QA |
| Time | `herd` | os terminais que executam a etapa (a página Rebanhos que já existe) |
| Tarefas ao mesmo tempo | `wip` | quantas tarefas passam pela etapa juntas; as outras esperam na fila |
| Ação | nó (`task`, `expand`, `decide`, `review`, `human`, `land`) | o que acontece na etapa, em ordem |
| Se não passar | `on.fail` | voltar a uma ação anterior (quantas vezes, ou sem limite) ou chamar o usuário |

**Quatro telas, nesta ordem:**

1. **Começar:** nome e modelo (Features, Correção de bugs, Em branco). O modelo já vem com valores de exemplo, para o
   usuário ver um fluxo completo e trocar o que for dele.
2. **De onde vêm as tarefas:** provedor (GitHub, Comando, MCP, Pasta), filtro, quem pode criar tarefas e "Descobrir".
3. **Etapas:** uma lista de cartões. Cada etapa responde às mesmas perguntas: nome, **time** (com "+ Criar time", que
   abre a página Rebanhos), **quantas tarefas ao mesmo tempo**, e a lista de **ações** em ordem. Cada ação é uma frase
   que se abre para editar: *Fazer* (agente, o que fazer, comando de prova, delegação), *Dividir* (plano em
   subtarefas), *Conferir* (comando e/ou critério em texto), *Revisar*, *Sua aprovação*, *Entregar*. Conferir e
   Revisar têm o bloco **Se não passar**. "Avisar a fonte do andamento" fica recolhido em cada etapa.
4. **Limites e ligar:** resumo em frases, terminais no pior caso, limites opcionais (vazio = sem limite), avisos e
   os botões "Abrir no editor visual" e "Ligar fábrica…".

À direita, em todas as telas, **"Seu fluxo"** desenha a fábrica em tempo real (entrada, etapas, ações e as voltas) e
os avisos; o YAML fica recolhido ("Ver o arquivo").

**Limite honesto do assistente:** só edita fluxos **em sequência** (cada ação leva a uma próxima, com voltas
para trás). Se o arquivo tem ramificações (o editor visual permite), o assistente avisa e oferece abrir o editor.
Mover ou apagar uma ação religa a sequência sozinho; a "Entregar" fica sempre por último e pertence à última etapa.
Nomes de ação e de etapa só aceitam `a-z`, números, hífen e sublinhado (são as chaves do arquivo).

Fatias novas (depois de F3): **F6** raias como agrupamento visual e herd dono (execução ainda única); **F7** contrato de
ingestão (com `discover`) e os provedores `github`, `command` e `mcp`, itens, filas, `wip` e eventos de status, sobre o
orquestrador persistente; **F8** teto diário, pausa e desligar; **F9** delegação configurável por passo e `expand`;
**F10** provedor `folder`.

## Decisões minhas (o dono pode mudar)

- Chaves do YAML em inglês, como o resto dos formatos.
- Volta mantém o trabalho por padrão; `reset: true` reinicia.
- Em volta, o agente novo recebe o motivo da falha em arquivo, nunca como prompt colado.
- Um fio de volta novo no editor nasce com `max: 3` como sugestão; o usuário pode apagar (sem limite). Não há teto
  implícito em execução. `budget` é opcional.
- Tokens por item só valem se o agente reporta uso; quando não reporta, o editor avisa que aquele limite não se aplica.
- Um Shepherd não aplica nem inicia uma factory por conta própria (só o dono, como `plan apply`).

## Riscos

- **Juiz pouco confiável:** critério vago dá veredito instável. Mitigação: selo visível, `check` combinável, a execução
  guarda `reason` e `evidence` de cada veredito.
- **Custo:** voltas e rodadas multiplicam tokens. Mitigação (sem impor): `max` por fio e orçamento disponíveis
  no editor, avisos em destaque quando ausentes, andamento do gasto sempre visível e botão Parar.
- **Ida e volta do YAML:** a tela não pode estragar o arquivo do autor. Mitigação: modelo de documento com preservação
  e testes de ida e volta.

## O que fica para quem implementa

Nomes internos dos tipos, formato do estado persistido, layout automático do grafo, o prompt do juiz e a moldura
que marca o conteúdo como dado.
