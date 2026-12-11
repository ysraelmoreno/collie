# Motor de memória: grafo, recuperação ativa e ciclo de vida

Data: 2026-12-11. Estado: aprovado pelo dono para desenvolvimento em laço (decisões abaixo); o banco depende do teste
descartável (§6).

## 1. Intenção

Correções pontuais não bastam. O agente deve receber o que importa para o que está fazendo, e quase nada além; o que
fica errado ou velho sai sozinho ou chega ao dono; e dá para medir. Só memória: regras, documentos, mural, comentários e
estado da tarefa ficam como estão.

**Fora:** outras fontes de contexto, modelo de embedding novo para download, plugin do Cursor, tela de grafo, símbolos
de código, trocar o motor padrão.

**Não pode:** perder ou alterar memória existente; piorar a entrega com o motor desligado; fazer um hook esperar carga.

## 2. Caminhos considerados

| Caminho | Troca | Escolha |
|---|---|---|
| A. Evoluir o atual | cedo e barato, regras continuam espalhadas | recusado: é remendo |
| B. Núcleo novo, arquivos atuais | um lugar decide; dois motores por um tempo | base escolhida |
| C. Recomeçar com formato novo | livre, risco de migração | absorvido em parte: **B com armazenamento e busca novos, em grafo** |

## 3. Armazenamento

Nós: memória, arquivo, tarefa, commit. Ligações: `about-file` (caminho citado ou `path`), `cites` (id citado),
`supersedes`, `contradicts`, `helped`, `hurt`.

Enquanto o motor roda calado, os arquivos `.md` atuais continuam sendo a verdade e o grafo é derivado deles
(`sync`, idempotente, apagável e refeito). A troca do banco para fonte da verdade, com exportação em texto, é um passo
posterior que o dono decide. Nenhuma migração destrutiva.

## 4. Recuperação

Uma função: `recall(momento, texto, arquivo, pasta)`.

| Momento | Sinal | Busca |
|---|---|---|
| `start` | pedido | texto, depois um salto no grafo |
| `edit` | arquivo | ligações `about-file`, depois texto |
| `failure` | saída do erro | texto e arquivos citados |
| `query` | o agente | texto e um salto |

Regras: um candidato precisa de sinal próprio (ligação direta ou palavras suficientes), senão nada é entregue; a junção
de parecidas usa o vetor só nas línguas de `vectorOnlyLangs`; no máximo 5 memórias e 2 048 bytes; os filtros de hoje
continuam (visibilidade, proveniência, `enforcedBy`, revisor do laço sem memória, já vista).

## 5. Ciclo de vida

Estados: `new` → `proven` → `suspect` → `retired`. O peso decide quem age:

- **Fato do código** (`map`, `pitfall`): o Collie resolve sozinho (arquivo sumiu: `retired`; mudou muito:
  `suspect`; evidência de uso: `proven`) e dá para desfazer.
- **Regra e decisão** (`feedback`, `decision`, `procedure`): só proposta ao dono.

Reaproveitar `ClaimChecks`, `MapDrift`, `LifecycleRules` e os sinais de uso que já existem. No modo calado os estados
ficam no grafo; os arquivos não são tocados.

## 6. Banco

**Tabelas no SQLite do sistema.** Teste descartável de 2026-12-11 (M1, 1156 memórias, 234 arquivos, 990 arestas):

| | LadybugDB 0.23.1 | SQLite |
|---|---|---|
| texto, p95 | 4,4 ms | 4,2 ms |
| arquivo → memórias, 2 saltos, p95 | 18 ms | 0,39 ms |
| abertura a frio, máximo | 896 ms | 39 ms |
| no app | +29 MB | +0 |
| dois processos | recusa o segundo | aceita |

O LadybugDB roda, mas a biblioteca publicada depende do OpenSSL do Homebrew (não carrega num Mac sem ele), as buscas por
texto e vetor são extensões baixadas à parte, o pacote Swift está atrasado e o binário assinado precisa de
`disable-library-validation`.

**O grafo de hoje é ralo:** só 29% das memórias têm alguma ligação tirada do texto (2% entre memórias), e das 13
obrigatórias que o texto perde só 2 são alcançadas em 1 ou 2 saltos. Por isso as ligações precisam nascer na gravação
(arquivos editados na sessão que salvou), e não só do texto.

## 7. Comando e modos

`memory.engine` (só admin) com `action`:

| action | args | resposta |
|---|---|---|
| `status` | - | `{mode, memories, edges}` |
| `mode` | `mode`: `off`, `shadow`, `on` | `{mode}`; padrão `shadow` |
| `sync` | `cwd` | `{memories, edges}` |
| `links` | `cwd`, `id` | `{links: [{type, to}]}` |
| `recall` | `cwd`, `moment`, `text`, `path` opcional | `{ids: []}` na ordem |
| `tick` | `cwd` | `{changed}` |
| `state` | `cwd`, `id` | `{state, proposal}` |

CLI: `collie memory engine <action>`.

- `off`: como hoje.
- `shadow`: o agente recebe o mesmo que em `off`; o motor novo calcula e registra um evento.
- `on`: as memórias relevantes do pedido vêm do motor novo, e a primeira edição de um arquivo e um comando que falhou
  também trazem memória.

## 8. Medição

`MemoryQuality` roda os dois motores nos mesmos casos e imprime os quatro números lado a lado. Linha de base do atual:
precisão 0,168, cobertura 0,393, silêncio 0,100, 1 682 bytes (§3.1 de `2026-12-10-memory-quality-design.md`).

## 9. Fica com quem implementa

Nomes internos, esquema, forma de extrair caminhos e o limiar de relevância (calibrado no teste, e anotado com o número).

## 10. Resultado

**Entregue (e1–e5):** grafo em SQLite derivado dos `.md` (`sync`), `recall` por momento (`start`, `edit`, `failure`,
`query`) com filtro de relevância, ciclo de vida no grafo (`tick`, `state`), os modos `off`/`shadow`/`on` ligados ao
prompt, à primeira edição de um arquivo e ao comando que falhou, e as ligações nascidas na gravação. `MemoryQuality`
roda cada conjunto nos dois motores (`atual` = modo `off`; `motor novo` = modo `on`, com `sync` antes) e imprime os
quatro números lado a lado, mais p50 e p95 do `recall`.

**Números sintéticos** (4 memórias; 2 pedidos: um com resposta, um sem):

| | atual | motor novo |
|---|---|---|
| precisão | 0,500 (1/2) | 1,000 (1/1) |
| cobertura | 1,000 (1/1) | 1,000 (1/1) |
| silêncio | 0,000 (0/1) | 1,000 (1/1) |
| custo | 218 bytes por pedido | 107 bytes por pedido |

Momentos só do motor novo: a primeira edição de `Sources/Queue.swift` traz a memória ligada ao arquivo (sem palavra em
comum), o erro `module cache stale` traz a armadilha certa e o pedido sem relação fica calado. `recall` nos casos:
p50 24 ms, p95 140 ms (o primeiro abre o banco a frio); nos momentos, p50 47 ms, p95 73 ms. Medidos com o relógio só
para imprimir, nunca para decidir o teste.

**Limiar de relevância:** calibrado só nos casos sintéticos e mantido como o e2 deixou: 2 palavras significativas
distintas, ou 1 palavra rara (em até 5% de pelo menos 20 memórias). Com ele o pedido que divide só "reunião" fica calado e
o que divide "usar", "fila" e "pagamentos" é atendido.

**Fora, e por quê:**
- Os números do conjunto real (`COLLIE_MEMORY_EVAL`) não estão aqui: o conjunto fica fora do git e do worktree, e o laço
  não lê `~/Documents`. O dono roda `COLLIE_MEMORY_EVAL=<pasta> swift test --filter MemoryQuality` para vê-los lado a lado
  com a linha de base de §8.
- O motor padrão continua `shadow` (§1: trocar o padrão está fora); a troca é decisão do dono depois do conjunto real.
- O banco como fonte da verdade (§3) continua um passo posterior.
