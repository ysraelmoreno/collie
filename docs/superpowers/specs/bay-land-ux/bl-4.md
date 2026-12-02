# bl-4: uma baia ja contida na base (merge feito a mao) e detectada e oferecida para descarte

Achado (relato do dono, 2026-11-30): o dono fez o merge a mao (`d5d04910`, `Merge branch 'collie/bay/generative-ui' into feat/trust-roadmap`) e a baia `generative-ui` continua listada como `bloqueado` com 98 commits, **embora todos ja estejam na base**. Nada na UI diz que o trabalho ja entrou, e nada oferece descarta-la.

Codigo (confira cada nome): a baia e `Bay` em `Sources/CollieCore/Workspace.swift` (estados `ativo`, `pronto`, `verificando`, `bloqueado`, `aguardandoPR`, ... confira todos); `Work/BayLand.swift` e `BayLandCommands.swift` conduzem o land; o descarte e `bay drop` (confira o nome exato do comando do dono no `CommandRouter`/`Commands.swift`: `admin.bay.drop` ou equivalente) e `dropBayPin`/`BayLegacy` mostram que dados antigos decodificam. `Work/WorkSummary.swift` ~:52 ja usa `merge-base --is-ancestor` (veja o padrao). **Nao adicione um estado persistido novo** (dados antigos precisam continuar decodificando): a deteccao e **calculada**, nao gravada.

Sem relogio real nem sleep novo; so `swift test --filter` por nome, **sem** a suite inteira nem `SandboxGrantTests`/`SandboxProfileTests`. Check: `scripts/check-bay-land-ux.sh bl-4` (nao o altere). O laco preenche so `## Resultado`.

## O que construir
- Uma funcao pura/injetavel `BayContained.check(bay:, baseTip:, git:)` que diz se a **ponta da branch da baia e ancestral da ponta do branch base do paddock** (`git merge-base --is-ancestor <bay head> <base tip>`; a base e o `baseBranch` do paddock, ou o `@{upstream}` num pasto, como o `HarnessProtect.accepted` ja resolve). Uma baia sem commits proprios (`ahead == 0`) tambem esta "contida", mas ja e `.empty` do pre-check: so conte como contida se **tinha** commits (nao esconda uma baia recem-criada).
- O `bay.list` (e o snapshot que a barra usa) traz `contained: true|false` por baia, **calculado a cada leitura** (barato: um `git merge-base --is-ancestor` por baia nao-terminal, com timeout curto, sem bloquear a lista; falha de git = `false`).
- **A UI** mostra uma baia contida como **"ja esta na base"** (em vez de "bloqueado"/"pronto"), esconde o botao de land e oferece **"Descartar"** (o mesmo comando de descarte que ja existe, com a confirmacao que ele ja pede). O motivo do botao (da bl-2, `BayLandBlock.contained`) diz "o trabalho dessa baia ja esta em `<baseBranch>`".
- `bay land` numa baia contida recusa **antes** do pre-check com essa mensagem, sem gastar um build.

## Criterios de aceite (suite `BayContainedTests`, pelo menos 7 testes, com repositorios git temporarios)
- Baia com 3 commits que foram mergeados na base (merge commit) = `contained == true`; baia com um commit a mais que a base = `false`; baia sem commits proprios = nao contida (e continua `.empty`).
- Merge por **fast-forward** e por **squash**: o fast-forward e contido; o squash **nao** e (os commits da baia nao sao ancestrais da base, e o teste documenta isso: o descarte nao e oferecido, o dono ainda ve a baia).
- Falha de git (branch da baia sumiu) = `false`, sem estourar a lista.
- `bay land` numa baia contida recusa antes do pre-check; o runner fake do pre-check **nao foi chamado**.
- Dados antigos de `Bay` (sem o campo novo) continuam decodificando (teste de round-trip com um JSON de baia antigo); nenhum estado persistido novo.
- `scripts/ci/lint.sh` e `scripts/ci/check-architecture.sh` passam; nenhum `Task.sleep`/`waitFor(`/`sleep` novo.

## Resultado
- `BayContained` (`Sources/CollieDaemonKit/Work/BayContained.swift`): `check(bay:baseTip:git:)` = os commits proprios da
  baia (`rev-list --count <base de nascimento>..refs/heads/<branch>`) > 0 **e** `merge-base --is-ancestor <branch> HEAD`.
  Sem commits proprios, sem `base` gravado, branch sumida ou git falho = `false`. Calculado a cada leitura, nada gravado:
  `Bay` nao ganhou campo (round-trip de JSON antigo no teste).
- **Decisao:** a ponta da base e o `HEAD` do cercado, nao `Paddock.baseBranch`: e onde o land aterrissa (`BayLandConfig`)
  e, no caso relatado, o branch do cercado (`feat/trust-roadmap`) difere do `baseBranch`. Baia so existe em cercado com
  worktree, entao nao ha caso `@{upstream}`.
- `bay.list`/`bay.get` (`bayRow`): `contained` por baia nao-final, git do daemon com timeout de 5 s (lento = `false`).
- `bay land` (Pastor e dono): baia contida recusa **antes** do pre-check com `BayContained.message` ("o trabalho da baia
  'x' ja esta em <branch>: nada a aterrissar; descarte-a com `bay drop`"); apos o await os guardas sao refeitos antes de
  marcar a tarefa. A `BayLandBlock.contained` da bl-2 ainda nao esta neste branch: a mensagem fica em `BayContained` para a
  bl-2 reusar.
- UI: `BayInfo.contained`; a barra (`BayBar.model`) e a lateral (`SidebarModel.bayGroups`/`Sidebar`) mostram "ja esta na
  base" no chip, a barra tira o botao de land e mostra o motivo; "Descartar baia" fica com a confirmacao que ja tinha.
- Testes: `BayContainedTests` (9: merge commit, um commit a mais, sem commits, fast-forward, squash nao contido, falha de
  git, mensagem, JSON antigo, linha da lista) + `BayLandCommandsTests.containedBayRefusesLandBeforePrecheck` (runner fake
  com 0 chamadas, nenhum worktree de pre-check, estado intacto, lista responde com a branch apagada).
  `scripts/check-bay-land-ux.sh bl-4` (36 testes), `lint.sh` e `check-architecture.sh` passam.
- Memoria: 4cf0a55f (descarte so com evidencia do git sobre o conjunto inteiro: a ancestralidade cobre todos os commits
  da baia; squash nao e oferecido).
