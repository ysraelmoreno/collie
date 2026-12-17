# Exemplos de fábrica de software

Cada arquivo `.yaml` daqui é um fluxo completo que o Collie lê. Copie um para `<seu-projeto>/.collie/factories/`,
troque os nomes genéricos (`maintainer-a`, `dev-team`, `triage`, `./scripts/test.sh`) pelos seus e abra
**⌘K → "Fábrica de software…"**. Nada liga sozinho: **Ligar fábrica…** mostra o cartão Allow, com o pior caso de
terminais e os avisos em vermelho, e só **Permitir** liga. A referência completa está em
[`docs/referencia.md`](../../docs/referencia.md#fábrica-de-software).

| Arquivo | Fonte | O que mostra |
|---|---|---|
| `feature.yaml` | `github` | Fluxo completo: plano, `expand`, delegação, conferência com juiz, revisão em rodadas e entrega. |
| `github-issues.yaml` | `github` | O menor fluxo útil com issues: corrigir, conferir (comando e juiz), aprovar e entregar. |
| `command-script.yaml` | `command` | Qualquer sistema com um script. Use com `scripts/tasks.sh`. |
| `mcp-server.yaml` | `mcp` | Servidor declarado no `.mcp.json` do projeto, plano e `expand`. Use com `mcp/mcp.json.example`. |
| `folder-inbox.yaml` | `folder` | Quem não tem sistema nenhum: arquivos `.md` numa pasta. Use com `folder-inbox/`. |

## `command`

Copie `scripts/tasks.sh` para `scripts/factory/tasks.sh` do projeto. O Collie chama `sh scripts/factory/tasks.sh` na
pasta do projeto, sem shell, mandando no stdin um JSON com `op` (`discover`, `list`, `claim`, `report`, `close`). O
exemplo responde `discover` (status e rótulos) e `list` (dois itens) e ignora o resto. Troque as respostas fixas pela
consulta ao seu sistema. Os itens precisam ter `id`; o `author` tem de estar em `accept.authors`.

## `mcp`

Copie `mcp/mcp.json.example` para `.mcp.json` na raiz do projeto e troque o servidor pelo seu, mantendo o nome que o
fluxo usa em `server:` (`tasks`). Só servidores locais (stdio); as credenciais ficam na configuração do servidor, nunca
no YAML. **Descobrir** lista as ferramentas do servidor e sugere o mapeamento de listar, reivindicar, informar e encerrar.

## `folder`

Copie `folder-inbox/` para `tasks/inbox/` no projeto. Cada `.md` (título na primeira linha, `# …`) ou `.json` vira um
item; ao andar, o arquivo vai para `doing/`, `done/` ou `failed/` dentro da pasta. A pasta não tem autor, então o
fluxo usa `accept: { unverified: true }`, que aparece em vermelho no Allow.

## Segurança

O texto dos itens é de terceiros: chega ao agente só como arquivo (`item.md`), nunca como instrução. Mantenha
`accept.authors` sempre que a fonte informar o autor.
