# bl-5: achados da revisao independente das bl-*/ha-*

Revisao independente (2026-12-02) das fatias ha-2, ha-3, bl-1..bl-4. Sem major; estes ajustes fecham o que ficou. Confira cada nome no codigo antes de mexer.

Sem relogio real nem sleep novo; so `swift test --filter` por nome, **sem** a suite inteira nem `SandboxGrantTests`/`SandboxProfileTests`. Check: `scripts/check-bay-land-ux.sh bl-5` (nao o altere). O laco preenche so `## Resultado`.

## O que construir
1. **Precedencia do `BayLandBlock`** (`Sources/CollieCore/BayLandBlock.swift`): `.contained` passa a ser a **primeira** causa (antes de `.notReady`, `.noLandRule`, `.precheckPending`, `.precheckFailed` e `.empty`): uma baia contida e contida em qualquer estado nao-terminal. Caso real: a baia `generative-ui`, `bloqueado`, ja mergeada a mao, mostrava "ja esta na base" no chip e "a pre-verificacao falhou" no motivo do botao. O texto de `.contained` cita o branch base (`o trabalho dessa baia ja esta em <base>`, pt e en), com o nome do branch que a deteccao usou (o HEAD do paddock: o nome do branch dele; `HEAD` se destacado). Ajuste o doc da ordem e os testes da bl-2 que fixavam a ordem antiga.
2. **`factory bait run` de dentro de uma baia** (`Sources/CollieDaemonKit/FactoryBaitRun.swift` ~:121, `baitBase`): hoje copia o HEAD de qualquer worktree resolvido do cwd; se o cwd for o worktree de uma **baia**, use o HEAD do **paddock dono** dela (a spec ha-2 diz "o bait copia o HEAD do paddock"; uma baia nao afrouxa a regra que julga as iscas). Resolva baia -> paddock com o que o daemon ja tem (confira `Workspace`/`Bay`, campo do paddock da baia); fora de baia, igual a hoje.
3. **Restos:** remova o parametro morto `daemonRoot` de `FactoryBaitRun.baitBase` e de `BayLand.gates`/`paddockHarness` (e o comentario "where the pins live"), e o campo `baseMoved` de `HarnessProtect.Outcome` se so testes o leem (ajuste esses testes). Nao mude comportamento alem disso.

## Criterios de aceite (suite `BayLandFixesTests`, pelo menos 5 testes)
- Baia contida em estado `bloqueado` com pre-check falho e sem `factory.land` da `.contained`, e o texto cita o branch base (pt e en).
- Baia nao contida mantem a precedencia anterior entre as outras causas (`.notReady` antes de `.noLandRule`, etc.).
- `baitBase` com cwd no worktree de uma baia que commitou uma harness mais frouxa devolve o HEAD do paddock (repositorio git temporario); com cwd no paddock, o HEAD dele.
- `scripts/check-bay-land-ux.sh bl-2` e `bl-4` continuam passando (o check da bl-5 roda essas suites).
- `scripts/ci/lint.sh` e `scripts/ci/check-architecture.sh` passam; nenhum `Task.sleep`/`waitFor(`/`sleep` novo.

## Resultado
Feito (cd80ee44). `BayLandBlock.contained(String)` e a primeira causa em qualquer estado nao-terminal; texto pt "o trabalho dessa baia ja esta em <base>" / en "this bay's work is already in <base>", com o branch de `BayContained.branch` (`rev-parse --abbrev-ref HEAD` do paddock; `HEAD` se destacado). Decisao: `reason` mantem `contained: Bool` e ganha `base: String = "HEAD"`. `FactoryBaitRun.baitBase(root:bays:paddocks:)`: root = worktree de uma baia -> HEAD do paddock dono (`Bay.paddockId`); fora de baia, igual. Removidos `daemonRoot` de `baitBase`/`BayLand.gates`/`paddockHarness` (e o comentario dos pins) e `HarnessProtect.Outcome.baseMoved` (so testes liam). Suite `BayLandFixesTests` (6 testes); `check-bay-land-ux.sh` bl-5/bl-2/bl-4, lint e arquitetura passam. Memoria: `collie memory search` (bl-5, bay-land-ux, bayland*, baycontained*) sem resultados, nada citado.
