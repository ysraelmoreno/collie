# cr-1: API tipada (`.d.ts`) gerada dos comandos + ferramenta MCP `collie_api`

Leia `README.md` desta pasta e `Sources/CollieProtocol/MCPSchema.swift` (como os comandos viram ferramentas: copie a mesma regra de visibilidade).

## O que construir
1. **Alvo novo `CollieRunKit`** (`Sources/CollieRunKit/`, so Foundation e `CollieProtocol`; regra nova em `scripts/ci/architecture-rules.txt` proibe AppKit/SwiftUI nele). Nesta fatia so o gerador; o sandbox entra na cr-2.
2. **`DtsGenerator`** (puro): recebe `[CommandSpec]` e devolve declaracoes TypeScript. Convencoes:
   - namespace = a primeira parte do nome do comando (`work.status` -> `collie.work.status(...)`; `paddock.list` -> `collie.paddock.list(...)`); a funcao e o resto, em camelCase (`work.task.add` -> `collie.work.taskAdd`).
   - parametros: um unico objeto `{ ... }`; `required` vira campo obrigatorio, os demais `?`; `kind` `.int` -> `number`, `.flag` -> `boolean`, `.list` -> `string[]`, outros -> `string`. O `help` do parametro e o `summary` do comando viram comentarios `/** ... */`.
   - retorno `Promise<any>` (o daemon devolve JSON livre; nao invente tipos que o codigo nao garante).
   - a mesma visibilidade de `MCPSchema.tools`: so `exposedToMCP`, so `shepherdOnly` para Pastor, e os `ownerOnlyParams` ficam de fora do tipo (o campo nem aparece).
   - nomes que viram identificador invalido ou colidem apos o camelCase: erro explicito no gerador (nao silencie); o teste cobre todo `Commands.all`.
   - comentarios de plug-in externo (`source != .builtIn`) levam o mesmo prefixo `[plug-in <id>]` e o corte de 200 caracteres de `MCPSchema.tools`: texto de autor externo e dado, nao instrucao.
3. **Ferramenta MCP `collie_api`** (em `MCPServer`, ao lado das demais; a lista `tools/list` a inclui sempre): sem argumento devolve o **indice** (cada namespace, quantas funcoes, uma linha de resumo); com `namespace` devolve a declaracao daquele namespace; com `search` devolve as funcoes cujo nome ou resumo casa. Isso e a "navegacao sob demanda" que o artigo deixa para depois: o contexto nao carrega a API inteira.
4. **Nada de execucao nesta fatia.** `collie_api` so le o catalogo.

## Criterios de aceite
- Suite `CollieRunDtsTests` (>= 10): mapeamento de tipos (int, flag, list, string), obrigatorio/opcional, camelCase de nomes com varios pontos, `ownerOnlyParams` ausente, `shepherdOnly` so com `shepherd: true`, plug-in externo com prefixo e corte, colisao/identificador invalido vira erro, o gerador cobre **todo** `Commands.all` sem lancar, saida deterministica (mesma entrada, mesmos bytes), indice por namespace, busca.
- Teste de `MCPServer`/`collie mcp` (o padrao dos testes existentes, ver `PluginRegistryTests`/`CommandsTests`): `tools/list` inclui `collie_api`; `tools/call` com e sem `namespace`.
- `scripts/check-collie-run.sh cr-1` passa; `lint.sh` e `check-architecture.sh` passam.

## Resultado
Tentativa 2 (2026-12-06): feito. `scripts/check-collie-run.sh cr-1` passa (12 testes em `CollieRunDtsTests`);
`MCPTests/mcpCollieApi`, `mcpListsTools` (a lista esperada ganhou `collie_api`) e `mcpListsShepherdToolsWithShepherdEnv`
passam; `lint.sh` e `check-architecture.sh` passam.
- Alvo `CollieRunKit` (`DtsGenerator`), regras `forbid-import CollieRunKit AppKit|SwiftUI|Cocoa`.
- `collie_api` em `MCPServer`: as specs vistas sao as de `MCPSchema.tools(shepherd:plugins: reach)` (o mesmo alcance de
  `tools/list`), entao o gerador recebe ja filtrado e refiltra `exposedToMCP`/`shepherdOnly` por conta propria.
- Decisoes (laco autonomo, ninguem para perguntar):
  - o catalogo tem `ask` e `ask.result`: comando de uma palavra vira a **assinatura de chamada** do proprio namespace
    (`collie.ask(args)` ao lado de `collie.ask.result(args)`); no indice aparece como `()`.
  - forma `declare const collie: { ns: { fn(args): Promise<any> } }` e nao `declare namespace`: palavra reservada
    (`artifact.new`) continua membro valido.
  - hifen tambem vira camelCase (`artifact.import-claude` -> `importClaude`); parte vazia, nao-identificador ou colisao
    lanca `DtsGenerator.Failure`. Parametro com hifen fica entre aspas (o daemon espera o nome original).
  - `*/` no texto de comentario e escapado e quebras de linha achatadas: texto de plug-in externo nao fecha o comentario.
- Memoria: `collie memory search` para cr-1, collie_api e collie-run voltou vazio; nenhum id citado.
