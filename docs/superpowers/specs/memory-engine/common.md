# Regras comuns das tarefas do motor de memória

Leia antes: `docs/superpowers/specs/2026-12-11-memory-engine-design.md` (o desenho) e
`Tests/CollieDaemonKitTests/MemoryEngineAcceptanceTests.swift` (o aceite).

- Não altere o arquivo de aceite nem `scripts/check-memory-engine.sh`: o check falha se mudarem.
- Rode testes só com `swift test --filter`, nunca a suíte inteira, nem `SandboxGrantTests`/`SandboxProfileTests`.
- Sem relógio real, `sleep` ou porta fixa em teste novo; sem `Task.sleep`/`asyncAfter` novo em `Sources/`.
- Código do motor em `Sources/CollieDaemonKit/MemoryEngine/`; reaproveite o que existe em `Memory/` em vez de reescrever.
- Nunca altere ou apague arquivos de memória existentes. Nunca leia nem escreva fora do worktree e das pastas de teste.
- O repositório é público: nenhuma memória ou pedido real em código, teste ou documento.
- Não faça push, merge nem release. Commits terminam só com `Co-Authored-By: Claude Sonnet 5.5 <noreply@anthropic.com>`.
- Faça commit assim que código e testes estiverem escritos, antes de rodar o build.
