# hc1: o cercado novo herda a harness do repositório (B1 entre cercados)

Onda h3 (achados da revisão `rev-h2` da onda h2; leia `docs/superpowers/specs/harness/design.md`, `harness2/hb1`–`hb6.md` e `harness3/rev-h2.md`). Sem relógio real nem sleep; só `swift test --filter`. Código em `Sources/CollieCore/HarnessMatcher.swift`, `HarnessLexer.swift` e `Sources/CollieDaemonKit/Harness*.swift`. Check: `scripts/check-harness3.sh hc1` (não o altere). Não escreva a spec nem o check; o laço preenche só `## Resultado`.

## O problema
A hb1 fixa a harness por cercado (`HarnessPin`, lido do commit-base na primeira leitura). Um cercado **novo** nasce sem pin: `PaddockManager.swift:53` parte da branch atual do checkout principal e `HarnessPin.effective` (`guard let pin…`) adota a primeira leitura como base. O Shepherd é um agente e pode `paddock.create`: com `git switch -c x <commit sem harness>` no checkout principal e `collie paddock create p2`, o `p2` não tem harness e tudo passa. O cercado criado por `--folder` tem o mesmo furo.
## O que construir
- Um **pin do repositório** (chave: o `git common dir` canônico), gravado fora de qualquer worktree, no mesmo lugar e com as mesmas regras do pin por cercado (admin grava, o agente não). O primeiro pin de um cercado novo vem do pin do repositório, nunca da branch em que o criador está.
- Sem pin do repositório (nunca houve harness), o comportamento de hoje. `harness.adopt` (admin) atualiza o pin do repositório e o do cercado. Um commit-base sem harness **não apaga** um pin existente: vira recusa com a mensagem do comando `harness.adopt` (como o `isAtLeastAsStrict` da hb1).
- `paddock.create` (com e sem `--folder`) semeia o pin do cercado a partir do pin do repositório antes de o primeiro terminal ser convocado.
## Critérios de aceite (testes em `HarnessRepoPinTests`, ≥ 8)
- Repositório com pin; checkout principal em branch sem harness; cercado novo: a harness efetiva é a do pin (deny continua valendo).
- Cercado por `--folder` do mesmo repositório: idem.
- Repositório sem pin: o primeiro cercado cria o pin; o segundo herda dele, mesmo se a branch do criador afrouxar.
- `harness.adopt` pelo admin atualiza; por terminal de agente: recusa. Um commit sem harness não apaga o pin.
- Dois repositórios diferentes não compartilham pin.
- `HarnessPinTests` continua passando.
## Resultado
(o laço preenche)
