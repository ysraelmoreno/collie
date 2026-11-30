# Testes rápidos: nada de dormir, esperar por polling ou limite de tempo

Os testes rodam em ~20 min e cada espera por tempo atrasa o build de todos. Por isso **teste novo não dorme**
(`Task.sleep`, `usleep`, `Thread.sleep`, `sleep(`, `.asyncAfter(`), **não espera por polling** (`waitFor(`,
`pollUntil(`, os helpers `until(`, `waitUntil(`, `waitEvents(`), **não usa `.timeLimit(`** (é cooperativo e não
interrompe uma thread bloqueada) e **não constrói instantes com `Date()` + intervalo** (`addingTimeInterval(`,
`timeIntervalSinceNow`). As alternativas: injete o relógio (`Clock`, ou o relógio da classe sob teste), espere o
**evento** (continuation, `AsyncStream`, gancho de teste, notificação) ou compare uma **razão de crescimento**
(`expectLinear`) em vez de tempo absoluto. A regra é uma catraca em `scripts/ci/lint.sh` (regras `test-sleep`,
`test-poll`, `test-timelimit`, `test-date` sobre `Tests/**/*.swift`), contra `scripts/ci/test-time-baseline.txt`: as
ocorrências que já existiam ficam, mas a contagem por arquivo só pode descer, e um arquivo novo começa em zero. O harness
do `collie-work.json` roda `scripts/ci/lint.sh --tests` a cada edição de teste e `scripts/ci/lint.sh` no commit, ambos
em `block`. Ao remover esperas, abaixe o baseline com `scripts/ci/lint.sh --update-baseline` e commite (a flag recusa
subir). **Subir o baseline é decisão que só o dono toma**: no commit o harness roda `scripts/ci/lint.sh --no-raise HEAD`,
que recusa uma linha nova ou um número maior nos dois baselines (o dono sobe à mão e commita com `--no-verify`).
Os baselines **não** são arquivos protegidos, para que baixar a catraca (o que a regra pede) não seja bloqueado; o
protegido é a regra: `lint.sh`, `test-lint.sh` e o próprio `collie-work.json`.
