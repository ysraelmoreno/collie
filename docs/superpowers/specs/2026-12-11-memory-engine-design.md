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

**Conjunto real (1 156 memórias, 30 casos; só números, o conjunto fica fora do git):**

|           | motor atual           | motor novo, 1ª versão | motor novo, hoje      |
|-----------|-----------------------|-----------------------|-----------------------|
| precisão  | 0,168 (20/119)        | 0,153 (19/124)        | 0,271 (19/70)         |
| cobertura | 0,393 (11/28)         | 0,357 (10/28)         | 0,357 (10/28)         |
| silêncio  | 0,100 (1/10)          | 0,100 (1/10)          | 0,400 (4/10)          |
| bytes     | 1682                  | 1792                  | 1069                  |
| `recall`  | n/m                   | p50 6,2 s, p95 18,4 s | p50 134 ms, p95 304 ms |

A 1ª versão não ganhava em nada e era lenta. O perfil achou três gastos: reinterpretar os 1 156 arquivos a cada busca,
o sha256 de cada registro em `isVerified` e a junção de cópias de todas as candidatas. Hoje um arquivo só é lido de novo
quando muda (mtime e tamanho), o digest é reaproveitado enquanto o registro é igual, e só as 30 melhores candidatas são
juntadas.

**Limiar de relevância:** em acervo de menos de 200 memórias fica como o e2 deixou: 2 palavras significativas distintas,
ou 1 palavra rara (em até 5% de pelo menos 20). Calibrado só em sintético, ele deixava passar ~140 candidatas por pedido
no conjunto real. De 200 memórias em diante a soma dos `log(1 + n/df)` das palavras em comum, sobre `log(1 + n)`, tem de
chegar a 1,42, e o que fica abaixo de metade da melhor nota sai; uma palavra rara sozinha não passa (5% de 1 156 são 58
memórias, e deixá-la passar desfazia o ganho). Os dois números foram ajustados a 30 casos, com folga de um degrau antes da
borda onde a cobertura cai (nota 12); subir para 11 mantém a cobertura com mais silêncio. É uma troca, e o próximo passo é
busca por significado (embeddings) para recuperar cobertura sem trazer ruído.

**Com vetores de significado (granite-278m multilingual, Core ML, o estudo mq-0b):** o motor usa um vetor só quando o
embedder o marca `dense`; o NLEmbedding `pt`/`en` continua de fora (em português mediu como ruído). No `start`/`query`,
quem tem vetor `dense` é julgado por `cosseno + 0,1 × b/(b + 10) ≥ 0,713` (`b` = peso das palavras em comum); quem não
tem fica nas palavras. Os quatro números são os fixados antes de ver os resultados no estudo, não ajustados aqui. Nos mesmos
30 casos, com os vetores do estudo lidos de fora do git: precisão 0,388 (26/67), cobertura 0,393 (11/28, igual à de hoje),
silêncio 0,900 (9/10), 1 021 bytes por pedido; `recall` p50 139 ms, p95 336 ms em build de debug. A réplica em Python
previra silêncio 0,9 e cobertura ~0,46: a cobertura ficou igual à de hoje, não acima. **Em produção isso ainda dorme:** o
embedder do daemon é o NLEmbedding, e o granite precisa do pacote Core ML, do tokenizador e do download sob demanda
(estudo mq-0b, "O que o Collie precisaria"). Sem um embedder `dense`, o motor faz o que fazia antes.

**Fora, e por quê:**
- O motor padrão passou a `off` por decisão do dono (a 1ª versão não ganhava e custava segundos por evento);
  `shadow` e `on` são opt-in com `memory.engine mode`. O teste de aceite congelado e o hash em
  `scripts/check-memory-engine.sh` acompanham.
- O banco como fonte da verdade (§3) continua um passo posterior.
