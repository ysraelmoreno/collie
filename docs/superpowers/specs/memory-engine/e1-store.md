# e1: grafo em SQLite e comando `memory.engine`

Regras: `common.md`. Desenho: §3, §6 e §7.

O grafo fica em tabelas no SQLite do sistema (nós e arestas), num arquivo próprio ao lado do índice atual. É derivado
dos arquivos de memória: apagável e refeito pelo `sync`. Nenhuma dependência nova.

Construir o comando `memory.engine`, só para admin (como os outros comandos de admin da memória), com `action`:

- `sync` (`cwd`): lê os stores visíveis daquela pasta (projeto, global, lote) e refaz o grafo; duas vezes seguidas dá
  o mesmo resultado. Resposta `{memories, edges}`.
- `links` (`cwd`, `id`): `{links: [{type, to}]}`.

Arestas: `about-file` (campo `path` e caminhos citados no corpo ou título que existem no repositório), `cites` (prefixo
de 8 ou id completo de outra memória), `supersedes`. A tabela aceita também `contradicts`, `helped` e `hurt`, e nós de
tarefa e commit, preenchidos pelas tarefas seguintes. Atualizar ou apagar uma memória atualiza o índice de texto e as
arestas dela.

Texto: FTS5 sem acentos. Ele não faz stemming em português; se precisar casar plural e singular, use prefixo ou os
`aliases` que a memória já tem.

## Requisitos que a revisão já cobrou (cada um com teste próprio)

- Caminho citado: remover o prefixo `./` explicitamente e cortar `.` só no fim do trecho. `./Sources/Queue.swift` e um
  arquivo oculto existente (`.github/...`, `.gitignore`) geram `about-file`.
- O banco do grafo dentro do repositório nunca aparece no `git status`: garantir `cache/` no `info/exclude` do
  `commonDir` antes de criar o arquivo, reaproveitando o que `RepoMemory.index()` já faz. Teste: `git status` limpo
  depois do `sync` num repositório cujo índice nunca foi aberto. Criar o arquivo com 0600.
- Texto de memória de lote é privado (pasta 0700 nos dados do app) e não vai para arquivo dentro do repositório: o
  grafo ou o índice de texto do lote fica na pasta privada do lote e entra na consulta.
- Teste pelo comando `memory.engine` com uma memória no projeto, uma na global e uma num lote com membro na pasta,
  conferindo `memories`; um lote sem membro ali fica de fora.

Aceite: `MemoryEngineStoreTests` passa.
