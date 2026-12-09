# ask-2: repositorios candidatos

Leia, nesta ordem: `../2026-12-09-ask-collie-design.md` (o desenho) e a **Task 2** de
`../../plans/2026-12-09-ask-collie-onda1.md`, com as secoes `Global Constraints` e `Review Focus` do mesmo plano.
Faca so essa tarefa. Os nomes, assinaturas e arquivos sao os do plano; confira cada nome no codigo antes de usar.
Se o plano estiver errado sobre o codigo, siga o codigo, mantenha a assinatura que as tarefas seguintes consomem e
registre a diferenca em `## Resultado`.

## Criterios de aceite
- Suite AskReposTests (>= 4 testes); cada teste falha sem a mudanca que prova.
- Os testes que o plano lista para a tarefa existem e provam o que o nome diz.
- Sem relogio real, `sleep` nem porta fixa em teste novo; sem `Task.sleep`/`asyncAfter` novo em `Sources/`.
- Textos do app pelo `tr("pt", "en")`.
- `scripts/check-ask-collie.sh ask-2` passa; `lint.sh` e `check-architecture.sh` passam. Nao mude o script de check.

## Resultado

- `AskRepos.candidates(roots:limit:)` em `Sources/CollieCore/Ask/AskRepos.swift`, com a assinatura do plano
  (commit 23d37167). Por raiz: ela mesma, filhos diretos com `.git`, irmãos com `.git`; sem recursão, sem pastas
  ocultas, sem repetidos, caminhos inteiros (`~` expandido, `/` final aparado), na ordem das raízes, até `limit`.
- `AskReposTests`: 4 testes do plano (`rootChildrenAndSiblings`, `aNestedChildRootSeesItsSiblings`,
  `noDuplicatesAndLimit`, `missingRootIsIgnored`), passam. `check-ask-collie.sh ask-2`, `lint.sh` e
  `check-architecture.sh` passam.
- Decisões (loop sem perguntas): raiz inexistente é pulada inteira, sem procurar irmãos a partir dela; `.git` pode ser
  arquivo (worktree) e conta como repositório; filhos e irmãos em ordem alfabética.
- Sem diferença entre plano e código. Sem texto de app nesta tarefa (nada a passar por `tr`).
- Memória: decisão 685c98ce (o modelo só nomeia repositórios desta lista; o app executa).
