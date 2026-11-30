# bl-2: mensagens acionaveis no land (regra ausente, botao desabilitado)

Achado (relato do dono, 2026-11-30): (1) o botao de land fica desabilitado ate `collie bay ready` + pre-verificacao verde, e **a UI nao diz o que falta**. (2) `collie bay land` recusa com "validated landing is off: add `factory.land` to the paddock's collie-work.json" e a mensagem **nao diz qual arquivo e branch** (a regra e lida do `collie-work.json` **commitado na base**, nao do worktree da baia), **nem a forma da regra**, **nem que precisa estar commitada**; o dono editou o do bay e ainda trocou a chave errada (`factory.guardrails.land` so aceita "manual"/"factory-paddock").

Codigo (confira cada nome): a mensagem esta em `Sources/CollieDaemonKit/BayLandCommands.swift` ~:266 (`landError(tr("landing validado desligado: ...", "validated landing is off: ..."))`), no `guard let input = land.input` de `bayLandFlow`; `BayLandConfig.load(paddock:)` le a regra; `LandRules` e `factory.land` estao em `Sources/CollieCore/FactoryProfile.swift` ~:359 (campos `tests`, `mode`, `base`, `areas`, `auto`, `curator`; confira os valores validos de `LandTests` e `LandMode` no codigo antes de escrever o exemplo). O botao de land e a barra lateral: `Sources/CollieApp/Sidebar.swift` e `SidebarModel.swift`.

Sem relogio real nem sleep novo; so `swift test --filter` por nome, **sem** a suite inteira nem `SandboxGrantTests`/`SandboxProfileTests`. Check: `scripts/check-bay-land-ux.sh bl-2` (nao o altere). O laco preenche so `## Resultado`.

## O que construir
- **Mensagem de regra ausente**, em pt e en: nomeia o **arquivo e o branch exatos** (`<paddock.path>/collie-work.json` no branch `<paddock.baseBranch>`, "a base commitada"), diz que o **worktree da baia nao conta** e que a mudanca **precisa de commit**, mostra a **forma minima** da regra num bloco copiavel: `"factory": { "land": { "tests": "smoke", "mode": "merge" } }` (valide os valores no codigo), e avisa que `factory.guardrails.land` e outra coisa (so "manual"/"factory-paddock"). Nada de ler o JSON do dono para citar: a forma e fixa.
- **Motivo do botao de land desabilitado**, calculado no **daemon** e exposto a UI (um campo `landBlock` por baia no `bay.list`/snapshot, ou o que o codigo ja usar para a barra; siga o padrao existente e nao crie comando novo se um campo bastar). Um enum puro `BayLandBlock` com as causas: `.notReady` ("a baia ainda esta ativa: marque como pronta (`collie bay ready`)"), `.noLandRule` (a mensagem acima, resumida), `.precheckPending` ("pre-verificacao em andamento"), `.precheckFailed(<resumo>)` ("a pre-verificacao falhou: <motivo>"), `.empty` ("nenhum commit da baia sobre a base"), `.contained` (reservado para a bl-4), e `nil` (habilitado). A **ordem de precedencia** e fixa (a primeira que vale).
- **UI:** o botao desabilitado mostra o motivo (texto curto sob o botao e `help`/tooltip com o completo), sem acao nova. Textos por `tr()`.

## Criterios de aceite (suite `BayLandMessageTests`, pelo menos 8 testes)
- A mensagem de regra ausente contem o caminho do `collie-work.json` do paddock, o `baseBranch`, a palavra `commit`/`commitada`, o trecho `"land": {` com `"tests"` e `"mode"`, e a nota sobre `guardrails.land`; em pt e em en.
- `BayLandBlock.reason(...)` e puro: uma tabela de entradas (estado da baia, regra presente ou nao, pre-check pendente/verde/falho, vazio) da a causa certa e respeita a precedencia (ex.: ativo sem regra mostra `.notReady`, nao `.noLandRule`).
- Um `bay land` sem `factory.land` devolve a mensagem nova (teste pelo roteador com um daemon de teste, sem sandbox real).
- O app (teste da view-model, sem renderizar) expoe o motivo para uma baia ativa e para uma sem regra; habilitado devolve `nil`.
- `scripts/ci/lint.sh` e `scripts/ci/check-architecture.sh` passam; nenhum `Task.sleep`/`waitFor(`/`sleep` novo.

## Resultado
(o laco preenche)
