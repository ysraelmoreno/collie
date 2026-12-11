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
