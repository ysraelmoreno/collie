# Exemplos de fábrica de software

Cada arquivo `.yaml` daqui é um fluxo completo que o Collie lê. Copie um para `<seu-projeto>/.collie/factories/`,
troque os nomes genéricos (`maintainer-a`, `dev-team`, `triage`, `./scripts/test.sh`) pelos seus e abra
**⌘K → "Fábrica de software…"**. Nada liga sozinho: **Ligar fábrica…** mostra o cartão Allow, com o pior caso de
terminais e os avisos em vermelho, e só **Permitir** liga. A referência completa está em
[`docs/referencia.md`](../../docs/referencia.md#fábrica-de-software).

## `spec` é um arquivo

O `spec` de uma tarefa é o **caminho** de um arquivo do projeto (relativo à raiz, sem `/` inicial nem `..`), lido na
baia do item; não é o texto do prompt. Os exemplos usam `docs/factory/*.md`: copie `prompts/` para `docs/factory/` no
projeto e faça commit (a baia é um worktree git, então o arquivo precisa estar no repositório). O Collie acrescenta ao
fim do prompt onde está o item (`item.md`).

| Arquivo | Fonte | O que mostra |
|---|---|---|
| `feature.yaml` | `github` | Fluxo completo: plano, `expand`, delegação, conferência com juiz, revisão em rodadas e entrega. |
| `github-issues.yaml` | `github` | O menor fluxo útil com issues: corrigir, conferir (comando e juiz), aprovar e entregar abrindo uma PR (`mode: pr`). |
| `command-script.yaml` | `command` | Qualquer sistema com um script. Use com `scripts/tasks.sh`. |
| `mcp-server.yaml` | `mcp` | Servidor declarado no `.mcp.json` do projeto, plano e `expand`. Use com `mcp/mcp.json.example`. |
| `folder-inbox.yaml` | `folder` | Quem não tem sistema nenhum: arquivos `.md` numa pasta. Use com `folder-inbox/`. |

## `command`

Copie `scripts/tasks.sh` para `scripts/factory/tasks.sh` do projeto. Com `command: "sh scripts/factory/tasks.sh"`, o
Collie chama esse comando na pasta do projeto, sem shell, para toda operação, mandando no stdin um JSON com `op`
(`discover`, `list`, `claim`, `report`, `close`). Para usar um comando por operação, troque `command` por `list`,
`claim`, `report`, `close` e `discover` (cada um vale sobre `command`). O exemplo responde `discover` (status e rótulos)
e `list` (dois itens) e ignora o resto. Esses comandos rodam fora do sandbox: o Allow e o **Descobrir** mostram cada
um antes de rodar. Troque as respostas fixas pela
consulta ao seu sistema. Os itens precisam ter `id`; o `author` tem de estar em `accept.authors`.

## `mcp`

Copie `mcp/mcp.json.example` para `.mcp.json` na raiz do projeto e troque o servidor pelo seu, mantendo o nome que o
fluxo usa em `server:` (`tasks`). Só servidores locais (stdio); as credenciais ficam na configuração do servidor, nunca
no YAML. **Descobrir** lista as ferramentas do servidor e sugere o mapeamento de listar, reivindicar, informar e encerrar;
copie o mapeamento para `tools: { list, claim, report, close }` (sem `tools.list` a fábrica não liga).

## `folder`

Copie `folder-inbox/` para `tasks/inbox/` no projeto (o fluxo aponta para ela em `folder:`). Cada `.md` (título na primeira linha, `# …`) ou `.json` vira um
item; ao andar, o arquivo vai para `doing/`, `done/` ou `failed/` dentro da pasta. A pasta não tem autor, então o
fluxo usa `accept: { unverified: true }`, que aparece em vermelho no Allow.

## Segurança

O texto dos itens é de terceiros: chega ao agente só como arquivo (`item.md`), nunca como instrução. Mantenha
`accept.authors` sempre que a fonte informar o autor.
