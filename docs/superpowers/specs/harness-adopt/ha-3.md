# ha-3: remover a adocao da harness (comando, pins, mensagens, docs) depois da ha-2

Depende da `ha-2` (a harness em vigor ja e a do HEAD do worktree; nada mais le pin). Esta tarefa **so apaga o que ficou morto**, sem mudar comportamento. Sem relogio real nem sleep; so `swift test --filter` por nome. **Nao rode `SandboxGrantTests`, `SandboxProfileTests` nem a suite inteira.** Check: `scripts/check-harness-adopt.sh ha-3` (nao o altere). O laco preenche so `## Resultado`.

## O que remover
- O comando **`harness.adopt`**: `CommandSpec` em `Sources/CollieProtocol/Commands.swift` (~:112), o ramo em `CommandRouter.swift` (~:498) e `harnessAdopt` em `HarnessPin.swift`. O CLI/MCP deixam de listá-lo (`collie harness adopt` passa a dar "comando desconhecido").
- O tipo `HarnessPin` e o diretorio `harness-pins/` (`Pin`, `file`, `repoFile`, `key`, `load`, `save`, `seeded`, `config`), `HarnessHook.Loaded.pinned`, `HarnessPin.looser`/`noHarness` e as strings de aviso ("a harness do HEAD e mais frouxa ...", "peca `harness.adopt` ao dono"). Confira com `rtk proxy grep -rn "HarnessPin\|harness.adopt\|harness-pins\|pinned" Sources`; nada pode sobrar fora de comentarios historicos.
- `HarnessInitCLI.swift` (~:37): a mensagem "commite collie-work.json e rode `harness adopt` no app" passa a "commite collie-work.json: ele vale a partir do commit".
- Os testes que so exerciam o pin e a adocao (`HarnessPinTests`, `HarnessRepoPinTests`, `HarnessPinBlobsTests`, `BayHarnessPinTests`, `HarnessCloneTests` e o que mais o grep acima apontar e que ficou sem sujeito): apague o que testava apenas o mecanismo removido; o que testava comportamento ainda valido (protecao, hooks, land, bait) fica, ajustado sem o pin. Liste em `## Resultado` cada suite apagada e cada uma ajustada.
- Docs: `docs/feature-map.md`, `docs/referencia.md` e as specs vivas citam a adocao: diga que a harness vale pelo **commit** no worktree, que nao ha mais `harness adopt` nem pins, e deixe as specs historicas (`harness2/hb1.md` etc.) como estao, com uma nota "substituida pela ha-2/ha-3" no topo da hb1.
- Migracao: pins antigos no disco sao **ignorados** (nao leia, nao apague: so o daemon dono da pasta, e nao ha dano em ficarem).

## Criterios de aceite (suite `HarnessAdoptRemovedTests`, pelo menos 5 testes)
- `harness.adopt` nao esta no registro de comandos (`CommandRegistry`/`MCPSchema`) e o roteador responde "comando desconhecido".
- Nenhum simbolo `HarnessPin` em `Sources` (um teste le os fontes por `#filePath` e falha se achar `HarnessPin` ou `harness-pins` fora de comentarios).
- A mensagem do `harness init` nao cita `adopt`.
- `scripts/ci/lint.sh` e `scripts/ci/check-architecture.sh` passam; nenhum `Task.sleep`/`waitFor(`/`sleep` novo.

## Resultado
(o laco preenche)
