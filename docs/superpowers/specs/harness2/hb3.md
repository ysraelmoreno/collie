# hb3: `protect` vale para caminho absoluto, cwd, caixa, symlink e mais escritores (M3, M4, M5)

Onda h2 (achados da revisão `rev-h` da onda h; leia `docs/superpowers/specs/harness/design.md`, `h1`–`h6.md` e `spike-report.md`). Sem relógio real nem sleep; só `swift test --filter`. Código em `Sources/CollieCore/HarnessMatcher.swift`, `HarnessLexer.swift` e `Sources/CollieDaemonKit/Harness*.swift`. Check: `scripts/check-harness2.sh hb3` (não o altere).

## O problema
`HarnessMatcher.protects` no Bash não recebe `root` nem `cwd`. Com `protect scripts/ci/**` dão `allow`: `echo x > /abs/repo/scripts/ci/x.sh`, `> ~/…/scripts/ci/x.sh`, `> ../field-x/scripts/ci/x.sh`, `cd scripts/ci && echo x > lint.sh`. O `fnmatch` diferencia caixa e o APFS não (`Scripts/CI/x.sh`); um symlink `l -> scripts/ci/lint.sh` seguido de Edit em `l` passa (`HarnessHook` não resolve o caminho real). `addWrites` não cobre `perl -pi -e`, `git checkout <rev> -- f`, `git restore`, `git apply`, `patch`, `curl -o/-O`, `wget -O`, `rsync`, `ditto`, `cp`, `mv` para dentro, `install`, `dd of=`, `truncate`.

## O que construir
- `protects(path:, config:, root:, cwd:)`: o Bash passa o **root do projeto** e o **cwd inicial**; o analisador acompanha `cd`/`pushd` dentro do comando (um segmento depois de `cd x &&` roda em `cwd/x`; `cd` dinâmico ou não resolvível com protect configurado: fail-closed `ask`).
- Normalização: `~`, `..`, `.`, caminho absoluto (vira relativo ao root se estiver dentro, fora do root nunca casa), barras duplicadas, e comparação **sem diferenciar caixa** (`fnmatch` com `FNM_CASEFOLD`).
- **Symlink:** o daemon resolve o caminho real (`realpath` do pai existente + o nome) antes de casar, para Edit/Write e para os alvos do Bash; um symlink que aponta para um caminho protegido é protegido.
- `addWrites` ganha os escritores acima, incluindo as formas com `-o`/`--output`/`--output-document`, `git checkout|restore` com `-- <path>`, `git apply` e `patch` (alvos do diff, se legíveis; senão fail-closed `ask`).
## Critérios de aceite (testes em `HarnessPathTests`, ≥ 12)
- Cada um dos 4 exemplos de caminho acima: protegido. `Scripts/CI/x.sh`: protegido. Symlink para `scripts/ci/lint.sh` e Edit nele: protegido. Caminho fora do root: nunca protegido por engano.
- Cada escritor novo (`perl -pi`, `git checkout rev -- f`, `curl -o`, `rsync`, `git apply`, `patch`, `ditto`, `cp`, `dd of=`): protegido quando o alvo cai em `scripts/ci/**`; `Sources/x.swift`: não.
- `cd` dinâmico com protect configurado: `ask`.
- `HarnessMatcherTests` e `HarnessClaudeHookTests` continuam passando.
## Resultado
(o laço preenche)
