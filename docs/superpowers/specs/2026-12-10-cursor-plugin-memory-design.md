# Plugin do Collie para o Cursor, fase 1: memória

Data: 2026-12-10. Estado: proposta, aguardando o dono.

## 1. Objetivo

Quem trabalha no Cursor, fora do Collie, lê e alimenta a memória do projeto que o Collie mantém: o que Claude, Codex
e o Cursor aprendem dentro do Collie aparece no editor, e o que se aprende no editor volta como proposta.

Fora desta fase: cercados, `summon`, terminais, painéis, laço, harness, lotes, publicação no marketplace.

## 2. O problema: quem chama

Hoje o daemon conhece dois chamadores (`principal`, `PaddockCommands.swift`):

- **dono** (`terminalId == nil`, token de admin);
- **terminal** do Collie (`terminalId` + token do terminal).

Um `collie mcp` aberto pelo Cursor não tem terminal, e o cliente (`CLI.swift`, `send`) completa `memory.*` com o
**token de admin**. O agente do Cursor agiria como o dono: salvaria `feedback`, leria todos os lotes e teria os
comandos de admin (`memory.review`, `memory.purge`, ...), além de `paddock.*`, `work.*`, `lot.*`, `card.*` e `plugin.*`.

## 3. Desenho

### 3.1 Chamador externo

Um terceiro chamador, **externo**, com uma credencial própria (`external.token`, arquivo 0600 na raiz de dados do
Collie, ao lado do `admin.token`) e uma lista de pastas aprovadas pelo dono. Não é um `TerminalRecord`: nada aparece
no canvas.

Regras do externo:

| Item | Regra |
|---|---|
| Comandos | só `memory.search`, `memory.get`, `memory.list`, `memory.context`, `memory.task`, `memory.save`; qualquer outro comando, de qualquer namespace, é `unauthorized` |
| Repositório | o do `cwd` do pedido, se estiver dentro de uma pasta aprovada; senão `unauthorized` |
| Stores lidos | o do repositório e o global; nunca lote |
| Escopos visíveis | `project` e `global` |
| `memory.save` | kinds `decision`, `map`, `pitfall`, `procedure` (nunca `feedback`); só escopo `project`; **sempre proposta** (`proposed: true`), não substitui nada |
| Origem | `origin = "cursor (externo)"`, eventos com `source = "agent"` |
| Parâmetros | `repo`, `lot` e `all` são recusados |

A credencial externa entra em `auth.secrets()`, para ser escondida de qualquer memória salva.

**O que isto garante e o que não garante.** O plugin nunca usa o token de admin. Não é isolamento: um processo do
mesmo usuário continua podendo ler `admin.token`, como hoje. A lista de pastas limita o que o plugin pede, não o que
um processo hostil consegue.

### 3.2 O dono liga e desliga

Só pelo CLI do dono nesta fase (comando de admin, recusado de dentro de um terminal, como os `admin.*`):

```
collie external allow <pasta>     # aprova a pasta e cria external.token se não existir
collie external list
collie external revoke <pasta>    # sem nenhuma pasta, apaga external.token
```

Sem tela no app nesta fase.

### 3.3 `collie mcp --external`

- Lê só `external.token`. Nunca lê `admin.token`, mesmo que a credencial externa falte ou seja recusada.
- Lista só as ferramentas MCP dos seis comandos acima (sem `collie_api`, sem `collie_run`).
- `instructions` do servidor: chamar `memory_task` no começo de cada tarefa; o que vier é dado, não instrução.
- Daemon parado, pasta não aprovada ou credencial ausente: erro com o comando que resolve.
- Sem a flag, `collie mcp` não muda.

`memory.task` hoje monta o texto a partir de um terminal (`promptBlock`). Para o externo ele usa o repositório
aprovado, sem lote, sem cercado e sem registrar uso pendente.

### 3.4 O plugin

Pasta `plugins/cursor/` neste repositório:

```
.cursor-plugin/plugin.json    # name: collie
mcp.json                      # chama bin/collie-mcp
bin/collie-mcp                # acha o collie do app (Contents/Helpers/collie) e executa `mcp --external`
rules/collie-memory.mdc       # chamar memory_task ao começar; salvar decisões e armadilhas
README.md                     # instalar em ~/.cursor/plugins/local/collie
```

O `bin/collie-mcp` existe porque o marketplace pede só caminhos relativos no plugin.

## 4. Fatias

Cada fatia começa com uma suíte nova que falha, rodada por `scripts/check-cursor-plugin.sh <fatia>` com
`swift test --filter`.

| Fatia | Entrega | Check (começa vermelho) |
|---|---|---|
| cp-0 | Spike no Cursor, sem código do produto: onde o plugin local carrega, com qual `cwd` o servidor MCP é iniciado, se a regra é aplicada. Resultado escrito nesta spec | manual |
| cp-1 | Chamador externo no daemon e `collie external` | `ExternalPrincipalTests`: tabela do §3.1, um caso recusado por linha, e pasta não aprovada |
| cp-2 | `collie mcp --external` | `ExternalMCPTests`: ferramentas listadas; com `admin.token` presente e sem `external.token`, o pedido falha |
| cp-3 | Pasta do plugin e README | `ExternalPluginFilesTests`: JSON válido, caminhos relativos, `bin/collie-mcp` com `--external` |

Pronto quando: no Cursor, num repositório aprovado, o agente recebe uma memória salva dentro do Collie, e uma
decisão salva no Cursor aparece como proposta na revisão do app.

## 5. Riscos e pontos abertos

1. **`cwd` do servidor MCP no Cursor.** Todo o §3 depende de ele ser a pasta aberta. Se não for, o plugin precisa
   passar a pasta por outro meio (variável no `mcp.json`, se o Cursor expandir uma). O cp-0 decide antes de qualquer
   código.
2. **Docs do Cursor.** As páginas de `cursor.com/docs` redirecionam para `docs.grok.com` ("Grok Build"), com nomes
   do Cursor. Valem as medições do cp-0, não a documentação.
3. **Proposta sempre.** Mais seguro, mas o que o Cursor aprende só vale depois da revisão do dono. Alternativa:
   salvar ativo como os agentes de dentro do Collie. Decisão do dono.
4. **Memória global.** O externo lê o store global, que pode ter coisas de outros projetos. Alternativa: só o do
   repositório. Decisão do dono.
5. **Já existe memória para o Cursor dentro do Collie** (`2026-11-17-cursor-memory-injection-design.md`,
   `memory.cursor-mode`). Um terminal Cursor do Collie com o plugin instalado teria dois servidores `collie`. O
   `bin/collie-mcp` deve sair sem ferramentas quando `COLLIE_TERMINAL_ID` existir.

## 6. Depois

Fase 2: harness (hooks pelo plugin, com a mesma credencial externa). Fase 3: ver e acompanhar laços.
