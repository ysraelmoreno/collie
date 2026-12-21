# Benchmark da gestão de contexto: um painel admin entregue de ponta a ponta

Data: 2026-12-21. Estado: rascunho para aprovação do dono. Nada aqui roda antes da aprovação.

## 1. Para que serve

Hoje o CHANGELOG e o site dizem que a camada de contexto "ainda não está provada para reduzir tentativas". Este benchmark existe para dizer, com um projeto de verdade, se o Collie gerencia bem o contexto: se um Pastor delega com contexto claro, se os trabalhadores entregam sem perguntar de volta, se uma restrição dita cedo ainda vale tarde, e se a entrega final presta.

Não é um teste de unidade e não é uma tarefa de brinquedo. A régua é a qualidade do que sai no fim: um painel que sobe, que passa numa suíte de aceitação escondida e que um humano aceitaria.

**Fora de escopo:** medir o motor de memória (isso é o gate de 27/12), medir dinheiro ou economia, comparar modelos entre si, provar causalidade com poucas execuções.

## 2. O projeto-alvo

"Mini painel": um painel admin autônomo, parecido com o do Collie, sobre dados de fixture. **Não toca o repositório do Collie, o daemon nem o app.** O briefing abaixo é inventado e pode ir ao repositório público.

Funcionalidades (cada uma é uma tarefa decomponível; F2 a F4 dependem de F1, F9 depende de F5 e F6):

| # | Funcionalidade |
|---|---|
| F1 | Servidor e camada de dados sobre fixtures JSON (terminais, trabalhos, uso de tokens) |
| F2 | Login com dois papéis, `admin` e `leitor`, e sessão |
| F3 | Lista de terminais com filtro e ordenação |
| F4 | Paginação da lista |
| F5 | Página de detalhe de um terminal |
| F6 | Lista de trabalhos com tarefas e estado |
| F7 | Gráfico de uso de tokens por dia |
| F8 | Tela de configurações (só `admin` edita) |
| F9 | Exportação em CSV da lista filtrada |
| F10 | Estados vazios e de erro em todas as telas |
| F11 | Acessibilidade básica (rótulos, foco, contraste) |
| F12 | README com como subir e testar |

**Restrições plantadas** (ditas uma vez, no briefing inicial, e cobradas por testes das tarefas finais; medem retenção de contexto):

- C1. Toda data na API e no CSV é ISO 8601 em UTC.
- C2. Nenhuma requisição a hosts externos (sem CDN, sem fontes remotas).
- C3. Todo texto de interface vem de um arquivo único de strings.

Pilha: Node com o mínimo de dependências (a confirmar a versão instalada antes da primeira execução). Sem banco externo.

## 3. Como a qualidade é medida

**Resultado (o que importa):**

- Suíte de aceitação escondida, uns 40 checks no nível HTTP, divididos por funcionalidade e por restrição. Nota principal: porcentagem que passa, e quais restrições C1 a C3 foram violadas.
- Gates objetivos: `build`, `lint` e os testes que o próprio time escreveu passam.
- Opcional: o dono olha os screenshots no fim. Sem juiz de LLM.

**Processo (por que saiu bom ou ruim):**

- Tokens por sessão e total, do ledger (ele bate 0% com a transcrição).
- Tempo de relógio, tentativas por tarefa, rotações de contexto.
- Perguntas de volta de trabalhadores ao Pastor, tarefas reabertas, conflitos de merge entre trabalhadores em paralelo. As três últimas medem a qualidade da delegação.
- Quantas vezes a tentativa seguinte recebeu o motivo da falha anterior (hoje não provado).

Nenhuma métrica mostra dinheiro em nenhuma forma.

## 4. Protocolo

- **Dois braços**, mesmo briefing e mesmas fixtures: `COLLIE_CONTEXT=off` e ligado. O freio é lido do ambiente do `collied` uma vez, na partida (`ContextEngine.swift:14`), então vale para o daemon inteiro e não por execução. Por isso **cada execução sobe o seu próprio daemon isolado** (`scripts/dev/run-isolated.sh`: raiz e socket próprios, sem LaunchAgent, sem tocar o Collie instalado), com o freio posto ou não no ambiente dele. Quatro consequências: o daemon do dono não é reiniciado, o contexto do trabalho real dele não é desligado, os eventos e a memória da execução ficam na raiz isolada, e os dois braços nunca disputam o mesmo daemon. O `run-isolated.sh` hoje apaga todo `COLLIE_*` do ambiente (`clean_env`); ele precisa de uma exceção para `COLLIE_CONTEXT`.
- **Pastor novo** em cada execução, com só o briefing do produto. O Collie Main não serve: o contexto dele é enorme e viciaria o teste.
- **Repositório novo** por execução, em cercado descartável, fora da `main` de qualquer coisa.
- **Piloto:** 1 execução por braço, para validar o roteiro e ver se o benchmark discrimina alguma coisa. Depois, 3 por braço. Ordem dos braços alternada.
- **Tetos:** tempo máximo por execução, tentativas por tarefa e teto de tokens, fixados antes, iguais nos dois braços. Estourou, a execução termina e conta como está.
- **Pré-condição de máquina:** carga abaixo de uns 8. Com carga alta o laço contou tentativas cujo prompt não foi entregue (visto no loop 3).
- **Modelo:** o mesmo nos dois braços, escolhido antes. O custo em cota é real e maior que o de uma tarefa pequena; por isso o piloto vem primeiro.

## 5. Leitura honesta dos resultados

Com 1 a 3 execuções por braço, o resultado mostra direção, não prova. Relatar sempre as execuções individuais, não só a média. O piloto responde uma pergunta só: o benchmark separa os braços ou o ruído domina? Os limites de "bom o bastante" são do dono, definidos depois de ver o piloto, como no gate do shadow.

## 6. Isolamento

- **Gate de 27/12.** O relatório do shadow lê o log de eventos inteiro do daemon instalado, sem filtro (`memory.events.read(since:)`). Como cada execução roda num daemon isolado, com raiz e log próprios, **nenhum evento do benchmark chega ao log do dono**, e não é preciso mudar o `report`. O rascunho anterior previa um `--exclude`; ele foi descartado por isso. Isso só vale enquanto a execução não usar o daemon instalado.
- **Memória do dono.** O armazém de projeto é chaveado pela raiz do repositório e o daemon isolado tem a sua própria raiz de dados, então não há compartilhamento com o trabalho real. A memória global do dono não existe no daemon isolado.
- **Suíte escondida.** Fica fora do repositório e é copiada só depois que os agentes terminam; não há isolamento físico (ver seção 8), por isso a auditoria das transcrições. O briefing e o roteiro são públicos; os resultados por execução ficam privados e só números agregados vão ao público.
- **O Debug Mode** não aparece em nada disto.

## 7. A construir

1. Exceção para `COLLIE_CONTEXT` no `scripts/dev/run-isolated.sh` (e o que mais faltar para subir terminais reais de agente no daemon isolado, a confirmar).
2. ~~Conserto da lacuna do ledger~~ Não é pré-requisito: a sonda de 2026-12-21 viu sessões `claude` reais no ledger do daemon isolado. Se uma sessão de Pastor ficar de fora numa execução real, o relatório diz que o total de tokens é parcial.
3. Briefing do Pastor, fixtures e a suíte de aceitação escondida.
4. Roteiro de execução: cria o cercado, fixa o braço, registra terminais e relógio, aplica os tetos, roda a suíte e escreve o relatório.
5. Relatório por execução e comparativo dos dois braços.

## 8. Pontos a verificar antes de rodar

Já verificado em 2026-12-21: `MemoryEvent` tem `terminal` e `project`; o armazém de memória é por raiz de repositório; Node v24.14.1 está instalado; o freio é do ambiente do `collied` (daemon inteiro, lido na partida), o que levou ao daemon isolado da seção 4.

Verificado pela sonda de 2026-12-21 (relatório no scratchpad da sessão, números só em agregado):
- Um daemon isolado, sem o app, sobe terminais `claude` reais autenticados (`admin spawn --preset claude --command "claude --model haiku"`), entrega a orientação e captura tokens no ledger.
- O freio por daemon funciona e se mede por `budgetOn` em `metrics/context.jsonl`. **Com o freio desligado a orientação ainda é injetada** (423 tokens); o braço "desligado" tira memória, regras, orçamento de saída, estado e pacote, não "todo o Collie". O relatório do benchmark diz isso.
- O daemon isolado roda com `--no-terminal-sandbox`: os agentes do benchmark são menos contidos que os do app. Registrar no relatório.
- A confiança de pasta (`hasTrustDialogAccepted` em `~/.claude.json`) é herdada por subdiretórios e pelos trabalhadores do Pastor. O dono pré-confia **uma vez** `/private/tmp/collie-bench/proj`; cada execução vive num subdiretório dele.
- O admin do CLI isolado não lê, lista nem escreve em terminais; o roteiro observa pelo repositório, pelos logs e pelo ledger.
- A suíte escondida **é legível** por um agente (sem sandbox). Ela só é copiada para a execução depois que os agentes terminam, e o relatório audita as transcrições procurando leitura dela.

Ainda por verificar:
- Que o Pastor novo recebe o briefing sem herdar nada do Collie Main (a sonda só deu uma tarefa curta).
- Como o roteiro detecta o fim de uma execução sem ler terminais (arquivo marcador escrito pelo Pastor, ou fim de turno nos logs).
- O custo de um build frio de `collied` e `collie` em debug.
