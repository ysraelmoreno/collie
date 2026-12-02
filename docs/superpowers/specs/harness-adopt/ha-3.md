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
Feito. Memoria: `collie memory search` por ha-3, harness, ha-2 e harness-adopt nao devolveu nada (nenhum id citado); usei o `## Resultado` da ha-2.

- Removido: `CommandSpec` `harness.adopt` (Commands.swift), o ramo no `CommandRouter`, `harnessAdopt`, `dropBayPin` (e as 3 chamadas em `BayCommands`), o tipo `HarnessPin` inteiro (`Pin`, `file`, `repoFile`, `key`, `load`, `save`, `seeded`, `config`, `effective`, `looser`, `noHarness`), `HarnessHook.Loaded.pinned` (e os `case` em `HarnessGitHooks`, `WorkConfigCommands`, `HarnessHook.resolve`), `HarnessProtect.baseMovedMessage` (ja nao era emitida desde a ha-2 e mandava "pedir `harness.adopt` ao dono") e o "base adotada" das mensagens do `FactoryBaitRun`. `HarnessPin.swift` virou `HarnessHead.swift` so com `harnessHead`/`harnessLoaded`. Comentario de `LandPinInput` atualizado.
- `harness init`: "Commite collie-work.json: ele vale a partir do commit." (sem `adopt`).
- Decisao: pins antigos no disco sao ignorados (nenhum codigo le nem apaga `harness-pins/`), como pede a spec. `CommandRouter` responde `Unknown command 'harness.adopt'` (o `preflight`, mesmo com token de admin); o CLI da "unknown command".
- Suites apagadas: `HarnessRepoPinTests`, `BayHarnessPinTests` (so pin/adopt). `HarnessCloneTests` ja tinha saido na ha-2.
- Suites ajustadas: `HarnessPinTests` -> `HarnessStrictnessTests` (fica strictness, protegidos por padrao, git hooks com `.file`); `HarnessPinBlobsTests` -> `HarnessProtectBlobsTests` (sai a mensagem de base movida, `noFilesNoWarning`, `adoptByTheAdminMovesTheBlobsTheAgentCannot` e o rig de paddock; fica o `Outcome` baseMoved/changed, Stop e N8); `HarnessHeadSourceTests` (sai `theEffectiveIgnoresAnyPin`); `BayBlockTests` (sai o `pin(_:)`, a harness ja vem commitada pelo `Repo.make`); `HarnessPushEvidenceTests` (sai o pin semeado no `committed: false`); `HarnessCommandTests` e `BayAutoPinTests` (sem `harness.adopt`); `HarnessBaseMovedTests` (sem `baseMovedMessage`); `HarnessInitTests` (espera "a partir do commit", sem "adopt"). `scripts/ci/test-time-baseline.txt` sem a linha da suite apagada (lint --update-baseline).
- Docs: `docs/feature-map.md` (entrada hb1 vira "Harness pelo commit do worktree (ha-2, ha-3)"; i1 sem adopt), `docs/referencia.md` (vale o commit no HEAD do worktree; sem `harness adopt` nem pins), nota "Substituida pela ha-2/ha-3" no topo da `harness2/hb1.md`. Demais specs historicas intactas.
- Suite `HarnessAdoptRemovedTests`: 7 testes. `scripts/check-harness-adopt.sh ha-3` passa; lint e check-architecture passam; `--filter` das suites tocadas mais `HarnessProtect|HarnessGitHook|WorkConfig`: 146 verdes. Nenhum `sleep`/`Task.sleep`/`waitFor(` novo.
