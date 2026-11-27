# wg1: o toque não sobe além do nó classificado (M1 da revisão `rev-fluxos-final`)

Onda g, achado M1 (`collie ask result e72323f2`; o relatório diz: `HelperService.java` `click` sobe por todos os ancestrais `isClickable && isEnabled`, o classificador para no primeiro clicável e ignora `enabled`). Check: `scripts/check-device-flows-wg.sh wg1` (não o altere). Sem relógio real nem sleep; só `swift test --filter`.

## O que construir
- **Helper (`Helpers/android-device/helper/src/com/collie/helper/HelperService.java`, `click`):** tenta `ACTION_CLICK` **só no primeiro ancestral clicável** do nó do path (o próprio nó incluído). Se ele estiver desabilitado ou a ação devolver false, **não sobe**: devolve o erro `not clickable` (o daemon decide o que fazer). O fallback por gesto no centro continua só para o caso "nenhum ancestral clicável".
- **Identidade esperada:** `click` aceita `expect` (`cls`, `text`, `desc`, `id` do nó que o daemon leu e classificou) e responde `node gone` se o nó do path não bater. O daemon (`DeviceService+Android.swift`) manda `expect` em todo `click` de um tap com `guard`.
- **Daemon, com `guard`:** o nó realmente tocado é o primeiro ancestral clicável do classificado; se ele (ou o clicável encontrado) tem `enabled == false`, o tap é recusado com `.conflict` e não toca nada (nem por gesto).
- O helper é um APK separado: o check não o compila. Registre em `Resultado` que o dono precisa reinstalar o helper (o bundle o embute).
## Critérios de aceite (testes em `FlowGuardHelperTests`, ≥ 6, com `Device` falso)
- Botão "Continuar" clicável e desabilitado dentro de card clicável "Assinar plano", com guard: recusa, nenhum toque, nenhum gesto no centro.
- Helper responde `not clickable`: com guard recusa; sem guard, comportamento de hoje.
- `click` do guard leva `expect` com os 4 campos do nó classificado; sem guard não leva.
- Helper responde `node gone` (tela trocou): com guard recusa com `.conflict`, não toca o centro velho.
- Caminho feliz: `tap "Voltar"` com guard toca, uma vez.
- `FlowGuardTests`, `FlowGuardRefTests`, `FlowGuardEdgeTests` e `FlowClassifierFailClosedTests` continuam passando.
## Resultado
- Helper v4 (`HelperService.VERSION` e `HelperProtocol.version` = 4): `click` só tenta o primeiro ancestral clicável (desabilitado ou ação recusada: `not clickable`) e confere `expect` (`node gone`). **O dono precisa reinstalar o helper**: o bundle embute o APK novo, e o daemon reinstala um helper v3 sozinho pela versão; o APK tem que ser recompilado antes (o check não o compila).
- Daemon: `click` de tap com guard leva `expect` {cls,text,desc,id}; `not clickable` com guard vira `.conflict` (sem guard, toque no centro como antes). Tap guardado Android cujo nó, ou o clicável que ele aperta (`FlowClassifier.pressed`), tem `enabled == false` é recusado antes de tocar (`FlowClassifier.enabledCheck`), também no nó reencontrado após `node gone`.
- Decisão: o `enabled` só é checado no Android (o iOS não tem o helper que sobe; fica como está).
