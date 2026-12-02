# rv-2: os testes de rebanho quebraram com a rv-1 (papel "nao entregue" com um claude falso sem hooks)

Achado (CI da main `c0335b3d`, run 46359093617, 2026-11-30): 3 suites falham com o mesmo erro, em ~40 s por teste (o atraso do readyMax + 3 retentativas):
`HerdApplyTests` (11 issues), `DesignCommandTests` (3: herdRollbackKeepsDesignFile, herdApplies...), `SandboxRootsTests` (herdCwdOutsideProjectRefused, 2). Erro: `terminal x-pastor: papel nao entregue: 'x-pastor' did not submit the prompt ... diagnosis: load 8.16; terminal 39.1 s old; sessionHooked false; 4 Enter at 0.3, 18.4, 22.4, 30.5 s after the paste`.

Causa (confirmada no codigo): a rv-1 fez `AskCoordinator` (~:1072, "rv-1: a Claude with no SessionStart yet is still coming up, not a submitted prompt") exigir `sessionHooked` (um `SessionStart`/`UserPromptSubmit` chegou ao daemon) como prova de envio; sem ele, espera `limits.readyMax`, reenvia o Enter 3 vezes e falha. O `claude` falso de `HerdApplyTests.swift` (um script `claude` no PATH que faz `exec fake-agent.sh`, ~:21) **nunca dispara esses hooks**. As suites que ja passam (`AskTests`, `RemoteAskTests`, `WorkChatCommandTests`, `AskClockTests`) tem alguma forma de dar prova de envio: descubra qual (helper compartilhado? chamada direta a `sessionHooked`/`submitted` do coordenador? hook enviado pelo fake?) e **reuse a mesma** nas suites de rebanho; nao invente um mecanismo novo.

**Nao mude o comportamento do produto da rv-1** (um Claude sem hook continua sem prova de envio; isso e o conserto do reviewer preso). Conserte **os testes**: eles precisam representar um Claude com hooks funcionando. Se, ao ler o codigo, voce concluir que o `HerdApplier` entrega o papel a agentes que **legitimamente** nao tem hooks (por exemplo o que nao e Claude/Cursor), pare, nao altere o produto, e escreva em `## Resultado` qual agente e o que viu (o dono decide).

Sem relogio real nem sleep novo; so `swift test --filter` por nome, **sem** a suite inteira e **sem** `SandboxGrantTests`/`SandboxProfileTests`. Check: `scripts/check-review-submit.sh rv-2` (nao o altere); ele comeca vermelho (o CI acima e a prova: as 3 suites falham na main). O laco preenche so `## Resultado`.

## Criterios de aceite
- `HerdApplyTests`, `DesignCommandTests` e `SandboxRootsTests` passam por `--filter`, **cada teste em segundos** (nada perto dos 40 s de hoje: o fake agora da prova de envio logo no primeiro Enter).
- Nenhuma suite que ja passava deixa de passar: rode tambem `--filter AskTests --filter RemoteAskTests --filter WorkChatCommandTests --filter ReviewSubmitHardeningTests`.
- Um teste novo em `ReviewSubmitHardeningTests` (ou numa suite `HerdDeliveryTests`) mostra o contrario: um terminal de rebanho **sem** nenhum hook continua dando "papel nao entregue" (a rv-1 segue valendo), e **com** o hook entrega no primeiro Enter.
- `scripts/ci/lint.sh` e `scripts/ci/check-architecture.sh` passam; nenhum `Task.sleep`/`waitFor(`/`sleep` novo (a catraca de testes barra).

- **Achado da revisao da tentativa 2 (corrija):** o teste que diz "com hook" nao exercia o hook (nao liga `COLLIE_FAKE_CLAUDE_HOOKS`, marca `sessionHooked`/`promptSubmitted` a mao). A tentativa 2 passou no check; a 3 tentou o hook real e nao fechou. **Caminho pedido:** mantenha a correcao da tentativa 2 para as suites de rebanho e **renomeie e reescreva o doc** desse teste para dizer so o que ele prova (a prova de envio chega e o papel e entregue no primeiro Enter), sem afirmar o caminho do hook. O teste de "sem hook continua dando papel nao entregue" fica.
## Resultado
(o laco preenche)
