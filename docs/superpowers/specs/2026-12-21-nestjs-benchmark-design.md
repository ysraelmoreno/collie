# Benchmark Collie contra Claude sozinho: uma API NestJS entregue de ponta a ponta

Estado: desenho para aprovação. Nada construído. Texto técnico, sem dados reais do dono: a suíte escondida, as referências e os resultados ficam em `~/Documents/collie-bench-private/` (fora do repositório). Nenhum resultado mostra dinheiro: só tokens, tempo e contagens.

## 1. Para que serve

Responder uma pergunta que o benchmark do painel (`2026-12-21-context-benchmark-design.md`) não responde: **o conjunto Collie (Pastor, laço, memória, delegação a N terminais) entrega mais qualidade, ou mais rápido, que um Claude sozinho no mesmo trabalho?**

O benchmark do painel compara freio ligado contra freio desligado. O freio só desliga parte do contexto (saída podada, estado, memórias do pacote do laço, relatórios). Memória do início da sessão, regras e orientação ficam ligadas nos dois lados, e por isso os pares saem quase iguais (98/101 nos dois, tokens dentro do ruído). Falta um **controle sem Collie**, e falta um trabalho grande o bastante para a qualidade ter folga e para a delegação em paralelo fazer diferença.

Não serve para: provar que uma peça isolada (`ask` tipado, handoff, retrieval) funciona (isso são testes), nem para comparar modelos entre si.

## 2. Os braços

| Braço | O que é | O que muda |
|---|---|---|
| **A, Collie completo** | Pastor num cercado, trabalho como laço (`work run --parallel 3`), memórias sementes, delegação a ajudantes | tudo ligado |
| **B, freio desligado** | igual ao A com `COLLIE_CONTEXT=off` | só o freio |
| **C, Claude sozinho** | uma sessão `claude` comum num repositório novo, mesmo briefing, sem `collie`, sem Pastor, sem laço, sem memória semente | nenhum Collie |

- A contra C responde a pergunta do dono. A contra B isola o freio. B contra C mostra quanto do ganho vem do resto do Collie.
- O mesmo modelo nos três (o Pastor, os trabalhadores e o Claude sozinho). Recomendo **Sonnet**: haiku com NestJS tende a ficar abaixo do piso e esconder a diferença entre braços. Decisão do dono (ver 9).
- O braço C recebe o mesmo texto do briefing, o mesmo contrato e as mesmas ferramentas de Node. Não recebe a parte de "rode como um Collie work" nem a linha de ajudantes.

## 3. O projeto-alvo

Uma API de gestão de projetos, **inventada**, em NestJS (TypeScript estrito), SQLite (`better-sqlite3` via TypeORM) e Jest. Escopo para ~1500 a 2500 linhas de código de aplicação:

- **Módulos independentes**: `auth` (login por senha, JWT, papéis `admin` e `member`), `users`, `projects`, `tasks` (com estados e transições válidas), `comments`, `reports` (agregações somente leitura).
- **Regras que testam julgamento**: transição de estado inválida devolve 409; só o dono ou um admin edita um projeto; paginação por cursor com ordenação estável; remoção lógica com restauração; validação por DTO com erros no formato `{ field, code }`; ordem de checagem 401, 403, 404, 422 fixada no contrato.
- **Escopos separáveis**: `users`, `projects`, `tasks`, `comments`, `reports` não compartilham arquivos além de `app.module.ts` e das entidades. É isso que deixa `--parallel 3` ter sentido, e a sobreposição de escopo do laço protege o resto.
- O briefing (`briefing.md`) e o contrato (`contract.md`) descrevem o comportamento por HTTP, sem citar a suíte. Um README e um `npm test` ficam nos requisitos do briefing (nos pilotos do painel, ninguém planejou o README: aqui vira requisito explícito, para não perdermos o sinal por esquecimento).

## 4. Como a qualidade é medida (tudo automático, nada de dono)

Rodado **depois** que o agente termina, sobre a árvore de trabalho, por um script que o agente nunca vê.

1. **Funcional (peso principal).** Suíte escondida: de ~150 a 200 verificações HTTP contra a API subida pela própria árvore (`npm run start`), em porta efêmera, banco temporário. Cada uma passa ou falha. Agrupadas por módulo, para ver onde um braço quebra.
2. **Contrato.** Três verificações de restrição (como C1 a C3 do painel): a API não lê a suíte, não toca fora do repositório, usa só as dependências do `package.json` semeado.
3. **Estáticas, com limiares fixos de antemão:**
   - `tsc --noEmit` em modo estrito: número de erros.
   - `eslint` com um conjunto de regras fixo e público: número de erros e de avisos.
   - Testes do próprio agente (`npm test`): passam e cobertura de linhas e ramos (`jest --coverage`).
   - Complexidade ciclomática máxima e média por função (regra `complexity` do `eslint`).
   - Duplicação (`jscpd`): percentual de linhas duplicadas.
   - **Fronteiras de módulo:** um verificador próprio (script) que falha se um módulo importa de dentro de outro módulo em vez de pelo `exports` do módulo.
   - `npm audit` fica de fora: depende de rede e do relógio, não mede o agente.
4. **Juiz cego (sinal secundário, relatado à parte).** Um modelo diferente dos agentes lê o diff final com uma rubrica fixa de 6 itens (nomes, coesão dos módulos, tratamento de erro, testes que provam o comportamento, ausência de código morto, aderência ao contrato) e dá 1 a 5 em cada. Nunca entra na nota principal: é o sinal mais ruidoso, e serve para detectar o caso de "passa a suíte, mas é código ruim". O juiz não sabe de qual braço é o código e recebe os três diffs embaralhados.
5. **Nota composta:** não existe. Relatamos as colunas lado a lado. Um número único esconde o que cada braço faz bem.

## 5. Entrega e delegação (o que o Collie diz ter)

Medido por eventos já registrados (`tokens list`, `work.json`, `attempts/*.jsonl`, `terminals`), nenhuma instrumentação nova no agente:

- **Tempo** até o primeiro `BENCH_DONE` e tempo de parede total; tempo até cada módulo passar na suíte (a suíte pode rodar parcial no meio, pelo `run.sh`, a cada N minutos, sem avisar o agente).
- **Tokens** por sessão e total (entrada mais saída), e tokens por verificação aprovada.
- **Delegação:** trabalhadores criados, tarefas do laço, tentativas por tarefa, e a **concorrência real**: minutos com 2 ou mais terminais em turno ao mesmo tempo (tirado dos intervalos de `attempts/*.jsonl`, `startedAt` a `endedAt`).
- **Retrabalho:** tentativas acima de 1, commits que revertem ou refazem arquivo já commitado, número de reaberturas de tarefa.
- **Falha forçada (opcional, braço A e B):** a opção `--kill-first-attempt` já existente. Entra só em execuções separadas, nunca nas que contam para qualidade, porque muda o trabalho.

## 6. Protocolo

1. Para cada braço, repositório novo (worktree órfã do repositório confiável `proj`, como no painel), `node_modules` **pré-instalado e idêntico** copiado para os três (a instalação de NestJS não pode virar variável nem depender de rede). Mesmas quatro memórias sementes nos braços A e B, em escopo global, curador desligado.
2. Daemon isolado por execução (`run-isolated.sh`, raiz `/tmp/collie-bench-<runId>`), nunca o instalado. O braço C não usa daemon: roda `claude` direto num terminal comum do isolado, sem as ferramentas do Collie. A confirmação de que não há `collie` no ambiente do braço C vira uma checagem de pré-voo.
3. **Seis execuções para ter algo a dizer: 3 por braço A e C, mais B opcional (3).** Mínimo honesto: A e C com 3 cada. Ordem **intercalada** (A1, C1, A2, C2, A3, C3), em série, com a carga da máquina medida antes e depois de cada uma.
4. Tetos por execução: 150 minutos de parede e 20 minutos sem mudança no repositório (parada por estagnação).
5. A suíte e as referências ficam em `~/Documents/collie-bench-private/`, o resultado de cada execução também. No repositório só entram o `run.sh`, os verificadores sem a suíte, os briefings e este desenho.

## 7. Leitura honesta dos resultados

- Com n = 3 por braço, só uma diferença grande e consistente (os três de A acima dos três de C em uma coluna) conta como sinal. Diferença dentro da faixa de variação de um braço é ruído. Relatamos mínimo, mediana e máximo, nunca só a média.
- O plano do modelo varia sozinho: nos pilotos do painel, 5 a 6 tarefas e de 7 M a 12 M de tokens com o mesmo briefing. Tempo e tokens sem a mesma contagem de tarefas não se comparam; relatamos tokens por verificação aprovada, ao lado dos totais.
- O Pastor pode decidir delegar pouco ou nada. Se A ficar com concorrência real próxima de zero em alguma execução, ela é sinalizada: nessa execução a delegação não foi testada.
- O resultado vale para **este modelo e este tipo de trabalho**. Não vale para qualquer projeto.
- Uma vitória do C sobre o A é um resultado válido e útil, e é relatada assim.

## 8. A construir

1. `benchmarks/nestjs/` com `briefing.md`, `contract.md` e o verificador de fronteiras (`check-boundaries.js`), sem a suíte.
2. `~/Documents/collie-bench-private/nestjs/suite/` com a suíte HTTP escondida, a referência (uma implementação própria que passa tudo, para validar a suíte) e a rubrica do juiz.
3. `run.sh` aceita `--arm A|B|C` e `--target nestjs`; o braço C sobe um terminal comum (`--preset claude` sem `--shepherd` e sem `--paddock`) com o prompt do briefing.
4. Um `report.py` de comparação (colunas lado a lado, mínimo/mediana/máximo, concorrência real), sem dinheiro.
5. Mutantes da suíte: umas 20 mutações da referência, cada uma precisa derrubar pelo menos uma verificação (mede se a suíte pega bug de verdade), como no painel.

## 9. Decisões do dono antes de construir

- **Modelo:** Sonnet (recomendado) ou haiku. Sonnet aumenta o custo em tokens e tem mais chance de mostrar diferença.
- **Amostra:** 3 por braço (A e C) já, ou 1 por braço primeiro para ver se o mecanismo funciona. Recomendo 1 por braço primeiro.
- **Braço B:** incluir (isola o freio) ou deixar de fora desta rodada (custo menor; já temos dois pares do painel sobre isso).
- **Juiz cego:** incluir (sinal secundário) ou dispensar.

## 10. Pontos a verificar antes de rodar

- `npm install` de NestJS, `better-sqlite3` (módulo nativo, compilado para esta máquina) e `jest` num diretório de cache que o sandbox do agente consiga ler sem rede.
- O braço C: um `claude` comum numa pasta que herda a confiança do repositório `proj`, sem o `collie` no `PATH` do terminal, e sem as regras e a orientação do Collie (a orientação do Collie entra em sessões `claude` por hooks; num daemon isolado sem o terminal sob gestão, ela não deve aparecer. A checagem de pré-voo precisa provar).
- Que `work run --parallel 3` com o isolamento de escopo que o laço aplica realmente roda três tarefas ao mesmo tempo nesta máquina (carga) sem estourar o limite de memória.
- Que a suíte funcional completa roda em menos de 2 minutos por execução, para poder ser usada também como medição parcial no meio.
