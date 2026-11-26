# wg3: teclas que ativam o foco passam pela classificação (M3, m2, m3 da revisão `rev-fluxos-final`)

Onda g, achados M3, m2, m3. `key TAB`×N + `key ENTER`/`DPAD_CENTER`/`SPACE` aciona o botão focado ("Excluir conta") sem toque; `key Enter` depois de `text` num checkout submete "Pagar"; o `launch` abre qualquer activity. Check: `scripts/check-device-flows-wg.sh wg3` (não o altere). Sem relógio real nem sleep; só `swift test --filter`.

## O que construir
- **Key de ativação com guard:** num plano sem `--confirm-destructive`, os passos `key` de ativação (`Enter`, `Return`, `NUMPAD_ENTER`, `DPAD_CENTER`/23, `SPACE`/62 e o keycode numérico equivalente) são lidos e classificados antes de rodar: Android usa o nó `focused` da leitura; se não houver nó focado conhecido, ou o focado é destrutivo, **recusa** (`refused:"destructive"`), fail-closed. iOS: sem foco legível, recusa a ativação se a tela tiver qualquer clicável destrutivo. Teclas de navegação (`TAB`, setas, `BACK`, `HOME`) não são classificadas.
- O guard roda dentro de `device.key` (argumento `guard: "destructive"`, só o runner o manda), com a mesma leitura do comando, como no `tap` (wf1).
- **m2:** swipe com guard classifica também o nó sob o ponto final; destrutivo em qualquer um dos dois recusa.
- **m3:** `launch pkg/Activity` num plano: o nome da activity (humanizado: `TransferActivity` → "Transfer") passa pelo classificador; destrutivo recusa. `launch pkg` sem activity não muda.
## Critérios de aceite (testes em `FlowGuardKeyTests`, ≥ 8, `Device` falso nos dois backends)
- `key ENTER` com foco em "Excluir conta": recusa, não envia a tecla. Com foco em "Voltar": envia.
- `key DPAD_CENTER`, `SPACE` e o keycode numérico: mesma regra. `TAB` e `BACK`: nunca classificadas.
- Sem nó focado na leitura: recusa a ativação.
- Swipe do início inócuo ao fim em "Lixeira": recusa.
- `launch com.app/.TransferActivity` recusa; `launch com.app/.HomeActivity` roda.
- Sem guard (uso normal de `device key`), nada muda; `FlowGuardTests`, `FlowGuardEdgeTests`, `FlowRunnerTests` e `FlowDestructiveTests` continuam passando.
## Resultado
(o laço preenche)
