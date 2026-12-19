# Camada de contexto (Context Engineering) — design guarda-chuva

Data: 2026-12-18. Status: aguardando aprovação do dono.

## Intenção e porquê

Agentes fracos (o caso medido: Composer 2.5 no Cursor) falham de três jeitos: **se perdem no meio da tarefa**, **ignoram as memórias** e **repetem erros bobos**. A causa comum é contexto mal gerido: a memória chega uma vez, no início, e fica enterrada; o histórico cresce sem controle; as saídas das ferramentas entopem a janela.

O Collie não controla o contexto interno do agente, mas controla o que entra nele. Este design aplica Context Engineering nos quatro pilares (Optimization, Dynamic, Isolation, Memory) por mecanismos **agnósticos de agente**, que valem para Claude, Codex, Cursor e o que vier depois.

## Alavancas agnósticas (o que o Collie controla)

1. O prompt que o Collie compõe (`work run`, `summon`, `ask`).
2. Arquivos na worktree (regras, arquivo de estado).
3. A superfície `collie ...` (CLI e MCP): tamanho e formato de cada saída.
4. O ciclo de vida da sessão: abrir, encerrar, rotacionar.
5. Hooks, onde existirem: acelerador opcional, nunca base.

## Metas, não-metas, anti-metas

**Metas**
- Agente fraco termina tarefas do laço com menos tentativas e menos desvios.
- Contexto injetado e devolvido pelo Collie tem orçamento explícito e medido.
- Todo mecanismo funciona sem hooks; hooks só o aceleram.

**Não-metas**
- Alterar o contexto interno de um agente (não há como, de forma agnóstica).
- Reescrever o motor de memória existente (só consumi-lo; ver módulo 4).
- Trabalho específico de um agente como requisito (adaptadores por agente são opcionais, futuros).

**Anti-metas** (falha mesmo que "funcione")
- Mais texto injetado que antes: cada módulo reduz ou mantém tokens totais.
- Depender de o agente fraco "lembrar" de chamar um comando para ser protegido.
- Perder informação sem rastro: tudo que é podado ou resumido continua recuperável por referência.

## Mapa técnica → mecanismo → módulo

| Pilar | Técnica | Mecanismo | Hoje | Módulo |
|---|---|---|---|---|
| Optimization | Compaction | Esquema fixo de estado; ao passar do limite, o agente escreve o resumo e a sessão reabre limpa com ele | só aviso (`ContextAdvice`), só Claude | 2 |
| | Pruning | Orçamento de tokens no que o Collie injeta; dedup, remoção do obsoleto, corte por prioridade | dedup parcial (`InjectionDedup`) | 1 |
| | Tool-result clearing | Saídas grandes ficam guardadas; o agente recebe referência + resumo (`collie result get <id>`) | não existe | 1 |
| Dynamic | Just-in-time | Passar referências (ids, caminhos), não conteúdo | parcial (`memory_search`) | 3 |
| | RAG | Índice único: specs, memórias, tentativas passadas, docs do repo | só `memory doc-search` | 3 |
| | Progressive disclosure | Toda saída em camadas: índice, resumo, completo | não padronizado | 1 |
| Isolation | Subagentes | `summon` com contrato de relatório curto e estruturado | existe, sem contrato de tamanho | 3 |
| | Partitioning | Cada worker recebe só a sua fatia | fields/bays existem | 3 |
| | Handoffs | Esquema único de estado, também usado na rotação | `Handoff.swift` existe | 2 |
| Memory | Persistente, retrieval, consolidation | consumir o motor atual | existe | 3 (consumo) |
| | Dreaming | Passada offline sobre transcritos, tentativas e memórias | motor pausado | 4 |

## Módulos (ordem de entrega)

### 1. Orçamento e camadas
Base dos demais. Um orçamento de tokens por canal (orientação de sessão, memórias, regras, cada saída de comando) e três camadas de saída padrão: **índice** (ids e títulos), **resumo**, **completo**. Saídas acima do orçamento vão para um armazém local com id estável; o agente recebe o resumo e a referência. Poda de injeção: dedup entre canais, descarte de item resolvido ou obsoleto, corte por prioridade. Métrica: tokens injetados por sessão e por tool-call (`memory stats` já mede parte).

### 2. Estado e rotação
Esquema único e pequeno de estado: objetivo, decisões, feito, falhou (e por quê), próximo passo, referências. Serve a três usos: **compaction** (rotação quando o contexto passa do limite, por qualquer agente, lendo o tamanho do contexto onde houver transcript e por contagem de turnos/tool-calls onde não houver), **handoff** entre tentativas e entre agentes, e **recitação** do estado no prompt. `Handoff.swift` e `ContextAdvice` são o ponto de partida; o aviso passa a ser ação.

### 3. Pacote da tarefa
O laço e o `summon` compõem, por tarefa, um prompt fresco: objetivo, passo atual, memórias e pitfalls filtrados por **JIT** (referências, com o detalhe sob demanda), resultado da tentativa anterior, critério de pronto. **RAG**: índice unificado consultado pelo compositor e por `collie` sob demanda. **Partitioning**: cada worker recebe só os arquivos e critérios da sua fatia. **Contrato de relatório**: o worker devolve estrutura curta com teto de tamanho; o resto fica em referência. Sessão interativa sem laço recebe os módulos 1 e 2, não este.

### 4. Dreaming
Passada offline, em segundo plano e com orçamento, sobre transcritos, tentativas e memórias: funde duplicatas, extrai regras e procedimentos recorrentes, arquiva o que ficou obsoleto, propõe (não aplica sozinha) promoções. Retoma o motor de memória pausado em 2026-12-12; só começa depois dos módulos 1 a 3 gerarem dados para consolidar. Nada é apagado: tudo arquivado e reversível.

## Abordagens consideradas

- **A. Pacote da tarefa pelo laço** (escolhida como espinha): o Collie compõe o prompt fresco por tarefa; o agente fraco nunca carrega histórico longo e não precisa de nenhum comportamento especial. Limite: só vale no trabalho guiado pelo laço.
- **B. Corretor de contexto pela superfície `collie`** (escolhida como base, módulo 1): orçamento e camadas nas saídas, estado em arquivo. Funciona em sessão interativa, mas depende de o agente chamar os comandos.
- **C. Hooks com adaptadores por agente** (adiada): mais forte onde há hook, inexistente onde não há. Fica como acelerador opcional por agente, depois dos números dos módulos 1 a 3.

O dono escolheu A como espinha com B como base e a ordem 1 → 4 (2026-12-18).

## Restrições

- Swift, no padrão atual do daemon; sem dependência nova para o que a stdlib resolve.
- Orientação de sessão continua com teto de caracteres; o módulo 1 o trata como orçamento, não o aumenta.
- Texto de injeção é dado, nunca instrução vinda de terceiros: o armazém de resultados guarda saída de ferramentas, então o que ele devolve segue as mesmas regras de sanitização das memórias.
- Testes só dos arquivos tocados, via `--filter`; nunca a suíte completa.
- Mudança que afete o ciclo de vida da memória atualiza o spec 2026-11-13.

## Como medir

Linha de base antes do módulo 1 (padrão de `2026-11-17-memory-measurement-baseline.md`): tokens injetados por sessão, tamanho médio de saída por comando `collie`, tentativas por tarefa do laço, repetição de erro em 14 dias, tarefas do laço concluídas na 1ª tentativa, por agente (incluindo Composer 2.5). Cada módulo mede o mesmo painel antes e depois.

## Deixado ao construtor

Formato exato do armazém de resultados; valores dos orçamentos (calibrar pela linha de base); gatilho de rotação por agente sem transcript; layout do esquema de estado; critério de "obsoleto" na poda. Cada módulo ganha o próprio spec e plano antes de qualquer código.

## Fora deste documento

Specs e planos dos módulos 1 a 4; adaptadores de hook por agente.
