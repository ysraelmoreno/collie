# cr-3 (ESTACIONADA): bindings que mudam estado, com auditoria

**Nao rodar sem o dono pedir.** Depende da cr-1 e da cr-2 prontas e medidas em uso real (o Pastor realmente encadeia melhor? quantos tokens economizou?).

## Ideia
Estender a lista da cr-2 com comandos que mudam estado (`summon`, `wait`, `work.task.add`, `work.run`, `memory.save`...), **sempre pela mesma porta** (`Client.call`, mesmo `COLLIE_TOKEN`, mesma leash, mesmo `shepherdOnly`, mesma guarda de admin do app). O script nao ganha poder novo: so deixa de pagar uma ida ao modelo por passo.

## Pontos a decidir com o dono antes de escrever a spec completa
1. **Quais comandos entram.** Sugestao: comecar por `summon` e `wait` (o ciclo delegar-e-esperar), depois `memory.save` e `work.task.add`. `land`, `push`, `paddock.delete`, comandos de admin e tudo que o dono aprova no app **ficam de fora para sempre**.
2. **Auditoria**: cada chamada de binding que muda estado gera um evento com `via: collie_run` e o hash do script, para o dono ver no app que uma acao veio de um script.
3. **Idempotencia e repeticao**: o script pode ser interrompido no meio (prazo); o resultado diz exatamente quais chamadas ja rodaram (`calls`), para o modelo nao repetir um `summon`.
4. **Orcamento**: um teto de chamadas que mudam estado por execucao (ex.: 10), menor que o de leitura.
5. **Aprovacao de acoes visiveis ao dono** (cartao de aviso quando o script invoca terminais): decidir com o dono.

## Resultado
(nao iniciada)
