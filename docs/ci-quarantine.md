# Quarentena dos testes frágeis do CI

A lista `scripts/ci/ci-flaky.txt` guarda os testes que sabidamente falham por sorte sob a carga do runner. O job
obrigatório `ci` (passo "Testes") **pula** esses testes; o passo **"Testes frageis (informativo)"** roda só eles
(`CI_LANE=flaky scripts/ci/run-tests.sh`, 1 processo serial, cada falha repetida até 2 vezes), escreve o
`flaky-summary.md` (passou na 1a / passou na repetição / falhou sempre) e **nunca** falha o job. A cobertura não some:
o resultado de cada teste fica no resumo do run e no artefato `tests-flaky`.

## Regras

- **Só entra** teste com o id do run onde falhou e o motivo: `^Modulo\.Suite/nome\(\)  # run 46304310963: <mensagem curta>`.
  Uma linha é um teste (`Suite/nome`), nunca uma suíte inteira. Mesmo formato do `ci-skip.txt`, sem `$` no fim.
- A lista **só encolhe** (catraca): um teste sai quando é corrigido. Uma entrada que não casa nenhum teste falha o run,
  em qualquer faixa, então um teste apagado ou renomeado obriga a tirar a linha.
- Um teste **correto que falha por carga** é corrigido, não silenciado: relógio injetado no lugar do relógio real,
  esperar a condição em vez de um prazo fixo, medir razão de crescimento em vez de tempo absoluto. A quarentena é a sala
  de espera dessa correção, não o destino.
- Um teste que acusa um bug de verdade (ex.: a razão 31 e 55 do `unclosedTagsStayLinear`) vira tarefa de correção do
  código; ele fica na quarentena só até a correção.

## Como promover um teste de volta

1. Corrija o teste (ou o código).
2. Apague a linha dele em `scripts/ci/ci-flaky.txt`.
3. Rode a faixa (`CI_LANE=flaky scripts/ci/run-tests.sh` depois de `swift build --build-tests`, ou o `workflow_dispatch`
   do `ci.yml`) e confira no `flaky-summary.md` dos últimos runs que ele passava na 1a; o passo "Testes" volta a rodá-lo.
