# wg5: os caminhos de ativação que a wg3 deixou abertos (m1, m2, m3 da revisão `rev-g`)

Onda g2. Check: `scripts/check-device-flows-wg2.sh wg5` (não o altere). Sem relógio real nem sleep; só `swift test --filter`.

## O que construir
- **m1:** `FlowRunner.activationKeycodes` (hoje `[66, 23, 62, 160]`) inclui os keycodes que o `Generic.kcm` leva a `DPAD_CENTER`: gamepad `BUTTON_A` (96) e `BUTTON_START` (108), e os demais que o mapa de teclas do Android converte em ativação (`BUTTON_SELECT` 109 não; confira no código e documente a lista). Um keycode numérico desconhecido, em plano com guard, é tratado como ativação (fail-closed) a menos que seja uma tecla de navegação nomeada.
- **m2:** `text` num plano com guard, cujo valor contém `\n` ou `\r`, é tratado como Enter: passa pelo mesmo guard de ativação do `key Enter` (nó focado, fail-closed no Android; iOS: recusa se a tela tem clicável destrutivo). Texto sem quebra de linha não muda.
- **m3:** no `tap` guardado do Android, um erro do helper que não seja `node gone` nem `not clickable` **não** cai em `tapAt(centro)`: com guard, recusa com `.conflict`. Sem guard, comportamento de hoje. O fallback uiautomator (path nil) continua usando a leitura de identidade da wg4.
## Critérios de aceite (testes em `FlowGuardActivationTests`, ≥ 8, `Device` falso)
- `key 96` e `key 108` com foco em "Excluir conta": recusam; com foco benigno, passam. Keycode desconhecido com guard: tratado como ativação.
- `text "olá\n"` com foco em "Pagar": recusa; `text "olá"`: passa. iOS: `\n` com clicável destrutivo na tela recusa.
- Helper responde um erro qualquer (`boom`): com guard recusa e não toca; sem guard, toca como hoje.
- `FlowGuardKeyTests`, `FlowGuardHelperTests`, `FlowGuardTests` e `FlowRunnerTests` continuam passando.
## Resultado
(o laço preenche)
