# e4: modos e ligação aos hooks

Regras: `common.md`. Desenho: §7. Depende de e3.

- `action: mode` (`off|shadow|on`), guardado em `CollieSettings`; padrão `shadow`. `status` devolve
  `{mode, memories, edges}`.
- CLI: `collie memory engine <action>`, com a mesma proteção de admin dos outros comandos de memória do dono.
- `off`: o caminho de hoje, sem o motor.
- `shadow`: o agente recebe exatamente o que receberia em `off`; o motor calcula e registra um evento de memória com os
  ids que entregaria, sem atrasar o hook (fora do caminho da resposta).
- `on`: em `promptBlock`, a parte de memórias relevantes vem do motor (`start`; `memory.task` também). Retratações,
  regras, mural, comentários e documentos ficam como estão.
- `on`: a primeira edição de cada arquivo na sessão (hook `claude-pretool` e `cursor-pretool`) e um comando que falhou
  (hook `claude-tool`, `PostToolUse`) entregam memória, uma vez por sessão cada, dentro do que o hook já permite
  devolver. Um hook nunca espera carga de modelo nem sincronização longa; revisor do laço não recebe.
- Ligações na gravação (desenho §6): uma memória salva numa sessão ganha `about-file` para os arquivos editados nessa
  sessão (o hook já os vê), no máximo 5, os mais recentes; o `sync` não as apaga.
- Teste próprio da entrega por arquivo e por erro (suíte `MemoryEngineHookDeliveryTests`).
- Documente o comando em `README.md`, curto.

Aceite: `MemoryEngine*` e `MemoryHookTests` passam.
