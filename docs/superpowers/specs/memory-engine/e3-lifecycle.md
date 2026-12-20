# e3: ciclo de vida pelo peso

Regras: `common.md`. Desenho: §5 e §7. Depende de e2.

Construir `action: tick` (resposta `{changed}`) e `action: state` (`id`; resposta `{state, proposal}`), estados
`new`, `proven`, `suspect`, `retired`, guardados no grafo.

- Fato do código (`map`, `pitfall`): o motor decide. Arquivo ligado sumiu: `retired`. Mudou muito (reaproveitar
  `MapDrift`) ou afirmação reprovada (`ClaimChecks`): `suspect`. Evidência de uso (como em `LifecycleRules`): `proven`.
  `proposal` é `false`.
- Regra e decisão (`feedback`, `decision`, `procedure`): nunca decide sozinho; `suspect` com `proposal: true`.
- Uma decisão pode ser desfeita: guarde o estado anterior e o motivo.
- `recall` não entrega `retired`.
- Nenhum arquivo de memória muda.
- Rodar sozinho: junto do passe diário que já existe, sem timer novo.

Aceite: `MemoryEngineLifecycleTests` e `MemoryEngineRecallTests` passam.
