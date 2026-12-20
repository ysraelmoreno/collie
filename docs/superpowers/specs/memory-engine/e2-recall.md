# e2: recuperação por momento

Regras: `common.md`. Desenho: §4 e §7. Depende de e1 (grafo, `sync`).

Construir `memory.engine` com `action: recall` (`moment` = `start|edit|failure|query`, `text`, `path` opcional, `cwd`),
resposta `{ids: []}` em ordem, ids completos em minúsculas.

- `start`: busca por texto, depois um salto no grafo a partir dos achados diretos.
- `edit`: primeiro as ligações `about-file` do arquivo (mesmo sem palavra em comum), depois texto.
- `failure`: texto do erro e caminhos citados nele.
- `query`: texto e um salto.
- Filtro de relevância: sem ligação direta, um candidato precisa de palavras suficientes (quantidade ou raridade); uma
  palavra comum em comum não basta. Vale em português. Anote o limiar escolhido num comentário.
- Junção de parecidas: o vetor só nas línguas de `MemoryIndex.vectorOnlyLangs`.
- Os filtros de hoje continuam: visibilidade, proveniência, `enforcedBy`, no máximo 5 e 2 048 bytes.

Aceite: `MemoryEngineRecallTests` e `MemoryEngineStoreTests` passam.
