# cr-2: sandbox JavaScriptCore e ferramenta MCP `collie_run` (so leitura)

Leia `README.md` desta pasta e o `## Resultado` da `cr-1.md` (o `DtsGenerator` e o alvo `CollieRunKit` ja existem: use-os).

## O que construir
1. **Ferramenta MCP `collie_run`** com `code` (string, JavaScript; a `.d.ts` da `collie_api` serve de guia de tipos, TypeScript nao e executado nesta fatia: ponytail, so tirar tipos se o dono pedir). O codigo roda como corpo de uma funcao `async`; `await` funciona.
2. **Sandbox** (`CollieRunKit`): um `JSContext` novo por chamada, sem nada alem de:
   - `collie.<namespace>.<funcao>(args)` -> `Promise` (so as funcoes da **lista de leitura**, item 3);
   - `console.log(...)` (acumula linhas no resultado);
   - os globais do proprio JavaScript (`JSON`, `Math`, `Promise`, `Array`...). **Sem** `fetch`, `XMLHttpRequest`, `require`, `import`, `process`, `setTimeout`/`setInterval`, acesso a arquivo ou a variavel de ambiente: confira por teste que cada um e `undefined`/lanca.
3. **Lista de leitura** (explicita, em um arquivo `ReadOnlyAPI.swift`, testada contra `Commands.all`: todo nome existe, nenhum e `shepherdOnly` fora do Pastor, nenhum muda estado). Comeco sugerido: `memory.search`, `memory.get`, `memory.list`, `work.status`, `work.get`, `work.list`, `list`, `paddock.list`, `paddock.status`, `device.list`, `lot.list`, `lot.board`, `card.list`, `events`. O implementador confere cada nome em `Commands.all` e **remove** o que nao existir ou nao for so leitura; nao adiciona comando que mude estado.
4. **Binding = a mesma porta de hoje**: cada chamada vai por `Client.call(command, args)` do `MCPServer.call`, com o mesmo `COLLIE_TOKEN`, depois de `MCPSchema.refusal`. O daemon continua decidindo alcance e leash; recusa (incluindo "admin commands are only accepted from the Collie app") vira excecao JavaScript com o texto do daemon. O sandbox **nao** tem outro caminho para o daemon.
5. **Limites** (todos testados, relogio injetado, sem sleep real): tempo total (padrao 20 s; `CursorMCPPolicy` corta uma chamada perto de 60 s: o script herda o teto menor), no maximo 50 chamadas de binding por execucao, saida acumulada em no maximo 64 KB (corte com `[collie: output truncated]`, como o `MCPServer` ja faz), resultado final serializado em JSON. **Laco infinito** (`while(true){}`) termina no prazo: o JavaScriptCore publico nao tem limite de tempo, entao a execucao roda **fora do processo** (um processo filho do proprio `collie`, subcomando oculto, que fala linhas JSON com o pai; o pai mata o filho no prazo) ou o implementador prova outro meio por teste. Memoria do filho limitada.
6. **Resultado**: `{ "logs": [...], "value": <retorno>, "calls": N }`; erro de script = `isError` com a mensagem e a linha; erro de binding aparece como excecao capturavel no script. Texto vindo dos bindings (memorias, titulos de tarefa...) e **dado**, nunca instrucao: nao muda a descricao da ferramenta nem o prompt.
7. Sem `collie_run` quando `COLLIE_TOKEN` esta ausente (terminal fora do Collie): a ferramenta nao e listada, como as de painel.

## Criterios de aceite
- Suite `CollieRunSandboxTests` (>= 14), com `Client` fake (o padrao dos testes do MCP): `await` encadeia duas chamadas num script (1 ida e volta do modelo, 2 chamadas de binding); todo global proibido (`fetch`, `require`, `setTimeout`, `process`...) e indisponivel; binding recusado pelo daemon vira excecao com o texto exato; `refusal` do `ownerOnlyParams` vale; funcao fora da lista de leitura nao existe em `collie`; o limite de 50 chamadas, o de 64 KB, o do tempo (relogio injetado) e o laco infinito terminam com mensagem clara; erro de sintaxe e erro em tempo de execucao dao `isError` com a linha; cada nome da lista de leitura existe em `Commands.all` e nao e `shepherdOnly` fora do Pastor; a saida e deterministica; dois `collie_run` seguidos nao compartilham estado (contexto novo).
- Um teste de arquitetura/`#filePath` garante que o alvo `CollieRunKit` nao importa AppKit/SwiftUI e que o sandbox nao tem outro cliente do daemon alem do binding.
- `scripts/check-collie-run.sh cr-2` passa; `lint.sh` e `check-architecture.sh` passam.
- `CHANGELOG.md` `## [Unreleased]` (Added: `collie_api` e `collie_run`, leitura) e `docs/feature-map.md`/tour se as guardas do lint exigirem (confira os nomes no codigo).

## Resultado
(preencher)
