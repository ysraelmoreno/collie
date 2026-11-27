# Andares, onda 6 (etapa 5: PR por clique do dono, `aguardandoPR`, base protegida) Implementation Plan

> **For agentic workers:** execução pelo laço do Collie (`collie work run`): cada tarefa abaixo é um arquivo de spec com um check que começa vermelho (`scripts/check-andares-6.sh p6-1|p6-2|p6-3|p6-4`). Dentro de cada tarefa o ciclo é TDD (teste falhando, implementação, teste passando, commit). Alternativas: superpowers:subagent-driven-development ou superpowers:executing-plans.

**Goal:** Quando a base não aceita landing local (`land.base: "protected"` ou o servidor recusa por proteção), o dono clica "Abrir PR": o daemon empurra **só a branch do andar**, descobre a URL de criação do PR (da saída do git ou montada a partir do remoto), e o andar fica `aguardandoPR` até a base conter o commit, conferido por `git fetch` a pedido do dono ou pelo botão "já foi mergeado". Nunca push automático; nunca vigia em segundo plano.

**Architecture:** Duas peças **puras e testáveis sem rede** (`GitForge`: detectar o provedor e montar a URL a partir do remoto; `PushOutput`: achar a URL nas linhas `remote:` e classificar recusa de proteção) e dois comandos **admin** finos que as usam (`admin.andar.pr`, `admin.andar.pr-check`/`admin.andar.merged`). O push usa o git do daemon (fora do sandbox do agente), refspec explícito `refs/heads/<branch>:refs/heads/<branch>`, sem `--force`. Os testes de git usam um repositório "remoto" **bare local** (`file://`) e, para provedor, o truque `remote.<n>.url` = URL do GitHub com `pushurl` apontando para o bare local: o git empurra para o disco e o código vê o provedor.

**Tech Stack:** Swift 6 (SwiftPM), Swift Testing (`@Suite`, `@Test`), módulos CollieCore, CollieProtocol, CollieDaemonKit; git real em repositórios temporários; nenhuma chamada de rede.

**Spec:** `docs/superpowers/specs/2026-11-26-andares-design.md` ("Fluxo de landing" item 4, "Anti-metas": push sem clique; "Restrições": push e PR são comandos admin; "Validação" etapa 5). Depende das ondas 4 e 5 (`AndarBlock.base-protegida`, `AndarPrecheck`, `Andar.State.aguardandoPR`).

## Global Constraints
- Ondas 1 a 5 existem; **não as repita**. Esta onda não aterrissa localmente: `pr` não é um `mode` de landing (a l4-2 o recusa); o PR é o botão. O `paddock land --mode pr` do cercado (`PaddockManager.swift:127-137`, via `gh`) **não muda**; o PR do andar não usa `gh` (funciona sem o CLI e em Azure/GitLab), e o remoto é `origin` como lá.
- **Nunca push automático**: o único código que roda `git push` é o de `admin.andar.pr`, e só por esse comando admin (token de terminal recusado). Nenhum comando de terminal (Pastor ou agente) empurra, abre PR ou escolhe remoto; `andar.land`, `admin.andar.land` e `admin.andar.answer` nunca chamam `push` (um teste varre os comandos git de cada fluxo).
- O push é de **uma branch**, a do andar (`collie/andar/<nome>`), com refspec explícito: sem `--force`, `--force-with-lease`, `--all`, `--mirror`, `--tags`, `--delete`, sem refspec vindo de parâmetro, sem `--no-verify` (os hooks do repositório rodam; uma recusa de hook é mostrada, não contornada).
- A URL que o app abre vem de: (a) uma linha `remote:` **do mesmo host** do remoto, HTTPS, sem credencial; ou (b) montada por `GitForge` a partir do remoto. Credencial no remoto (`https://user:token@host/...`) **nunca** aparece em resposta, log, card ou URL.
- Provedor desconhecido: mostra a saída do git e a página do remoto (se for HTTPS), **sem adivinhar** um caminho de PR.
- Sem vigia: nada consulta o remoto sozinho (nenhum timer, nenhuma `Task` periódica); `git fetch` só dentro de `admin.andar.pr-check`, a pedido.
- Persistência retrocompatível (campo novo opcional, decode leniente); nome `Andar`/`andarId`; strings novas por `tr(pt, en)`.
- Sem relógio real nem sleep; só `swift test --filter`; nunca a suíte inteira; testes de git em repositórios temporários reais, sem rede.

## Review Focus
- O push leva **só** a branch do andar: nenhuma outra ref (a base, o cercado, outro andar) é enviada, mesmo com `push.default`, `remote.<n>.push` ou `push.followTags` configurados no repositório (os testes o configuram de propósito; use `-c push.followTags=false`/refspec explícito e confira a lista de refs do bare depois).
- Uma URL impressa pelo servidor (hostil ou não) para outro host, `http:`, `javascript:`, com `@`, com controle ou enorme **não** vira link.
- `bloqueado: base-protegida` por erro do servidor vem de um padrão **fechado** de mensagens (GH006, GitLab, Azure TF402455), só nas linhas `remote:`/`! [remote rejected]`/`error:`; um erro de rede, de autenticação ou de hook do usuário não é "protegida".
- `aguardandoPR → aterrissado` só com a prova (`is-ancestor` ou `git cherry` vazio) ou o botão do dono; um fetch que falha deixa o andar como está.
- O que aparece ao dono vem do git: limpo (controle/bidi), truncado, sem token.

## File Structure
- `Sources/CollieCore/GitForge.swift` (create): `GitRemote`, `GitForge`, montagem de URL (puro).
- `Sources/CollieDaemonKit/PushOutput.swift` (create): URL em `remote:`, classificação de recusa (puro).
- `Sources/CollieCore/Workspace.swift` (modify): `AndarPR` e `Andar.pr`.
- `Sources/CollieDaemonKit/AndarPR.swift` (create): `admin.andar.pr`, `admin.andar.pr-check`, `admin.andar.merged`.
- `Sources/CollieProtocol/Commands.swift` (modify): specs dos três comandos admin.
- `Sources/CollieDaemonKit/AndarCommands.swift` (modify): `andar.get` mostra `pr`.
- Testes novos em `Tests/CollieCoreTests` e `Tests/CollieDaemonKitTests`.

## Ordem
p6-1 (provedor e URL do remoto) → p6-2 (saída do push) → p6-3 (`admin.andar.pr`) → p6-4 (`aguardandoPR` até a base conter). p6-1 e p6-2 são independentes entre si; p6-3 usa as duas.

## Tarefas
Cada tarefa é um spec em `docs/superpowers/specs/andares-6/p6-N.md` com o check `scripts/check-andares-6.sh p6-N`. Interfaces:
- **p6-1 produz:** `GitRemote.parse(_:) -> GitRemote?`, `GitForge.detect(_:)`, `GitForge.newPullRequestURL(remote:branch:target:) -> GitForge.Page`.
- **p6-2 produz:** `PushOutput.pullRequestURL(in:remote:) -> URL?`, `PushOutput.rejection(in:) -> PushOutput.Rejection?`, `PushOutput.shown(_:)`.
- **p6-3 produz:** `AndarPR`, `Andar.pr`, `admin.andar.pr`.
- **p6-4 produz:** `admin.andar.pr-check`, `admin.andar.merged`.

## Self-review
- Spec, etapa 5: base protegida mostra "Abrir PR" (l4-5 bloqueia, p6-3 abre); o push só depois do clique (p6-3, testes de varredura de `push`); a URL do GitHub vem da saída do git, a do Azure é montada (p6-1, p6-2, p6-3); `aguardandoPR` sem vigia (p6-4).
- Suposição a conferir pelo construtor: o PR é aberto **da branch do andar para a branch-base do repositório** (`paddock.baseBranch`, `Workspace.swift`: a branch do checkout principal na criação do cercado), não para a branch do cercado (`collie/<nome>`, que não existe no remoto). Se o dono usa o cercado como intermediário, o PR continua sendo do andar para a base real; o design não fala do cercado aqui.
- Suposição: o erro de "base protegida" pelo servidor só aparece no push do dono; o landing local do andar nunca fala com o servidor. O p6-3 trata a recusa de proteção do **push da branch do andar** (regras de proteção por padrão de nome) como `bloqueado(base-protegida)`; o construtor confere se isso faz sentido com o fluxo real do dono.
- Proporção: o plano é um índice; o código vive nos specs e nos testes.
