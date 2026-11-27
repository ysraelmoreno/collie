# hc8: a evidência do check não é forjável e o `push` confere o que sai (refaz a hc5)

Onda h3 (refaz a `hc5`, deferida pelo laço: recusada duas vezes pela revisão; leia `docs/superpowers/specs/harness3/hc5.md` e `rev-h2.md`). Sem relógio real nem sleep; só `swift test --filter`. Código em `Sources/CollieCore/HarnessMatcher.swift`, `Sources/CollieDaemonKit/HarnessHookCommand.swift`, `HarnessGitHooks.swift`, `HarnessEvidence.swift` e o `CommandRouter` (`harnessCheckPassed`, `harnessGit`). Check: `scripts/check-harness3.sh hc8` (não o altere). Não escreva a spec nem o check; o laço preenche só `## Resultado`.

## O problema
A `hc5` (spec `harness3/hc5.md`) é válida: TOCTOU (o hash da árvore é tirado antes do check, `HarnessHookCommand.swift:143`) e `requireBefore` de push que olha o worktree e não o que sai. A tentativa do laço foi recusada por dois motivos reais: **(1)** os testes remontam à mão a lógica de heads (`pushSources`, `resolve`, `pushedShas`, `checkPassed`) em vez de chamar `harnessCheckPassed` e `harnessGit` de produção, então um erro de fiação no roteador passaria em todos os testes; **(2)** achados de correção:
- `git push --delete origin x` (e `-d`, `:x`) tratava `x` como fonte local e exigia que resolvesse para o `head` registrado: se `x` só existe no remoto, o push ficava recusado para sempre.
- Push de tag anotada usa o sha do objeto da tag, nunca igual ao `head`; deve resolver com `^{commit}`.
- Uma revisão que não resolve virava `""` e, num repositório sem commit, o `head` registrado também é `""`: `git push --all origin` ou `git push origin nope:main` passava no `PreToolUse`.
- `git commit -am y && git push origin HEAD:main` (ou `git push` depois de um commit no mesmo comando) passa no `PreToolUse` com o HEAD de antes do commit; só o hook pre-push pega.

## O que construir
Tudo o que a `hc5` pede (hash antes e depois do check, `head` no registro, pre-push que confere `local_sha`, `PreToolUse` com refspec explícito) **mais**:
- **Uma função pura** `PushHeads.resolve(command:, resolveRev:) -> PushHeads` (CollieCore ou CollieDaemonKit, injeta o resolvedor de revisões) que devolve os shas locais de um comando de push (refspec explícito, `HEAD`, sem refspec, `--all`/`--mirror`/`--tags`) e marca exclusões (`--delete`, `-d`, `:ref`) como **sem fonte local**. O roteador (`harnessCheckPassed`/`harnessGit`) e o pre-push usam **essa mesma função**; nenhum teste a reimplementa.
- Cada sha local é resolvido com `^{commit}`; revisão que não resolve, `head` vazio ou sem commit: **recusa** (fail-closed), nunca `allow`.
- Exclusão de branch ou tag remota: não exige o check.
- Comando composto com commit antes do push (`commit … && push`): o `PreToolUse` recusa com a mensagem "rode `collie harness check <nome>` depois do commit", em vez de passar pelo HEAD velho.
- Sem `requireBefore` de push configurado, nada muda.

## Critérios de aceite (testes em `HarnessPushEvidenceTests`, ≥ 12; passam pelo `CommandRouter`/`harnessGit` de produção, não por helper próprio)
- Árvore alterada durante o check (check que escreve num arquivo): registro `passou: false`, push recusado.
- Árvore estável: push do HEAD allow; editar depois: block; `git push origin x:main` com `x` em outro commit: block.
- `git push --delete origin x`, `-d` e `:x` com `x` só no remoto: allow sem check.
- Tag anotada do commit checado: allow; de outro commit: block.
- `git push --all origin` e `git push origin nope:main` (revisão que não resolve) e repositório sem commit: block.
- `git commit -am y && git push origin HEAD:main` sem novo check: block com a mensagem do comando.
- Pre-push: `local_sha` diferente do `head` registrado: block; igual: allow; exclusão (sha zerado): allow.
- Um teste de fiação: trocar a função de heads do roteador por uma que sempre devolve "ok" faz algum teste falhar (o teste chama o caminho real e confere o `head` na resposta JSON de `harness.check`).
- `HarnessCheckEvidenceTests`, `HarnessGitHooksTests`, `HarnessCommandTests` e `HarnessCheckRaceTests` (se existir) continuam passando.
## Resultado
(o laço preenche)
