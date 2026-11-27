# hc9: o cercado de um clone herda a harness de quem o criou (N1)

Onda h3b (achados da revisão `rev-h3` das ondas h2/h3; leia `docs/superpowers/specs/harness3/rev-h2.md`, `hc1`–`hc8.md`). Sem relógio real nem sleep; só `swift test --filter`. Código em `Sources/CollieCore/Harness*.swift` e `Sources/CollieDaemonKit/Harness*.swift`. Check: `scripts/check-harness3.sh hc9` (não o altere). Não escreva a spec nem o check; o laço preenche só `## Resultado`. **Regra de parada:** esta é a última onda de contornos léxicos; o que sobrar vira limite documentado (a harness é guarda-corpo; a fronteira real é o sandbox).

## O problema
`HarnessPin.swift:26-31` chaveia o pin do repositório pelo `git common dir` e `PaddockCommands.swift:161` aceita um repositório dentro do projeto. `git clone . sub && git -C sub checkout <commit sem harness>; collie paddock create p --folder sub` dá um common dir novo, sem pin de repositório; a primeira leitura sem harness vira a base e some todo `deny`, `--no-verify` e `protect` (depois `remote add` e push).
## O que construir
- Repositório sem pin de repositório e **criador** (o terminal que pediu `paddock.create`) com harness efetiva: o pin do repositório novo e do cercado é **semeado pelo pin efetivo do criador**, não pela primeira leitura. Sem criador com harness, o comportamento da hc1.
- `harness.adopt` (admin) continua sendo a única forma de trocar.
- A mensagem diz de onde veio o pin ("herdado de <cercado criador>").
## Critérios de aceite (testes em `HarnessCloneTests`, ≥ 8)
- Clone dentro do projeto com `--folder`: harness efetiva = a do criador (deny e protect valem).
- Clone fora do projeto: idem se o criador tem harness; sem harness no criador: sem pin (como hoje).
- Dois clones sucessivos herdam do mesmo criador; um commit sem harness no clone não apaga.
- `adopt` admin troca; terminal de agente recusado.
- `HarnessRepoPinTests` e `HarnessPinTests` continuam passando.
## Resultado
(o laço preenche)
