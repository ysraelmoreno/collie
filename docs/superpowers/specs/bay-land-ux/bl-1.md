# bl-1: o pre-check do `bay land` nao quebra por sandbox e falha de ambiente nao vira "bloqueado por testes"

Achado (relato do dono, 2026-11-30, baia `generative-ui`): `collie bay land` de dentro de um terminal do Collie fez o build do pre-check falhar com `You don't have permission to save the file 'repositories' in the folder '.build' (.collie/paddocks/precheck-<id>/.build) ... Operation not permitted`, e a baia foi para `bloqueado` **sem nenhum teste ter rodado**: uma falha de ambiente virou veredito de "testes falharam".

Codigo (confira cada nome antes de usar): `BayLandCommands.swift` ~:393-404 monta o runner do pre-check **sob o perfil de sandbox de um Pastor do cercado** (`SandboxLaunch.profileFile`, `RouterLoopHost.runCheck(... profile: ...)` roda `/usr/bin/sandbox-exec -f <perfil>`); `Work/BayPrecheck.swift` (`BayPrecheckRunner.run/body`, `LaneWorktree.createPrecheck`) roda os testes num worktree temporario `precheck-<id>` que **o perfil do Pastor nao deixa gravar** (a escrita permitida e a do terminal/projeto dele). Um teste de build que escreve `.build` ali toma EPERM, e `body` o conta como `.blocked(BayBlock)` (testes falharam).

Sem relogio real nem sleep novo; so `swift test --filter` por nome. **Nao rode `SandboxGrantTests`/`SandboxProfileTests` nem a suite inteira** (sandbox-exec de verdade falha dentro de terminal do Collie): teste o perfil como **texto** e o runner por **fake** (`BayCheckRunner`, ja existe). Check: `scripts/check-bay-land-ux.sh bl-1` (nao o altere). O laco preenche so `## Resultado`. Se a causa nao se confirmar no codigo, pare e escreva em `## Resultado` o que viu.

## O que construir
- **O perfil do pre-check concede escrita ao worktree do pre-check** (e so a ele): o runner de `BayLandCommands` ~:393 gera, por chamada, um perfil igual ao do Pastor mais `(allow file-write* (subpath "<precheck worktree>"))` (incluindo o `.build` dentro dele), grava-o na pasta do daemon e o remove ao fim. Reuse o gerador de perfil que ja existe (`SandboxProfile`/`SandboxLaunch`: procure como `SandboxRoots` acrescenta raizes gravaveis) em vez de editar texto na mao. Nada fora desse subpath ganha escrita.
- **Sonda de gravacao antes dos testes:** em `BayPrecheckRunner.body`, antes do comando de testes, o runner (o mesmo perfil) tenta criar e apagar um arquivo no worktree do pre-check. Se a sonda falhar, devolve `.failed(<mensagem de ambiente>)` (a `Outcome.failed` ja existe: "nada a registrar"), **nunca** `.blocked`. A mensagem diz o caminho e a causa ("o pre-check nao consegue gravar em <dir> sob o perfil de sandbox: falha de ambiente, nenhum teste rodou"). A baia **volta ao estado anterior** (`pronto`), nao fica `bloqueado`, e o `bay land` devolve esse erro ao chamador.
- Uma falha **depois** da sonda ok (os testes de fato falharam) continua `.blocked` como hoje.
- Nao mude o resto: a regra "pre-check nunca roda sem sandbox" (`BayLandCommands` ~:401) fica.

## Criterios de aceite (suite `BayPrecheckEnvTests`, pelo menos 7 testes)
- O texto do perfil gerado para o pre-check **contem** a escrita no subpath do worktree do pre-check e **nao contem** escrita em nenhum outro caminho novo (compare com o perfil do Pastor sem o extra: a diferenca e so essa linha).
- Runner fake cuja **sonda** falha com EPERM: o resultado e `.failed` com a mensagem de ambiente; a baia fica em `pronto`; o estado nunca e `bloqueado`; nenhum teste foi executado (o fake conta as chamadas: so a sonda).
- Runner fake cuja sonda passa e cujos testes falham: `.blocked` como antes (nao regrediu).
- Runner fake cuja sonda passa e cujos testes passam: `.green`.
- O worktree do pre-check e o perfil temporario sao removidos em todos os casos (sonda ok, sonda falha, testes falham, cancelamento).
- `bay land` chamado por um terminal **com sandbox** nao falha por EPERM no pre-check (usa o fake com o perfil gerado; nao rode sandbox-exec real).
- `scripts/ci/lint.sh` e `scripts/ci/check-architecture.sh` passam; nenhum `Task.sleep`/`waitFor(`/`sleep` novo (a catraca de testes barra).

## Resultado
Causa confirmada no codigo: `bayRunner` (`BayLandCommands.swift`) rodava o pre-check com o perfil do Pastor
(`SandboxLaunch.profileFile`), que so grava no projeto dele; o worktree `precheck-<id>` ficava sem escrita e
`BayPrecheckRunner.body` contava o EPERM do `.build` como `.blocked(.testes)`.

- `BayPrecheckProfile` (`Work/BayPrecheck.swift`): por chamada, o perfil do Pastor + por ultimo
  `(allow file-write* (subpath "<worktree do pre-check>"))` (aspas de `SandboxProfile.q`, caminho resolvido), gravado 0600
  em `<root>/sandbox/precheck-<uuid>.sb` e removido ao voltar, lancar ou cancelar. Decisao: estende o perfil ja
  renderizado do Pastor em vez de reconstruir o `SandboxInput` (grants e modo do terminal nao sao refeitos aqui; no
  Seatbelt a ultima regra que casa vence).
- `BayCheckRunner.probeWrite` (padrao `nil` para fakes): `GatedCheckRunner` cria e apaga `.collie-precheck-probe` no
  worktree pelo mesmo `exec`/perfil. Sonda falhou → `.failed("o pre-check nao consegue gravar em <dir> ... falha de
  ambiente, nenhum teste rodou")`: baia volta a `pronto`, `bay land` devolve `unavailable`. Falha depois da sonda ok
  segue `.blocked`. A regra "pre-check nunca roda sem sandbox" ficou.
- `BayPrecheckEnvTests`: 8 testes (texto do perfil vs perfil real do Pastor, sonda EPERM, testes vermelhos, verde,
  cancelamento, perfil temporario removido, runner com forma de sandbox, `bay land` deixando a baia `pronto`).
- `scripts/check-bay-land-ux.sh bl-1`: ok. `scripts/ci/lint.sh` e `check-architecture.sh`: ok.
- Tentativa 1 falhou por erro de compilacao nos testes (o `error: fatalError` do SwiftPM esconde a causa; rode
  `swift test --filter` e procure `error:`). Memoria: `collie memory search` nao trouxe nada para bl-1/bay*/precheck.
