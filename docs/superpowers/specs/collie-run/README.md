# collie-run: o agente escreve um script contra uma API tipada do Collie (ideia do "Code Mode" da Cloudflare)

Origem: https://blog.cloudflare.com/code-mode/ (Varda e Pai, 2025-09-26). Tese: modelos escrevem TypeScript/JavaScript melhor do que chamam dezenas de ferramentas; uma ferramenta "rodar codigo" contra uma API tipada deixa o agente **encadear chamadas sem voltar ao modelo a cada passo** (menos tokens, menos tempo) e tira o catalogo gigante de ferramentas do contexto. O sandbox nao tem rede nem chaves: cada servico e um *binding* que chama de volta o supervisor, dono dos tokens. O artigo nao traz benchmark e nao discute o risco do codigo gerado: aqui a seguranca e requisito, nao detalhe.

## Por que no Collie
- O MCP do Collie (`Sources/collie/MCPServer.swift`, `MCPSchema.tools(shepherd:plugins:)`) lista mais de cem ferramentas (`work_*`, `memory_*`, `device_*`, `lot_*`, `paddock_*`...): custo de contexto de todo agente em todo turno.
- O Pastor e o Collie Main orquestram em varios passos (invocar, esperar, ler resultado, decidir, tentar de novo): cada passo hoje e uma ida ao modelo.

## O que NAO e
- Nao e "Collie mode" de mais autonomia de decisao. Autonomia e politica (leash, orcamento, revisores, aprovacao de land) e tem spec propria se o dono pedir. Aqui e **eficiencia e superficie menor**, sem dar poder novo a ninguem.
- Nao e um segundo caminho de permissao. O script **nunca** fala com o daemon por outro meio que nao seja o binding, e o binding usa o mesmo `Client.call(command, args)` do `MCPServer.call`, com o mesmo `COLLIE_TOKEN` do terminal. O daemon decide quem pode o que (alcance, leash, `shepherdOnly`, comandos de admin so do app). `MCPSchema.refusal` (`ownerOnlyParams`) vale igual. Nada de contornar a guarda de admin: um binding recusado devolve o erro do daemon, ao script.

## Fatias
- `cr-1`: gerador da API tipada (`.d.ts`) a partir de `CommandSpec` + ferramenta MCP `collie_api` (indice por namespace e declaracao sob demanda). Puro, sem sandbox.
- `cr-2`: sandbox JavaScriptCore + ferramenta `collie_run`, **so comandos de leitura** (lista fechada).
- `cr-3` (**estacionada**, so se o dono pedir): bindings que mudam estado (`summon`, `wait`, `work.task.add`...), com auditoria por chamada.

## Nomes verificados no codigo (confira de novo antes de usar)
`MCPServer` (enum em `Sources/collie/MCPServer.swift`: `tools/list`, `tools/call`, `call(name:arguments:)`), `MCPSchema.tools(shepherd:plugins:)`/`refusal`/`ownerOnlyParams` (`Sources/CollieProtocol/MCPSchema.swift`), `CommandSpec` (`name`, `summary`, `params: [ParamSpec]` com `name`/`kind` (`.int`, `.flag`, `.list`, string)/`required`/`help`, `shepherdOnly`, `exposedToMCP`, `panelFree`, `mcpName`), `Commands.all`/`Commands.core`, `PluginRegistry.all`, `Client.call` (`CollieClient`), `CursorMCPPolicy` (corta `wait` perto de 60 s para o Cursor: o script herda o teto), `Daemon.notAppMessage` (a guarda de admin). **Nao existe marca de somente-leitura em `CommandSpec`**: a lista de leitura da cr-2 e explicita e testada contra `Commands.all`.

## Regras gerais das fatias
Testes so por `swift test --filter` das suites da fatia; sem relogio real, `sleep` nem porta fixa; sem `Task.sleep`/`asyncAfter` novo em `Sources/` (o lint ratchet reprova: use relogio injetado ou `Timer`); `scripts/ci/lint.sh` e `scripts/ci/check-architecture.sh` passam; cada fatia tem check que comeca vermelho (`scripts/check-collie-run.sh cr-1|cr-2`).
