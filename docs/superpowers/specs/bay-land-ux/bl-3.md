# bl-3: ligar o land validado sem o dono editar JSON a mao

Achado (relato do dono, 2026-11-30): o app **nao permite ligar o land validado**; o dono teve de editar o `collie-work.json` a mao, na versao errada (a chave `factory.guardrails.land`), e o `collie-work.json` e protegido contra agentes, entao **o agente nao pode ajudar** a editar.

Decisao de desenho (nao mude): o `collie-work.json` e **protegido de proposito** (a regra de aterrissagem vale pelo que esta **commitado**); a tela **nao escreve** nem commita esse arquivo por conta propria. Ela **mostra a regra pronta para copiar** e o **onde colar**. Escrever o arquivo a partir do app seria outra decisao do dono (nao faca).

Depende da bl-2 (reuse o texto da regra e o `BayLandBlock`). Codigo: Preferencias > Lacos tem o molde `Sources/CollieApp/AutoPinPreferences.swift` (uma linha por paddock, estado puro separado da view). Sem relogio real nem sleep novo; so `swift test --filter` por nome, **sem** a suite inteira nem `SandboxGrantTests`/`SandboxProfileTests`. Check: `scripts/check-bay-land-ux.sh bl-3` (nao o altere). O laco preenche so `## Resultado`.

## O que construir
- Em Preferencias > Lacos, acima ou ao lado de "Aterrissagem sozinha", uma secao **"Aterrissagem validada"**: uma linha por paddock com o estado ("ligada" ou "desligada: falta `factory.land`" lido com o mesmo `BayLandConfig.load` do daemon, exposto como campo pelo daemon; nao releia o JSON na view).
- Para um paddock **sem** a regra: o bloco da regra minima (o mesmo texto da bl-2, `"factory": { "land": { "tests": "smoke", "mode": "merge" } }`), um botao **"Copiar regra"** (usa o pasteboard) e o texto fixo "Cole no `collie-work.json` do cercado, no branch `<baseBranch>`, e faca commit: a regra so vale commitada." Se o `collie-work.json` ja tem `factory` e nao tem `land`, diz para **acrescentar a chave `land` dentro de `factory`**, sem substituir o resto.
- Para um paddock **com** a regra: mostra o resumo (`tests`, `mode`) sem botao de copiar.
- Estado e texto numa funcao pura `LandRuleHint.state(...)` testavel sem a view.

## Criterios de aceite (suite `LandRuleHintTests`, pelo menos 6 testes)
- Sem regra: o estado traz o texto da regra minima, o branch e o aviso de commit; com regra: o resumo e nada para copiar.
- O texto copiado e **JSON valido** e, mesclado ao `factory` de um `collie-work.json` de exemplo, passa por `ProjectWorkConfig.parse` e vira um `LandRules` com `tests == .smoke` e `mode == .merge` (a regra copiada e aceita pelo parser real).
- A secao lista os paddocks nao-pasta; o paddock base entra.
- A view nao escreve em disco nem chama o daemon para mudar a regra (teste: nenhum comando de escrita no cliente fake).
- `scripts/ci/lint.sh` e `scripts/ci/check-architecture.sh` passam; nenhum `Task.sleep`/`waitFor(`/`sleep` novo.

## Resultado
Feito em 121937c7.
- Daemon: `admin.paddock.auto-pin --show` ganhou o campo `landRule` `{on, branch, hasFactory, error?}`, do mesmo `BayLandConfig.load` do land (que agora diz `hasFactory`); branch = `landRuleBranch` da bl-2 (HEAD do cercado; `baseBranch` so se destacado). So leitura, sem comando novo.
- App: `Sources/CollieApp/LandRulePreferences.swift`: `LandRuleHint.state(reply:)` puro e a secao "Aterrissagem validada" acima de "Aterrissagem sozinha" (paddocks nao-pasta, base incluso). Desligada: regra minima da bl-2 entre chaves (JSON valido por si), botao "Copiar regra" (pasteboard), onde colar + commit, "acrescente `land` dentro de `factory`" quando ja ha `factory`, e que `tests: "smoke"` exige o `smoke` do topo. Ligada: `tests`/`mode`, nada a copiar. Arquivo ilegivel: o erro, nada a copiar.
- Testes: `LandRuleHintTests` (7, inclui a regra copiada mesclada passando por `ProjectWorkConfig.parse` e o cliente fake so vendo `--show`), mais `BayAutoPinExpectTests.showCarriesTheLandRuleState`. `check-bay-land-ux.sh bl-3`, lint e arquitetura passam.
- Memoria usada: c48d2762 (a regra vale pela base commitada do cercado).
