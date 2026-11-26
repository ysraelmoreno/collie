# mg1: `flag --useful` não promove sozinho (achado 1 da revisão `rev-memoria-a`)

Onda g da memória (`collie ask result d21609ba`, achado 1; leia `ma2.md` e `ma3.md`). Hoje `applyFlag(.useful)` chama `useWithEvidence` (`MemoryService.swift`), que conta um uso **e** a evidência, sem olhar quem escreveu o prompt: um agente que roda `memory flag X --useful` em 2 sessões, em 2 dias, leva X a `earned` sem humano. Check: `scripts/check-memory-g.sh mg1` (não o altere). Sem relógio real nem sleep; só `swift test --filter`.

## O que construir
- Um `flag --useful` só conta uso e evidência se a sessão do terminal **já recebeu ao menos um prompt do próprio usuário** (`InputProvenance.submit`, o mesmo critério do `resolvePending(user:)`). O serviço guarda isso por sessão (em memória, zera no `endSession`). Sem prompt do usuário: o flag é aceito e registrado (`flagged`), mas não conta uso nem evidência (evento `used` com `reason: "machine"`).
- Teto de **3** flags `--useful` contados por sessão; os seguintes são aceitos e ignorados (mesmo evento, `reason: "cap"`).
- `flag --wrong/--outdated` não muda.
## Critérios de aceite (testes em `MemoryFlagUsefulTests`, ≥ 6)
- Sessão sem prompt de usuário: `flag --useful` não soma uso nem evidência; a memória não vira earned mesmo repetindo em 2 sessões/2 dias.
- Sessão com prompt de usuário: conta como antes (uso + evidência `flag`).
- Prompt de máquina (ask, laço) não habilita; só `submit`.
- 4º `--useful` da sessão: ignorado, `reason: "cap"`.
- O flag `wrong`/`outdated` e a contestação seguem iguais.
- `MemoryUseSignalTests`, `LifecycleEarnedEvidenceTests`, `LifecyclePassTests` e `MemoryObservabilityTests` continuam passando.
## Resultado
(o laço preenche)
