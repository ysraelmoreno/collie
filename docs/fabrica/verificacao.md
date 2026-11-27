# Verificação em runtime: cenários e `collie factory verify`

Um **cenário** é um comando do projeto que exercita uma área em runtime (sobe o serviço, abre a tela, roda o fluxo) e sai com 0 se o comportamento vale e ≠ 0 se não. Fica em `collie-work.json`:

```json
"factory": {"version": 1, "verification": {"scenarios": [
  {"area": "api", "command": "scripts/scenario-api.sh", "timeout": 120}
]}}
```

`timeout` é opcional (segundos, 1 a 600, padrão 120).

- `collie factory verify [--area <nome>]` roda os cenários na ordem do arquivo, no sandbox do terminal que chamou (sem perfil de sandbox: recusa, nada roda). O daemon não grava: o CLI grava `.collie/factory/verification-results.json` no próprio processo (um registro por cenário, o mais recente, com o `command` literal). Sai com 1 se algum cenário falhou. `--terminal` é recusado.
- `collie factory doctor` só lê esse arquivo. Camada `verification`: sem cenários, 0; algum cenário falhou, no máximo 1; algum nunca executado ou com `command` mudado depois da última execução, no máximo 2 ("rode `collie factory verify`"); todos passaram e nenhuma área de UI sem cenário, 3. Arquivo inválido: a camada perde 1.
- O doctor do laço lê o commit HEAD: commite o arquivo de resultados depois de rodar.
- Passou de 100 registros (cenários antigos com outro `command` se acumulam): o verify recusa; apague o arquivo e rode de novo.
- Os timeouts dos cenários escolhidos somam mais que o que o CLI espera (3600 s menos 60 de margem; 30 cenários no padrão de 120 s já passam): o verify recusa antes de rodar qualquer um, porque só o CLI grava e um verify interrompido perderia tudo. Rode por área (`--area`) ou diminua os timeouts.
