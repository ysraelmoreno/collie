# Regras comuns das tarefas dos vetores de significado

Leia antes: `docs/superpowers/specs/2026-12-12-dense-embedding-design.md` (o desenho) e
`docs/superpowers/specs/2026-12-11-memory-engine-design.md` (o motor que já existe, §10). Código de referência:
`Sources/CollieDaemonKit/MemoryEngine/MemoryRecall.swift` (`denseHits`, `denseLang`), `Memory/MemoryEmbedder.swift`,
`Memory/MemoryIndex.swift` (vetores), `Memory/MemoryService.swift` (`embed(_:wait:)`, preenchimento dos vetores).

- Não altere `Tests/CollieDaemonKitTests/DenseModelStoreAcceptanceTests.swift` nem `scripts/check-dense.sh`: o check falha
  se mudarem.
- Rode testes só com `swift test --filter`, nunca a suíte inteira, nem `SandboxGrantTests`/`SandboxProfileTests`.
- Sem relógio real, `sleep` ou porta fixa em teste novo; sem `Task.sleep`/`asyncAfter` novo em `Sources/`. Tempo entra por
  relógio injetado; espera em teste, por um portão (`CheckedContinuation`, `AsyncStream`), nunca por tempo.
- **Sem rede em teste.** Download é uma interface (`DenseDownloader`) com um falso nos testes. Nenhum teste lê o modelo
  real: o modelo só existe no disco do dono; teste com ele fica atrás de `COLLIE_DENSE_MODEL` (pasta com
  `model.mlpackage` e `tokenizer/`) e se pula sem a variável.
- Fixtures são construídas pelo próprio teste em pasta temporária (um `tar.gz` pequeno com `/usr/bin/tar`). Nenhum modelo,
  tokenizador real ou texto de memória no repositório.
- Não leia `~/Documents` nem nada fora do worktree e das pastas temporárias de teste. Nunca altere ou apague arquivos de
  memória existentes.
- O repositório é público: nenhuma memória ou pedido real em código, teste ou documento.
- Dependências: só `swift-transformers` 1.4.0 (`exact`), e só o produto `Tokenizers`, ligado só ao alvo `CollieDense`
  (d2). Nenhuma outra dependência nova. `Tokenizers` não é importado fora de `Sources/CollieDense/`.
- O que o dono não ligou não muda: com `dense` desligado (o padrão) o daemon se comporta como antes, byte a byte.
- Não faça push, merge nem release. Commits terminam só com `Co-Authored-By: Claude Sonnet 5.5 <noreply@anthropic.com>`.
- Faça commit assim que código e testes estiverem escritos, antes de rodar o build.
- Código Swift segue o estilo do arquivo vizinho; `scripts/ci/lint.sh` e `scripts/ci/check-architecture.sh` passam (são o
  portão do laço).
