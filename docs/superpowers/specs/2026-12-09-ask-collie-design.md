# Ask Collie: pedir em texto livre na paleta (`⌘P` + `@`)

Data: 2026-12-09. Estado: aprovado pelo dono (2026-12-09), com catálogo de ações e ondas.

## Intenção

O dono abre a barra, escreve o que quer e o Collie monta o trabalho. O caso que motivou: "Abra dois paddocks: um para
o live-show-react e outro para o live-show-orchestrator, delegue X para o front e Y para o back". Hoje isso é criar
cada paddock, abrir cada terminal e colar cada tarefa à mão.

## Objetivos

- `⌘P` abre a paleta (a mesma do `⌘K`; `⌘K` continua valendo). Texto que começa com `@` é um pedido ao Collie.
- O pedido vira um plano que o dono vê antes. Nada é criado sem o segundo `↩`.
- Um pedido pode criar vários paddocks, de repositórios diferentes, com um ou mais agentes em cada, cada um com sua
  tarefa.

## Fora do escopo (onda 1)

- Apagar, land, merge, push, dismiss ou qualquer ação destrutiva.
- Um agente permanente "Ask Collie" ou conversa de ida e volta na barra.
- Executar sem confirmação. Dar poder novo a agentes ou Shepherds.
- Ligar os agentes criados entre si (conexões; onda 2) e marcar algum como Shepherd.

## Catálogo de ações

A barra e o planejador não conhecem funcionalidades, só um catálogo. O plano é uma lista **ordenada** de passos, cada um
uma ação do catálogo com seus parâmetros. Funcionalidade nova = uma entrada, sem mexer na barra nem no planejador.

Cada entrada declara: id, descrição e parâmetros (o que o modelo lê; o JSON Schema e as instruções saem do catálogo),
nível, validação (pura), linha de prévia e execução (no app, como dono). Um passo pode usar o que um anterior criou
(abrir agente num paddock do mesmo plano), e a validação considera isso.

| Nível | Confirmação |
|---|---|
| leitura | roda direto |
| cria ou envia | um `↩` para o plano inteiro |
| destrutiva | confirmação item a item |

Ação fora do catálogo é recusada. Nada entra no catálogo em bloco a partir de `Commands.all`: alguns comandos são só de
Shepherd e o app roda como dono, então cada ação é escolhida e adaptada uma a uma.

Onda 1: `paddock.create`, `agent.open` (com tarefa), `go.to`. Os outros níveis entram no tipo quando a primeira ação
deles chegar.

## Ondas

1. **Catálogo e barra**, com o caso que motivou (esta spec).
2. Delegar em agente já aberto, conectar agentes (e quadro de recados), abrir painéis e dispositivos.
3. Perguntas só de leitura. Pedem duas chamadas (uma escolhe o que ler, outra responde); a lista do `collie_run`
   (`ReadOnlyAPI.commands`) é a base.
4. Rebanhos, cartões do quadro, laço, fechar o dia (land e excluir, nível destrutivo).

Ditado por voz e menções com autocompletar (`@back`) ficam para depois das ondas. Cada onda tem sua própria spec curta e
só começa depois do uso real da anterior.

## Abordagens consideradas

1. **O modelo planeja, o app executa (escolhida).** Uma chamada sem ferramentas devolve um plano em formato fixo; o app
   executa como dono. Sem permissão nova, com prévia. Limite: só faz as ações que o plano descreve.
2. **Um terminal "Ask Collie" permanente** com as ferramentas MCP. Faz mais coisas, mas `paddock.create --repo` é só do
   dono (um Shepherd cria a partir da própria pasta), então o caso que motivou exigiria dar poder de dono a um agente, e
   sem prévia.

## Fluxo

1. `⌘P`, o dono digita `@ …`, `↩`. A barra mostra "planejando…". `esc` cancela (e mata a chamada).
2. A barra mostra o plano, uma linha por agente: paddock (novo ou existente), repositório, preset, e a **tarefa inteira**
   (quebra em várias linhas, sem cortar).
3. `↩` executa; `esc` volta ao texto para reescrever. Não há edição linha a linha na v1.
4. A barra mostra o estado de cada passo (feito, falhou e por quê). Terminado tudo sem erro, fecha e vai para o primeiro
   paddock novo. Fechar a barra durante a execução não a interrompe; erro vai para o alerta que o app já usa.

## Partes

### Planejador (daemon, comando `ask.plan`, só admin)

- Só app/CLI do dono (`adminOnly`); fora do MCP.
- Reaproveita `ClaudeCuratorRunner` (`Sources/CollieDaemonKit/Curator/CuratorRunner.swift`): `claude -p` sem ferramentas,
  sem MCP, `--json-schema`, em diretório temporário vazio e no perfil Seatbelt, com o login do dono. Modelo `sonnet`.
- Entrada: o texto do pedido; os repositórios candidatos (nome e caminho); os paddocks existentes (nome, repositório); os
  nomes de terminais em uso; os presets disponíveis. Nada do conteúdo dos arquivos. Isso vai para a Anthropic.
- Cobrança (decisão minha, segue a regra do curador): passa pelo mesmo portão (`Curator.admit`). Login cobrado por uso
  ou não reconhecido só roda depois do consentimento do dono; sem ele a barra diz onde confirmar. Usar o runner direto
  pularia a regra.
- Saída (formato fixo, gerado do catálogo):
  ```json
  {"steps": [{"action": "paddock.create", "name": "front", "repo": "/abs/live-show-react"},
             {"action": "agent.open", "paddock": "front", "name": "front", "preset": "claude", "task": "…"}],
   "question": null}
  ```
  `question` preenchida (pedido ambíguo, repositório não achado, ação fora do catálogo): a barra mostra o texto e volta
  ao campo, sem plano. As instruções mandam a tarefa seguir as palavras do dono, sem inventar requisito.

### Repositórios candidatos

Os `repoRoot` dos paddocks existentes e a última pasta usada em "Novo cercado"; para cada um: ele mesmo, os repositórios
git filhos diretos e os irmãos. (O caso do dono: `live-show/` é um repositório com `live-show-react/` e
`live-show-orchestrator/` dentro.) Sem varrer o disco. Não achou: o plano responde com `question`, e o dono pode escrever
o caminho no pedido.

### Validação (daemon, antes de mostrar; função pura, testável)

Plano rejeitado com mensagem clara se: repositório fora dos candidatos e não escrito no pedido, ou não é git; ação fora do
catálogo; nome de paddock inválido (`PaddockManager.validate`) ou já em uso em `paddock.create`; `agent.open`
em paddock que não existe nem é criado por um passo anterior; nome de
terminal repetido no plano ou já registrado, **vivo ou morto** (`admin.spawn` relança e substitui um registro morto de
mesmo nome); preset desconhecido; tarefa vazia; mais de 4 paddocks ou 8 agentes.

### Execução (app)

Passos em ordem: `paddock.create` usa `DaemonClient.createPaddock` (worktree); `agent.open` usa `DaemonClient.spawn` no
paddock, `cwd` = a pasta do paddock, `sandboxed`, não Shepherd. A tarefa é entregue pelo daemon: `admin.spawn` ganha um
argumento `prompt`, injetado como o `summon` já faz (`asks.inject`, que recusa num pedido de aprovação aberto). Falha de
injeção volta como `promptError` e aparece no passo, com a tarefa disponível para copiar.

Diálogo de confiança do Claude (decisão minha): a confiança de uma pasta vale para as de dentro, e o paddock fica em
`<repo>/.collie/paddocks/`, então um repositório já confiado não pergunta de novo. Num repositório nunca confiado o
diálogo aparece, `inject` recusa e o passo vira `promptError`. A v1 **não** confia pastas sozinha nem segura a tarefa.
Risco com Codex: o detector não reconhece um diálogo de confiança dele; conferir na verificação manual.

Falha num passo não desfaz o que já foi criado. Passos que dependem do que falhou são pulados; os outros seguem.

### Paleta

`CommandPalette` ganha o modo `@`: o filtro de comandos dá lugar à linha "↩ pedir ao Collie", e depois ao plano. O campo
aceita texto longo (várias linhas na largura atual). A máquina de estados (digitando, planejando, plano, pergunta,
executando) fica num tipo puro, fora da view.

## Erros

`claude` ausente ou sem login, limite de uso, tempo esgotado (60 s) e resposta ilegível já têm mensagens no runner: a
barra mostra a mensagem e mantém o texto digitado.

## Testes

Sem gastar token: o runner é injetado (`CuratorRunner` falso). Catálogo (esquema gerado, ação desconhecida
recusada), validação do plano, candidatos (árvore temporária),
máquina de estados da barra, executor com cliente falso (ordem, falha parcial, `promptError`), `ask.plan` recusado para
token de terminal e ausente do MCP, `admin.spawn` com `prompt`. Rodar só por `--filter`. Verificação final manual pelo
dono com o caso do showon.

## Fica para quem constrói

Nomes dos tipos, layout das linhas do plano, texto das instruções do planejador, divisão em fatias.
