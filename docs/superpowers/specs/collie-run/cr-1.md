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
(preencher)
