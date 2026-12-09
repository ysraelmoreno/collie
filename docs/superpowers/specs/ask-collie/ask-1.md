# ask-1: catalogo, plano e validacao

Leia, nesta ordem: `../2026-12-09-ask-collie-design.md` (o desenho) e a **Task 1** de
`../../plans/2026-12-09-ask-collie-onda1.md`, com as secoes `Global Constraints` e `Review Focus` do mesmo plano.
Faca so essa tarefa. Os nomes, assinaturas e arquivos sao os do plano; confira cada nome no codigo antes de usar.
Se o plano estiver errado sobre o codigo, siga o codigo, mantenha a assinatura que as tarefas seguintes consomem e
registre a diferenca em `## Resultado`.

## Criterios de aceite
- Suite AskCatalogTests (>= 10 testes, os do plano); cada teste falha sem a mudanca que prova.
- Os testes que o plano lista para a tarefa existem e provam o que o nome diz.
- Sem relogio real, `sleep` nem porta fixa em teste novo; sem `Task.sleep`/`asyncAfter` novo em `Sources/`.
- Textos do app pelo `tr("pt", "en")`.
- `scripts/check-ask-collie.sh ask-1` passa; `lint.sh` e `check-architecture.sh` passam. Nao mude o script de check.

## Regras que a revisao ja cobrou (valem sobre o plano)
1. **Repositorio "escrito no pedido"** (`repo` fora dos candidatos): so vale o caminho inteiro. Antes dele: inicio do
   texto, espaco ou aspas. Depois: fim, espaco, aspas ou pontuacao de fim de frase, com uma `/` final opcional. Com o
   pedido trazendo `/x/y/z`, `/x/y.old` ou `/a/x/y`, o repo `/x/y` e **recusado**; `/code/app` nao e liberado por
   `/Users/me/code/app`, nem a home inteira por `~/code/app`; `/x/y.` no fim da frase e aceito. Teste cada caso.
2. **Preset exato**: so `claude`, `codex` ou `cursor`, sem aparar nem mudar caixa (`Claude` e ` codex` sao recusados),
   porque `admin.spawn` le o valor cru.
3. **Nome em uso, com teste que pode falhar**: `create("old")` com paddock `old` existente e recusado; dois
   `paddock.create` com o mesmo nome no plano sao recusados; e `create("OLD")` e recusado mesmo com um `validName` que
   aceita tudo (prova a comparacao sem caixa).

## Resultado

- `AskPlan.swift` (tipos) e `AskCatalog.swift` (catálogo `paddock.create`, `agent.open`, `go.to`; `schema()`,
  `describe()`, `validate`), com as assinaturas do plano. `AskCatalogTests`: 11 testes, passam;
  `check-ask-collie.sh ask-1`, `lint.sh` e `check-architecture.sh` passam.
- Regra 1: `written` exige fronteira antes (início, espaço, aspas) e depois (fim, espaço, aspas ou pontuação seguida
  disso, com `/` opcional); `~` expandido só no início de palavra; repo precisa ser absoluto. Testados `/x/y/z`,
  `/x/y.old`, `/a/x/y`, `/x/yz`, `/Users/me/code/app`, home por `~/code/app` (recusados) e `/x/y.`, `/x/y/`, `"/x/y"`,
  `~/code/app` (aceitos).
- Regra 2: preset exato (`AskCatalog.presets`, de `Preset`); `Claude` e ` codex` recusados.
- Regra 3: `create("old")`, dois `create("a")` e `create("OLD")` com `validName` que aceita tudo, recusados.
- Diferença do desenho: a validação pura não confere `.git` no disco (o teste do plano aceita `/x/y` escrito no pedido);
  um repositório que não é git falha no `createPaddock`. `makes`/`needs` usam `paddock:<nome em minúsculas>`.
- Pedido vazio de passos sem `question` fica para a Tarefa 4, como o plano diz.
- Memória: decisão 685c98ce, armadilha 00365e24.
