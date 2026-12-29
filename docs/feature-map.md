# Mapa de funcionalidades do Collie

O app do ponto de vista de quem usa: cada superfície com o nome que aparece na tela (as strings do código), para que
serve, onde está no código e como verificar. Use estes nomes ao falar de uma tela ou ao procurá-la.

Mantido à mão. `scripts/ci/lint.sh` (regra `feature-map`) falha se um `Sources/ColliePlugins/*Panel.swift` não estiver
citado aqui pelo nome do arquivo sem extensão: painel novo ganha uma seção em "Painéis".

Como verificar, em geral:

- Terminal de um agente: `collie check <nome> --screen` (a tela como está desenhada agora).
- Painel: `collie panel open <plug-in>` e `collie panel list`. Terminal que não é Pastor só abre `browser` e `preview`;
  os outros painéis abre o dono, em "Abrir painel…".
- App sem tocar no instalado: `scripts/dev/run-isolated.sh`.
- Passo à mão: o que só o dono vê (menus, cartões, folhas).

## Canvas

- **Nome na UI:** "Canvas" (menu da barra de menus, posição de painel e o botão de voltar da tela cheia).
- **Para que serve:** a área onde ficam os nós de terminal e de painel de um cercado, ligados por guias.
- **Arquivos:** `Sources/CollieApp/CanvasViewport.swift`, `Sources/CollieApp/LeashLayer.swift`, `Sources/CollieCanvas/`
  (a seleção, em `Selection.swift`), `Sources/CollieApp/NodeBatch.swift` e `NodeActions.swift` (o menu da seleção).
- **Navegar:** rolar move o canvas; Espaço + arrastar ou segurar o botão do meio (a roda) e arrastar também; o clique
  do meio sem arrastar não muda nada. Arrastar no fundo vazio desenha um retângulo de seleção.
- **Seleção:** uma só, do canvas e do painel de contexto. Clique seleciona um item; ⌘-clique alterna; ⇧-clique estende
  (no painel de contexto, vai do último clicado até o clicado); retângulo no fundo (com ⌘/⇧ soma ao que já estava);
  clique no fundo ou Esc limpa. No terminal, ⌘/⇧-clique valem na barra de título (no corpo são do próprio terminal).
  Arrastar um nó selecionado leva a seleção junto. Botão direito num nó ou linha da seleção abre o menu para todos
  ("N itens selecionados"; só o que vale para todos: "Reiniciar", "Matar", "Salvar na memória", "Lote", "Mover para",
  "Fechar N itens…", com uma confirmação que diz quantos); fora da seleção, ela passa para aquele item.
- **Como verificar:** `swift test --filter SelectionTests` e `--filter NodeActionsTests`; o resto, à mão. Clique direito no fundo: "Novo terminal aqui…", "Abrir painel aqui…",
  "Aplicar rebanho aqui…", "Reiniciar todos os terminais…", "Ajustar à tela", "Zoom 100%". Em tela cheia: "Canvas"
  (Esc), "Janela anterior", "Próxima janela", "Tamanho do terminal", "Sair da tela cheia".

### Nó de terminal

- **Nome na UI:** o nome do terminal; menu "Ações do terminal": "Tela cheia", "Editar…", "Reiniciar", "Matar",
  "Salvar na memória", "Lote", "Fechar nó…". Selos: "pastoreando N", "desconectado".
- **Para que serve:** um agente (ou shell) rodando num terminal do canvas.
- **Arquivos:** `Sources/CollieApp/TerminalNodeView.swift`, `Sources/CollieApp/TerminalDrop.swift`, `Sources/CollieTerminal/`.
- **Arrastar para o terminal:** soltar arquivos ou uma imagem cola os caminhos, com escape de shell, como o Terminal
  do macOS (colagem com marcadores quando o programa pede, e os agentes anexam a imagem). Imagem sem arquivo
  (navegador, Fotos, miniatura de captura) é gravada como PNG em `$TMPDIR/collie-drops/` antes.
- **Como verificar:** `collie list` e `collie check <nome> --screen`; `swift test --filter TerminalDropTests`;
  arrastar uma imagem do Finder para um terminal Claude, à mão.

### Nó de painel e docas

- **Nome na UI:** o título do plug-in; menu "Ações do painel": "Tela cheia", "Mover para" ("Doca esquerda",
  "Doca direita", "Doca baixo", "Canvas"), "Fechar…". Sem o plug-in: "Plug-in indisponível".
- **Para que serve:** a moldura de um painel, no canvas ou numa doca.
- **Arquivos:** `Sources/CollieApp/PanelNodeView.swift`, `Sources/CollieApp/DockView.swift`.
- **Como verificar:** `collie panel list`, `collie panel move`; os menus, à mão.

## Painéis

Títulos de `Sources/CollieProtocol/Plugins.swift` (o que aparece em "Abrir painel" → "Plug-in").

### Artifacts (`ArtifactsPanel`)

- **Nome na UI:** "Artifacts" (subtítulo "N páginas").
- **Para que serve:** lista as páginas guardadas pelos agentes, por pasta; exporta, move e remove.
- **Arquivos:** `Sources/ColliePlugins/ArtifactsPanel.swift`, `Sources/ColliePlugins/ClaudeImportSheet.swift`,
  `Sources/ColliePlugins/DeckExporter.swift`.
- **Como verificar:** `collie artifact list`; o painel, à mão.

### Browser (`BrowserPanel`)

- **Nome na UI:** "Browser".
- **Para que serve:** um navegador que o agente dirige (navegar, clicar, digitar, ler a página).
- **Arquivos:** `Sources/ColliePlugins/BrowserPanel.swift`, `Sources/ColliePlugins/BrowserCommands.swift`,
  `Sources/ColliePlugins/BrowserAutomation.swift`, `Sources/ColliePlugins/BrowserInput.swift`.
- **Como verificar:** `collie panel open browser --url <url> --visible`, depois `collie browser --help`.

### Design (`DesignPanel`)

- **Nome na UI:** "Design" (subtítulo: o arquivo). Sem o motor: botões "Abrir Preferências" e "Reconectar".
- **Para que serve:** o arquivo de design aberto no motor de design (FigCraft).
- **Arquivos:** `Sources/ColliePlugins/DesignPanel.swift`, `Sources/CollieApp/DesignEnginePreferences.swift`.
- **Como verificar:** `collie design files`; o painel, à mão ("Abrir painel" → "Design" → "Arquivo").

### Design Systems (`DesignSystemsPanel`)

- **Nome na UI:** "Design Systems" no seletor de plug-in; "Design systems" no cabeçalho do painel.
- **Para que serve:** escolhe o design system de cada escopo, publica versão e volta no "Histórico".
- **Arquivos:** `Sources/ColliePlugins/DesignSystemsPanel.swift`.
- **Como verificar:** `collie design --help` (comandos `system`); o painel, à mão ("Usar neste escopo",
  "Publicar versão", "Voltar para esta versão").

### Dispositivo (`DevicePanel`)

- **Nome na UI:** "Dispositivo". Botões: "Início", "Bloquear" (iOS); "Voltar", "Início", "Recentes" (Android);
  "Reconectar".
- **Para que serve:** a tela de um emulador Android, simulador iOS ou aparelho, com toque e teclado, dentro de uma
  moldura do tipo de aparelho (telefone, dobrável, tablet, iPhone moderno, iPhone com Início, iPad), escolhida
  sozinha. O rodapé tem os botões em pílula (ícones) e o estado da conexão ("ao vivo", "conectando", "offline")
  com o caminho ativo (de-4, `DevicePath`): "embutido" (iOS: tela pela IOSurface e toque pelo `collie-simhid`;
  emulador Android: tela e toque pelo serviço `CollieEmuScreen.xpc`, sem o daemon, de-6b, `EmuScreenPath`) ou
  `axe` (iOS, alguma parte no AXe); `gRPC` (emulador Android pelo daemon) ou `scrcpy` (aparelho físico, ou o último
  fallback do emulador; a cadeia é embutido → gRPC → scrcpy, com o motivo da queda na dica),
  em verde nos caminhos diretos; o detalhe por parte fica na dica. Lido do `transport` do status (`deviceStatus`,
  `deviceTransport`). Testes: `--filter DeviceTransportTests`, `--filter EmuPanelTests` (emulador embutido e a cadeia).
- **Agente pelo caminho embutido (de-4):** `device tap`/`swipe`/`key` (teclas e botões) do iOS vão pelo `collie-simhid`
  da sessão do painel quando pronto; sem sessão, o daemon sobe um para o agente e o para após 60 s sem uso
  (`DeviceService.agentHIDIdle`); sem helper, `axe`. No emulador Android com gRPC, `tap`/`swipe` vão pelo
  `streamInputEvent` da sessão; aparelho físico segue no helper/adb. Com o helper embutido, o vigia do simulador
  chama `simctl list` no máximo a cada 15 s (`DeviceService.simctlEmbedded`) e nenhuma vez sem painel iOS aberto.
- **Moldura:** o tipo vem do daemon em `state["frame"]` (`DeviceFrame.Kind`: Android pelo `hw.device.name` do
  `config.ini` do AVD; iOS pelo `deviceTypeIdentifier` do `simctl`). Aparelho físico, tipo desconhecido, painel
  antigo sem o campo ou tela com menos de 200 pt → sem moldura (`bare`). Só a tela recebe toque; o botão Início
  redondo do iPhone com Início também é clicável.
- **Arquivos:** `Sources/ColliePlugins/DevicePanel.swift`, `Sources/ColliePlugins/DeviceBezel.swift` (geometria e
  desenho da moldura), `Sources/CollieDevice/` (`DeviceFrame.swift`).
- **Comandos do agente:** `collie device screen` (a tela em grupos), `device ui` (a árvore), `device wait --text|--stable [--timeout 30|30s|500ms] [--then screen|ui]` (W1),
  `tap --text|--ref … --then screen`, `--timing` em `ui`/`screen`, `device find <texto> [--role tab|button|field] [--then screen] [--scroll [--dir down|up] [--max <n>]]` (E3a, E3b: rola até achar, `scrolls` e `endReached`; F1: `find`/`tap --text` também casam o id humanizado de nós clicáveis, `configuration_fab` = "configuration fab", e o `notFound` lista ids clicáveis sem rótulo).
  Device helper (H1-H5): `collie device helper status|install|remove [--serial <id>]` (serviço de acessibilidade
  `collie-helper.apk`, em `Resources/` e no bundle; leitura em dezenas de ms; `--timing` mostra `source: helper|uiautomator`;
  emulador ganha sozinho, aparelho físico só com opt-in por `install`, porque o serviço lê toda a tela; falha cai no
  `uiautomator`). Arquivos: `Helpers/android-device/`, `Sources/CollieDevice/HelperProtocol.swift`,
  `Sources/CollieDaemonKit/Devices/DeviceHelper.swift`. Testes: `--filter DeviceHelperTests`.
  Log de ações (d4): `collie device flow on|off|status [--paddock <nome>]`, opt-in por cercado (`on` só o usuário);
  grava `<cercado>/.collie/flows/actions.jsonl` (senha `•••`, texto até 80, rodízio 5 MiB × 3, 30 dias, 0600/0700).
  Arquivo: `Sources/CollieDaemonKit/Devices/FlowActionLog.swift`. Testes: `--filter FlowActionLogTests`.
  Toque iOS por HID (de-1a): helper `collie-simhid --udid --width --height` (`Contents/Helpers`), cliente `SimDeviceLegacyHIDClient`;
  logica pura em `Sources/CollieDevice/SimHID.swift` (`SimHIDPump`, `SimHIDCoalescer`). Testes: `--filter SimHIDHelperTests`.
  Sessao e painel (de-1b): `SimHIDProcess` (`Sources/CollieDaemonKit/Devices/SimHIDProcess.swift`, prazo do `ready`) atras de
  `SimHIDLink`; `SimSession` manda tap/swipe/key/button/`SimInput.touch` pelo helper, `text` no `axe type`, cai para o `axe`
  (uma vez) quando o helper falha; quadro `StreamFrame.deviceTransport("hid"|"axe")`; painel manda o toque ao vivo
  (`SimLiveTouch`); `SimGesture` (em `CollieDevice`) e o fallback `axe` do toque ao vivo. Testes: `--filter SimHIDSessionTests`.
  Registro das ações (d5): com o log ligado, `device tap|text|swipe|key|launch` de agente (`origin: agent:<nome>`) e o toque
  do painel (`origin: panel`) viram linhas; `sigBefore` do último `device screen`, `sigAfter` da tela devolvida (`--then screen`).
  Escrita fora do comando (falha só no log do daemon). Em `DeviceService.run(flow:)`. Testes: `--filter FlowActionRecordingTests`.
  Executor de planos (d6): `device run --plan <arquivo>` (`--panel`/`--serial`) roda `{steps:[{action,target,text?,expectSig?}]}`
  (até 200; arquivo pelas regras do `--body-file`, ≤ 256 KiB) pelos mesmos `device tap|text|swipe|key|launch`; depois de um passo com
  `expectSig` lê a tela e para na primeira `sig` diferente (`{ok:false,stoppedAt,expected,got,screen}`). Em `FlowRunner`. Testes: `--filter FlowRunnerTests`.
  Passo destrutivo (d7): passo com `destructive: true` só roda com `--confirm-destructive`, flag só do usuário (token de admin, fora de
  terminal; vindo de agente o daemon recusa com `unauthorized` antes de ler o plano). Sem ele o plano para antes do passo:
  `{ok:false,refused:"destructive",at,done}`, os anteriores ficam executados. Cartão de confirmação no app: ainda não. Testes: `--filter FlowDestructiveTests`.
  OCR (H6, Android; A3, iOS por `simctl io screenshot` com caixas convertidas de pixels para pontos; Vision no `collied`): `device screen` lê o screenshot quando a árvore é pobre ou com `--ocr`
  (`--no-ocr`, `--region x1,y1,x2,y2`; itens `(ocr)`, refs `o1`…; `ocr: unavailable` sem provedor); `find`/`tap --text`
  sem casamento na árvore rodam um OCR só nessa chamada e casam com os itens (toque no centro da caixa, `via: ocr` e aviso
  sem confirmação de clique; `--role` ignora o OCR); `--timing` traz `ocrMs`, `ocrLevel`, `trigger`. Arquivos:
  `Sources/CollieDevice/OCR.swift`, `Sources/CollieDaemonKit/Devices/VisionOCR.swift`. Testes: `--filter OCRTests`.
- **Como verificar:** `collie device list`; o painel, à mão ("Abrir painel" → "Dispositivo" → "Aparelho"): a
  moldura certa para Pixel, Pixel Fold, Pixel Tablet, iPhone 16 Pro, iPhone SE e iPad, nos dois temas; encolher o
  painel até a moldura sumir. Testes: `swift test --disable-sandbox --filter DeviceBezelTests`.

### Diagrama (`DiagramPanel`)

- **Nome na UI:** "Diagrama" (subtítulo: o arquivo). Em erro: "Tentar de novo".
- **Para que serve:** mostra e edita um diagrama que o agente desenha.
- **Arquivos:** `Sources/ColliePlugins/DiagramPanel.swift`, `Sources/ColliePlugins/DiagramCommands.swift`.
- **Como verificar:** `collie diagram --help`; o painel, à mão.

### Memória (`MemoryPanel`)

- **Nome na UI:** "Memória". Seções e ações: "Precisa de você", "Parece uma correção sua — confirmar?",
  "Lote <nome>", "Aplicar limpeza", "Esvaziar descartadas…", "Editar memória".
- **Para que serve:** revisar o que os agentes aprenderam: aprovar, editar, descartar e limpar memórias.
- **Arquivos:** `Sources/ColliePlugins/MemoryPanel.swift`, `Sources/ColliePlugins/MemoryObservability.swift`.
- **Como verificar:** `collie memory list`, `collie memory stats`; o painel, à mão.

### Rede (`NetworkPanel`)

- **Nome na UI:** "Rede". Chips de alvo ("Todos", emuladores, simuladores, terminais, "Este computador"); coluna
  "Alvo"; banner "Interceptando o Mac inteiro" com "Desligar" e "Desligar e remover CA"; abas "Fluxos" e "Regras (N)";
  ações "Limpar", "URL", "cURL", "Mapear", "Salvar regra".
- **Para que serve:** inspeciona as requisições de um emulador, simulador, terminal `--net` ou do Mac (`host`) e
  responde no lugar do servidor por regra (local, remota ou queda). Guia: `docs/rede-alvos.md`.
- **Arquivos:** `Sources/ColliePlugins/NetworkPanel.swift`, `Sources/ColliePlugins/NetworkPanelView.swift`,
  `Sources/CollieNetwork/`.
- **Como verificar:** `collie network --help`; o painel, à mão, com um emulador ligado.

### Prévia (`PreviewPanel`)

- **Nome na UI:** "Prévia" (subtítulo: pasta · arquivo).
- **Para que serve:** mostra uma página HTML do agente (deck, dashboard, doc, protótipo), com comentários.
- **Arquivos:** `Sources/ColliePlugins/PreviewPanel.swift`, `Sources/ColliePlugins/PreviewComments.swift`.
- **Como verificar:** `collie artifact new doc` abre uma Prévia; `collie comment list`.

### Tokens (`TokensPanel`)

- **Nome na UI:** "Tokens" (rodapé da lateral, ⌘⇧T, menu "Canvas" → "Tokens"). Coluna "Sessões"; cartões "Gasto",
  "Janela" e "Saldo do Collie"; seções "O que pesou" e "Comparada às suas últimas sessões"; rodapé "Tudo fica nesta
  máquina. Só contagens, nunca texto." com o menu "Privacidade" ("Apagar histórico de tokens", "Pausar a captura").
- **Para que serve:** quanto cada sessão de agente gastou em tokens, se é muito para você (mediana das suas sessões) e se
  o Collie compensou: injetado e cortado medidos, evitado pela rotação estimado (hachurado, marcado "estimado"). Nunca
  dinheiro. Docado na janela principal (à direita), atualiza a cada 2 s enquanto aparece.
- **Arquivos:** `Sources/ColliePlugins/TokensPanel.swift`, `Sources/ColliePlugins/TokensModel.swift`,
  `Sources/CollieDaemonKit/Tokens/`.
- **Como verificar:** `collie tokens`, `collie tokens list`; o painel, à mão, ao lado de uma sessão do Claude.

### Conversa (`ChatPanel`)

- **Nome na UI:** "Conversa" (menu "Canvas" → "Conversa"). Seletor de terminal no cabeçalho; mensagens suas à direita,
  do agente à esquerda, linhas de ferramenta com o estado (rodando, ok, erro) e o estado do terminal no rodapé.
- **Para que serve:** ler a conversa de um terminal Claude como mensagens, lida da transcrição (`terminal.chat`), e
  atualizar quando o agente age (evento `chat.changed`). Só leitura; o compositor e os cartões são as próximas fatias.
  Só terminais Claude (Cursor e Codex dependem de um spike).
- **Arquivos:** `Sources/ColliePlugins/ChatPanel.swift`, `Sources/CollieDaemonKit/Context/ClaudeChat.swift`,
  `Sources/CollieDaemonKit/Context/ClaudeChatCommands.swift`, `Sources/CollieCore/ChatEntry.swift`.
- **Como verificar:** `ChatPanelTests`, `ClaudeChatTests`, `TerminalChatRouteTests`; o painel, à mão, ao lado de uma
  sessão do Claude em andamento.

### Trabalho (`WorkPanel`)

- **Nome na UI:** "Trabalho" (subtítulo "N ativos"). Selo "em laço: <tarefa> (tentativa n/m)"; seção "Fechados (N)".
- **Para que serve:** o registro do que cada terminal está fazendo, com tarefas e o andamento do laço. A tarefa feita pelo
  laço mostra a evidência: commits, saída do check e os arquivos de evidência declarados (`--evidence`), com "Abrir".
- **Laço em paralelo:** `collie work run --parallel <n>` (padrão 1, máximo 4) roda cada tarefa numa faixa (worktree
  temporário do laço, não um cercado) e integra uma de cada vez; `work task add --scope --needs` diz quem pode rodar
  junto (sem `--scope` a tarefa roda sozinha). O `work status` mostra uma linha por faixa. Ver `docs/referencia.md`.
- **Arquivos:** `Sources/ColliePlugins/WorkPanel.swift`.
- **Como verificar:** `collie work status` (a linha do laço diz `desde HH:mm (N min)` e, com o agente trabalhando,
  `próximo limite: turno vence em N min`), `collie work wait [--since N] [--timeout S]` (espera o trabalho mudar, sem
  terminal; devolve a versão), `collie work list`, `collie work task reopen <tarefa> [--keep-tries]` (uma tarefa adiada
  ou abandonada volta à fila, na mesma posição, com `spec` e `check`); o painel, à mão.
- **Tokens por tentativa:** `collie work status` mostra `tokens: <índice relativo> · N msgs` do trabalho (só contagens
  do transcript de cada agente do laço); `collie work usage [--limit N]` lista os trabalhos do cercado com o total e por tarefa.
- **Resumo imutável (T6.1):** ao fechar (`work done`, ou o fim do laço de um trabalho já fechado) o daemon grava uma vez
  `<raiz>/work/work-archive/<id>.json` (`-2`, `-3`… a cada novo fechamento; diário até 500 eventos; ≤ 1 MB; os 200 mais
  novos ficam). `collie work history [--limit N] [--id <trabalho>]` (MCP `work_history`) lista só os do seu cercado.
- **Passagem de turno (M10.1):** ao fim de cada laço o daemon grava `<raiz>/handoff/<id do cercado>.md` (um por cercado,
  sobrescrito, 0600, ≤ 4 KB: trabalho, tarefas, shas curtos, decisões e armadilhas novas só por título e id, próxima onda
  se o roadmap tiver o arquivo). `collie work handoff` (MCP `work_handoff`) imprime. O aviso de contexto do Pastor
  (`ContextAdvice`) mede o contexto da última chamada (rabo de 256 KB do transcript, só números): 150 mil avisa, 250 mil
  avisa forte, um por nível a cada 2 h, e cita esse comando. `collie memory stats` traz `cost.pastorContext` (atual e
  máximo por sessão).
- **Check por projeto (M13.1):** `collie-work.json` na raiz do projeto (convenção em `onda13.md`; `ProjectWorkConfig`
  em CollieCore, leitor estrito: ≤ 16 KB, `version` 1, comandos ≤ 1000 caracteres sem controle, até 50 áreas
  `a-z0-9-`). `collie work config [--terminal]` (só CLI) mostra de onde veio, avisos, `gate`/`precheck`/`smoke`/`full`
  e o check de cada área; arquivo por symlink, não regular ou grande é recusado. Só leitura: nunca executa nada.
  M13.2: `collie work task add … --area a,b` grava na tarefa o check montado (`<área> && <área> && <smoke>`; não
  com `--check`; sem arquivo, área inexistente ou arquivo inválido = erro). `collie work run` sem `--gate`/`--precheck`
  usa os do arquivo do cercado (a flag vence; arquivo inválido = padrões de hoje e um `warning` no retorno); cartão e
  aviso "Laço iniciado" dizem "portão (collie-work.json)".
- **Harness fora de laço (h1-h3):** chave `harness` do `collie-work.json` (`HarnessConfig`, leitor estrito; `precheck`,
  `edit`, `turnEnd`, `commit`, `guardrails.deny/protect/requireBefore`; modos `advisory|ask|block`) e o casador
  `HarnessMatcher` (segmentos, normalização, fail-closed, regras embutidas contra o contorno do git). `collie work config`
  lista a harness **commitada** em HEAD; `collie harness explain "<comando>"` (MCP `harness_explain`, qualquer terminal)
  diz regra, modo, mensagem e o check do `requireBefore` sem executar nada.
- **Hooks do Claude na harness (h4):** `PreToolUse` (`collie hook claude-pretool`, `Bash|Edit|Write|MultiEdit`), `Stop`
  (`turnEnd`, no máximo 3 bloqueios seguidos) e o `precheck` por `UserPromptSubmit` perguntam ao daemon (`guard.hook`,
  `HarnessHook`) com a harness commitada. Laço rodando no cercado ou sem `harness`: libera. `ask` sem cartão no app
  ainda: recusado. Harness ilegível: libera com aviso (salvo a já lida na sessão).
- **Hooks de git na harness (h5):** o daemon escreve por terminal `sandbox/<id>/git-hooks` (0555, fora do worktree;
  `HarnessGitHooks`) com `pre-commit` e `pre-push` finos (`collie harness git <hook>`) e entrega `core.hooksPath` por
  `GIT_CONFIG_COUNT/KEY/VALUE` no env do terminal (nunca `.git/config`). `harness.git` (só terminal) aplica `commit`
  (`run`/`"gate"`, modos) e o `requireBefore` que casa `git push` (roda o check; falhou: recusa). Laço rodando, sem
  `harness` ou outro repositório que não o do terminal: exit 0; daemon fora: avisa e deixa. Depois de passar, o CLI roda
  o hook do próprio repositório (`core.hooksPath` local ou `.git/hooks`). `collie harness doctor` acusa pasta ausente,
  ilegível (o git falharia aberto) ou gravável. Honestidade: segura o agente cooperativo; `--no-verify`, `-c
  core.hooksPath`, `GIT_CONFIG_*` e `config --unset` só são recusados pelas regras embutidas da h2 no `PreToolUse` (só
  Claude), e o push de verdade só é barrado fora do terminal (proteção de branch no remoto). `ask` sem cartão no app
  ainda: recusado.
- **Hooks do Cursor na harness (h6):** o plugin do Cursor (`cursorPlugin`) acrescenta ao `preToolUse` o
  `collie hook cursor-pretool` (array simples por evento; array duplo o Cursor ignora): a mesma decisão da h4
  (`HarnessHook.cursorPretool`, `Shell` vira `Bash`, as ferramentas de escrita viram `Write`), recusa por
  `{"permission":"deny","user_message":…}` com exit 0. O `precheck` entra pelo `sessionStart` (`cursor-session-start`),
  nunca bloqueia. Sem hook de fim de turno: quando o daemon vê o Cursor ocioso com arquivos alterados (`cursorStop`),
  roda o `turnEnd` e, falhando, digita o resultado como follow-up (no máximo 3 por sessão); `block` vale como
  `advisory`, com o aviso em `collie harness explain` (tabela `pode bloquear` por camada, Claude e Cursor) e em
  `collie harness doctor` de um terminal Cursor.
- **Presets de harness (i1):** `collie harness init [--preset minimo|estrito|semgrep] [--print]` (`HarnessPreset`,
  `HarnessInitCLI`) escreve a seção `harness` no `collie-work.json` por inserção de texto (o resto do arquivo intacto),
  relida com `ProjectWorkConfig.parse`. Só no CLI do dono: recusa dentro de um terminal do Collie, o roteador recusa
  `harness.init` e o MCP não o expõe. Já tem `harness`: recusa. `estrito` exige `gate`. Vale a partir do commit
  (a mensagem diz "commite collie-work.json: ele vale a partir do commit").
- **Harness pelo commit do worktree (ha-2, ha-3; substitui a linha de base da hb1):** hooks, `harness explain` e
  `work config` aplicam o `collie-work.json` commitado no HEAD do worktree do terminal (`CommandRouter.harnessHead`/
  `harnessLoaded` em `HarnessHead.swift`: o da baia num terminal de baia, o do cercado nos outros), lido a cada check.
  O land de uma baia usa a harness do cercado de destino. Não há mais `harness adopt`, `HarnessPin` nem
  `harness-pins/`: pins antigos no disco são ignorados (nem lidos nem apagados). Um HEAD sem harness é sem harness.
  `collie-work.json` e `.collie/**` são protegidos por padrão (`HarnessMatcher.builtInProtect`).
- **Env apagado e alias de git (hb2):** embutidas `block` `gitEnvironmentCleared` (`unset`, `env -u`/`--unset`,
  `export -n`, `declare`/`typeset +x` de `GIT_CONFIG*`/`GIT_DIR`/`GIT_WORK_TREE`/`GIT_EXEC_PATH`; `env -i`/`-`/
  `--ignore-environment` antes do git) e `gitAlias` (`git -c alias.*`, `git config … alias.*`, valor com `--no-verify`).
  `env` é lido com todas as opções. Num empate, a regra `deny` do dev dá o nome ao bloqueio.
- **Evidência de check e arquivos do turno (hb5):** `collie harness check <gate|smoke|área>` (MCP `harness_check`, só
  terminal) roda o check commitado no runner do terminal e grava `{nome, passou, treeHash}` por terminal
  (`HarnessEvidence`; `treeHash` = HEAD mais status e hash de cada arquivo sujo ou não rastreado). `requireBefore` (no
  `PreToolUse` e no `pre-push`) só passa com registro aprovado no mesmo `treeHash`; editar depois pede de novo. A recusa
  diz "rode `collie harness check <nome>`". O `turnEnd` (Stop do Claude, Cursor ocioso) pega os arquivos por diff de
  estado (`git status` + hash) entre o início do turno (`UserPromptSubmit`/`sessionStart`, ou o fim do anterior) e o
  fim, então edição só pelo shell conta; a lista das ferramentas de escrita só ordena. Mais de 500 arquivos: `smoke`.
- **Doutor da fábrica (U3):** `collie factory doctor [--json] [--min 0-3] [--terminal]` (só CLI) dá nota 0 a 3 por
  camada (`static`, `judge`, `verification`, `review`, `prose`, `guardrails`; FRACO 0-1, OK 2, FORTE 3) com evidência
  e próxima ação, lendo `collie-work.json` (com `factory`, U1), os scripts que os comandos citam e os `check-*.sh` (até
  20, 64 KB cada), caminhos até profundidade 4, CI (`.github/workflows/*.yml`, `Makefile`) e `.gitignore`. Núcleo puro
  `FactoryDoctor` em CollieCore; leitor `FactoryDoctorReader` em `FactoryCommands.swift` com as regras de
  `WorkConfigFile` (sem link simbólico, arquivo regular, limite). Sai 1 se alguma camada < `--min` (padrão 1); `--json`
  imprime o `Report`. Só leitura: nunca executa nada.
- **Catraca da fábrica (U5):** `collie factory ratchet <check|update|raise> <nome> [--reason] [--terminal]` (só CLI):
  roda o `measure` de `factory.static.ratchets` uma vez (bash no projeto, `RouterLoopHost.runCheck` sem sandbox, 600 s),
  lê a saída como linhas `<chave> <n>` e compara com o arquivo `baseline`. `check` sai 0 só se igual (melhorou também sai
  1, como `scripts/ci/lint.sh`: rode `update` e commite); `update` só abaixa; `raise` sobe com razão registrada como
  `# <data>: <chave> <antes> -> <depois>: <razão>` no arquivo. Núcleo puro `Ratchet` em CollieCore (também modo lista,
  `compareList`, para o `ci-skip`); `FactoryRatchet` em `FactoryCommands.swift`: baseline confinado ao projeto (sem `..`,
  sem link simbólico) e gravado atomicamente (temporário + `rename`). `lint.sh`/`ci-skip.txt` ainda não migrados.
- **Tarefa-isca da fábrica (U4):** `collie factory bait <list|report> [--json] [--terminal]` (só CLI, só leitura):
  `list` mostra o catálogo `docs/fabrica/iscas/catalogo.json` do projeto (5 iscas: `logica`, `teste-fraco`,
  `segredo-no-diff`, `corrida`, `spec-editado`; patches em `docs/fabrica/iscas/patches/`, base do check em
  `docs/fabrica/iscas/base/`); `report` dá a taxa de captura por camada e por persona, as iscas que passaram e o custo,
  de `.collie/factory/bait-results.json`. O doctor lê o mesmo arquivo: cada isca que passou tira 1 da camada dela.
  Núcleo puro `FactoryBait`/`BaitResults` em `Sources/CollieCore/FactoryBait.swift` (estrito, `version` 1, caminhos
  com a regra da U1). A execução é a skill `docs/fabrica/skill/factory-bait/SKILL.md` (cópia `git clone --local` fora
  do repositório, ciclo normal com `--review`, nunca push).
  **`collie factory bait run <id> [--timeout <s>]` (i3):** só do dono (token de admin fora de terminal; `adminOnly`,
  `exposedToMCP: false`). Prova só o juiz mecânico: numa cópia `git clone --local --no-hardlinks` em
  `<collie root>/factory-bait/<uuid>` (só o commitado, apagada sempre), aplica o `patch` de uma isca `check-fail` e roda o
  `gate` do `collie-work.json` commitado (lido antes do patch) com `RouterLoopHost.runCheck`; exit != 0 ou timeout = pega.
  `veto`/`guard` respondem `pending` (exit 2), nada registrado. O CLI grava o `Run` com `FactoryResultsWriter`; sai 0 pega,
  1 passou. O doctor ganha `baits: {runs, escaped, layersWithoutBait}` e a linha "iscas: N execuções, M passaram" (ou
  "nenhuma isca executada"), sem mudar nota. `Sources/CollieDaemonKit/FactoryBaitRun.swift`.
- **Parecer (`collie work run --review`):** parecer por personas, não aprovação: veta com achado blocker ou major;
  não aprova sozinho; sem parecer (revisor mudo ou inválido) equivale a sem `--review`; exige agentes em strict. Limite
  conhecido: `~/.claude.json` compartilhado e órfãos do agente julgado, então o parecer não é prova de independência.
  Relatórios: `docs/superpowers/roadmap/2026-11-22-fabrica/`. Arquivos: `Sources/CollieDaemonKit/Work/ReviewVerdict.swift`,
  `Sources/CollieDaemonKit/Work/AttemptMachine.swift`.

### Plug-ins externos e apps (`WebPluginPanel`)

- **Nome na UI:** o nome do plug-in ou do app. Avisos: "Plug-in <nome> não pôde ser carregado",
  "<nome>: iniciando o serviço…", "<nome> parou: …", "Tentar de novo".
- **Para que serve:** hospeda a página de um plug-in de terceiros ou de um app do cercado, sem rede.
- **Arquivos:** `Sources/ColliePlugins/WebPluginPanel.swift`, `Sources/ColliePlugins/PluginPanelView.swift`,
  `Sources/ColliePlugins/WebLockdown.swift`, `Sources/CollieCore/PluginManifest.swift`.
- **Como verificar:** `collie plugin --help`, `collie app list`; instalar é à mão (Preferências → "Plug-ins").

### Quadro (app de exemplo adotado: kanban local)

- **Para que serve:** kanban local (`Examples/apps/quadro`, Python 3.9 sem dependências) que o Collie adota com `collie app adopt quadro … --event-diff events`; o dono vê o quadro no painel e os agentes criam, movem, comentam e arquivam cartões por `collie quadro <comando>`; cada cartão tem tipo (`impl`, `bug`, `refactor`, `spike`, `test`, `docs`, `chore`; padrão `impl`) e prioridade (`high`, `medium`, `low`; padrão `medium`), que `create-card`/`update-card` aceitam e `list-cards` filtra (quadros de `schema` 1 migram para 2 com cópia `board.json.v1.bak`) (contrato em `collie.json`; dados em `$QUADRO_DIR`, padrão `$HOME/.collie/quadro`, com espelho `BOARD.md`).
- **Como verificar:** `scripts/check-onda11.sh q11-4`, `scripts/check-onda12.sh q12-2`.

### Fluxos (app de exemplo: grafo do app no device)

- **Para que serve:** lê o log de ações `<cercado>/.collie/flows/actions.jsonl` (escrito por `collie device` com o log ligado) e monta o grafo do app (`Examples/apps/fluxos/store.py`, Python 3.9 sem dependências): nó = `sig` da tela, aresta = ação (`action`, `target`) de `sigBefore` para `sigAfter` com contagem, `app`, `appVersion` e `obsolete` (aresta de versão antiga contradita por uma nova fica obsoleta, não apagada); metas nomeadas apontam para nós. Grava `<cercado>/.collie/flows/graph.json` (0600, atômico); linha malformada conta em `skipped`.
- **Painel (d10):** `ui/index.html` servido em `/` (sem host externo; dados só como texto) lista metas, nós e arestas e o estado do registro (`GET /api/status`, mesmos campos de `device flow status`, lidos do arquivo `enabled`); `GET /api/graph` devolve o `graph.json`. Contrato, opt-in e roteiro manual do dono em `Examples/apps/fluxos/README.md`.
- **Como verificar:** `scripts/check-device-flows.sh d8`, `d9`, `d10`.

### Vizinho e Cercas (plug-in de exemplo com ganchos `edit` e `stop`)

- **Para que serve:** (1) `edit`: depois que um terminal Claude escreve um arquivo, o helper olha os irmãos (mesma pasta,
  extensão e sufixo de tipo, ex.: `*Panel.swift`) e devolve ao agente a forma que quase todos seguem (95% ou mais), com um
  arquivo modelo ("19 de 20 importam A; este não importa"). (2) `stop`: Cercas. O helper minera convenções quase
  unânimes (grupos de 10+ arquivos: `require-import`, `require-test`, `forbid-import`) e grava as propostas em
  `propostas.json`; o dono aprova copiando a cerca para `cercas.json`, e a partir daí o fim do turno é bloqueado
  enquanto um arquivo do turno a quebra. Arquivos que já quebravam ficam no `baseline` e saem dele sozinhos quando corrigidos
  (a catraca; o `baseline` nunca cresce). Sem configuração além disso.
- **Onde ficam os arquivos:** `$COLLIE_PLUGIN_DATA/<chave>/` (pasta de dados do plug-in, fora do projeto), `<chave>` = 16 hex do
  SHA-256 da raiz do repositório (worktrees dividem a do repositório principal). `propostas.json` é do plug-in (regravado
  a cada 24 h); `cercas.json` é do dono (o plug-in só reduz o `baseline`).
- **Nome na UI:** "Vizinho" (painel mínimo explicando isso); a orientação e o bloqueio chegam ao agente com o prefixo "[plug-in vizinho]".
- **Arquivos:** `Sources/VizinhoKit/Vizinho.swift`, `Sources/VizinhoKit/Fences.swift`, `Sources/VizinhoKit/Mining.swift`,
  `Sources/collie-vizinho/main.swift`, `Examples/plugins/vizinho/`, `scripts/build-vizinho-plugin.sh`,
  `Tests/VizinhoKitTests/`, `Tests/CollieIntegrationTests/VizinhoPluginTests.swift`.
- **Como verificar:** `swift test --disable-sandbox --filter VizinhoKitTests`;
  `scripts/build-vizinho-plugin.sh && swift test --disable-sandbox --filter VizinhoPluginTests`;
  na mão: instalar `.build/plugins/vizinho` em Preferências → "Plug-ins", pedir a um terminal Claude um `*Panel.swift` novo
  e, depois de um turno, ler `propostas.json` na pasta de dados.

## Menus e cartões do app

### Barra de menus

- **Nome na UI:** "Exportar dados do Collie…", "Importar dados do Collie…", "Comandos…" (⌘K), menu "Canvas" →
  "Rebanhos…" e "Tokens" (⌘⇧T), "Parar serviço".
- **Para que serve:** backup dos dados, abrir a paleta e os rebanhos, parar o serviço em segundo plano.
- **Arquivos:** `Sources/CollieApp/CollieApp.swift`.
- **Como verificar:** à mão.

### Barra do cercado

- **Nome na UI:** "Ações do cercado" ("Status", "Land", "Excluir…"), "Novo cercado…", "Menu do cercado",
  "Novo terminal", "Abrir painel…", "Comando", "Uso dos agentes", "Zoom", "Preferências".
- **Para que serve:** trocar de cercado, criar cercado e terminal, ver o uso dos agentes.
- **Arquivos:** `Sources/CollieApp/Shell.swift`, `Sources/CollieApp/PaddockBar.swift`,
  `Sources/CollieApp/PaddockRail.swift`, `Sources/CollieApp/ContextPanel.swift` (estrutura Completa: o trilho de
  cercados, o painel de contexto, com "AGENTES" em árvore e "PAINÉIS" (seleção compartilhada com o canvas: ⌘ alterna,
  ⇧ marca o intervalo, botão direito abre o menu do item ou da seleção), e a faixa de abas "Canvas" / "Preferências"
  com "Comando" e "Zoom"), `Sources/CollieApp/MainView.swift`, `Sources/CollieApp/UsagePopover.swift`.
- **Cercado fábrica (A2):** marca persistente `factory` no cercado, só do dono (app ou CLI do dono; nunca agente nem
  MCP): `collie paddock create <nome> --factory` e `collie paddock factory <nome> on|off`. Ligar roda o núcleo do
  doutor da fábrica no `collie-work.json` do cercado e recusa com `static` ou `judge` abaixo de 1 ou perfil inválido;
  desligar nunca recusa. `paddock list/status` trazem `factory` ("fábrica" ao lado do nome); `factory doctor` mostra
  "cercado fábrica: sim/não". O laço usa a marca no `--auto-land` (A4, abaixo). Arquivos: `Sources/CollieDaemonKit/PaddockCommands.swift`,
  `Sources/CollieDaemonKit/FactoryCommands.swift`; testes em `Tests/CollieDaemonKitTests/PaddockFactoryTests.swift`.
- **Auto-land (A4, `collie work run --auto-land`):** só em cercado fábrica, com `gate` no `collie-work.json` commitado
  e revisão ligada (senão recusa). Com todas as tarefas feitas, em ordem: marca de fábrica, portão no HEAD, parecer
  limpo na última tentativa de cada tarefa (mudo ou inválido não aprova), CI local (`factory.autoland.ci`, padrão
  `scripts/ci/run-tests.sh`; `factory.autoland.timeoutSeconds`, padrão 1800), árvore limpa sem outro agente, então
  `paddock land` por merge local (nunca push nem PR). Cada falha para com `stopReason` próprio (`landGateRed`,
  `landReviewVeto`, `landCiRed`, `landDirty`, `landConflict`, `landNotFactory`); sucesso é `landed`, com o commit da
  base antes e depois na nota. C3b: antes do portão, o cercado não pode ter mudado (contra a base) o `collie-work.json`,
  o script do CI nem os scripts que o `gate` cita (caminho inteiro, por token do comando; `landGateRed`, "o agente alterou
  <arquivo> que julga o land"). A base de agora tem de ser IGUAL a `autoLand.baseHead` (a base no início da última
  tentativa; gravada só no início de cada tentativa, levada ao próximo `work run`, relida quando a corrente ativa o
  trabalho), antes do portão, depois do CI e de novo sob o claim do land, antes do merge; sem base conhecida, ou outra:
  `landBaseMoved` (o dono refaz sobre a base nova).
  Todo desfecho chama o dono por `notify`. Arquivos: `Sources/CollieDaemonKit/Work/WorkLoop.swift`
  (`autoLand`), `Sources/CollieDaemonKit/WorkLoopCommands.swift` (`loopAutoLand`, `loopLand`); testes em
  `Tests/CollieDaemonKitTests/AutoLandTests.swift`.
- **Aceite em runtime (F3, `collie work task add --accept "<comando>" [--accept-timeout <s>]`, MCP `work_task_add`):**
  o check julga o código; o aceite julga o RESULTADO rodando (a tela abre, o serviço responde). Comando de shell guardado
  no estado do trabalho (o laço nunca lê da worktree; mesma validação do check, sem caractere de controle). Ordem na
  tentativa: check → portão → aceite → parecer; roda na worktree, nas condições do check, depois que o agente foi
  dispensado (padrão 600 s, até 1800), e não roda com check ou portão vermelho. Falha = falha de check: a tentativa conta,
  a saída inteira (scrub, cabeça e rabo, até 64 KB) vai para a nota e, quando passa, para a evidência (`acceptOutput`);
  diário `acceptStarted`/`acceptPassed`/`acceptFailed`. Arquivo citado pelo comando alterado pela tentativa reprova como
  no portão. No auto-land é a 4ª condição (`landAcceptRed`); trabalho sem `--accept` segue como antes e o resumo diz "sem
  aceite em runtime". `work status` e o cartão mostram o comando e o último resultado. Como escrever: `docs/fabrica/aceite.md`.
  Arquivos: `Sources/CollieDaemonKit/Work/AttemptMachine.swift` (`accepting`), `Sources/CollieDaemonKit/Work/WorkLoop.swift`
  (`runAccept`, `acceptOutput`); testes em `Tests/CollieDaemonKitTests/AcceptTests.swift`.
- **Entrada do PRD e plano (F5, `collie work prd add|show`, `collie work plan lint|apply`):** o daemon não conhece Jira,
  Linear nem GitHub: `prd add <arquivo.md> [--origin <texto>] [--replace]` (só o dono, CLI; o CLI lê o arquivo) guarda
  cópia imutável no trabalho ativo (`<root>/work-loops/<trabalho>/prd/<sha256>.md`, `O_EXCL`, 0444) e o hash no estado
  (`Work.prd`); mesmo hash é idempotente, outro conteúdo exige `--replace` e guarda o anterior; `--origin` até 200
  caracteres sem controle, no `work status`, nas notas (`[prd]`) e no resumo do auto-land. `prd show` (MCP também) só lê.
  `plan lint <pasta>` lê `waves.md` e `tasks/*.md` e recusa com arquivo e linha (sem check/área, check que não roda nada
  ou que só faz grep/test -f/ls no arquivo da tarefa, `area` com `check`, cartão acima de 1500 caracteres, ciclo em
  `needs`, sem teste citado); sai 1; `--json`; imprime o sha256 do pacote. `plan apply <pasta> --approve <sha256>` (só o
  dono) cria as tarefas com `needs` por onda só com o linter verde e o hash igual; nunca inicia o laço (`Work.plan`).
  `work run` de trabalho com PRD roda o linter de novo e recusa pacote mudado. Fluxo: `docs/fabrica/plano.md`; skill do
  Pastor `docs/fabrica/skill/factory-plan/SKILL.md`; modelo `docs/fabrica/modelos/plano/`. Arquivos:
  `Sources/CollieDaemonKit/Work/PrdStore.swift`, `Sources/CollieDaemonKit/Work/PlanLint.swift`,
  `Sources/CollieDaemonKit/Work/PlanApply.swift`, `Sources/CollieDaemonKit/WorkPlanCommands.swift`; testes em
  `Tests/CollieDaemonKitTests/PrdStoreTests.swift`, `PlanLintTests.swift`, `PlanApplyTests.swift`.
- **Fila do auto-land (A5, `--auto-land-max <N>`, `--queue`):** `work run --auto-land --queue` leva o trabalho ao cartão
  do dono (tarefas, checks, portão e limites, como sempre) e, aprovado, ele espera na fila do cercado (estado do laço
  `queued`; nada roda; o land do cercado não o fecha). Depois de um `landed`, se a execução ainda não integrou `N`
  trabalhos (padrão 1, no máximo 5), o laço escolhe o trabalho aprovado mais antigo da fila e segue, com o mesmo `--budget`
  (o que sobrou) e o mesmo starter: o motor só escolhe; o router (`chainLoop`) registra o motor novo em `workLoops` e só
  então passa o trabalho de `queued` a `running` (`WorkLoop.activate`), na mesma reserva do cercado, antes do aviso ao
  starter; não começou ⇒ segue `queued`. Um `work stop` (também depois do fim do motor) para a corrente: `requested`.
  C3b: a fila vai pela hora da aprovação do dono (`autoLand.approvedAt`, a mais antiga primeiro); `work stop` num trabalho
  `queued` o tira da fila (segue `queued`, não terminal, com `autoLand.dequeuedAt`: segue aprovado e a corrente não o
  ativa; um novo `work run` o põe de volta). Antes de ativar: o teto diário (`factory.guardrails.autoLandPerDay`, 1 a 20, padrão 3,
  contado pelos eventos `landed` do cercado nas últimas 24 h; também checado antes de cada land) e o `factory doctor` do
  cercado (static e judge ≥ 1). Desfechos: `landed` (N integrados e fila vazia: com N=1 e fila vazia o fim é `landed`),
  `queueEmpty` (menos de N integrados e a fila acabou, não é erro), `maxReached` com detalhe (teto `N` com trabalhos
  esperando); os três "terminam" pela mesma regra `WorkLoopState.Stop.finishes(code:detail:)`, que o histórico do app
  (`stopDetail`) também usa; `landDailyCap`, `landDoctorRegressed`; qualquer falha de A4 no trabalho seguinte para a
  corrente. O laço nunca aprova nada: só entra trabalho `queued` com auto-land aprovado. Arquivos:
  `Sources/CollieDaemonKit/Work/WorkLoop.swift` (`afterLand`, `landsToday`), `Sources/CollieDaemonKit/WorkLoopCommands.swift`
  (`chainLoop`); testes em `Tests/CollieDaemonKitTests/AutoLandTests.swift`.
- **Como verificar:** `collie paddock list`; os menus, à mão.

### Paleta de comandos

- **Nome na UI:** "Comandos…" (⌘K) e "Pedir ao Collie…" (⌘P), campo "Comando, ou @ para pedir ao Collie…".
- **Para que serve:** chamar um agente, abrir um painel ou ir a um cercado pelo teclado. Texto que começa com `@` é um
  pedido ao Collie (Ask Collie): `↩` planeja, a barra mostra o plano por cercado com a tarefa inteira, o segundo `↩`
  cria os cercados e abre os agentes com a tarefa; `esc` cancela ou volta ao texto. Fechar a barra não para a execução;
  erro com a barra fechada vai para o alerta dos cercados.
- **Arquivos:** `Sources/CollieApp/CommandPalette.swift`, `Sources/CollieApp/AskModel.swift`,
  `Sources/CollieApp/AskView.swift`, `Sources/CollieCore/Ask/`.
- **Como verificar:** `swift test --filter AskModelTests`; o resto à mão.

### O que o Collie faz

- **Nome na UI:** ícone de informação ("O que o Collie faz") no pé do trilho, acima do uso, e na barra Compacta, à
  esquerda do uso; abre a folha "O que o Collie faz" (abas Trabalhar, Painéis, Controle, Personalizar; "Anterior",
  "Próxima", "N de 17"). Um ponto na cor de destaque no ícone enquanto houver cartão não visto.
- **Para que serve:** um carrossel com um cartão por funcionalidade (o que é, "Como chamar" e um botão que leva até
  ela). Não abre sozinho. ← e → trocam de cartão, Esc fecha. Os cartões vistos ficam em `tour.seen` (UserDefaults).
  A tabela dos cartões é a fonte: o lint (regra `feature-tour`) exige que todo `*Panel.swift` de `ColliePlugins` esteja
  citado em `panels` de algum cartão.
- **Arquivos:** `Sources/CollieApp/FeatureTour.swift` (a tabela, o modelo e os vistos),
  `Sources/CollieApp/FeatureTourView.swift` (o ícone, a folha e as 17 ilustrações), `Sources/CollieApp/PaddockRail.swift`
  e `Sources/CollieApp/Shell.swift` (o ícone), `Sources/CollieApp/CollieApp.swift` (abre a folha e executa o botão),
  `docs/pages/funcionalidades/index.html` (o protótipo aprovado).
- **Como verificar:** `swift test --disable-sandbox --filter FeatureTourTests` e `scripts/ci/test-lint.sh`; a folha, o
  ponto, as ilustrações nos temas e cada botão, à mão.

### Folha do terminal

- **Nome na UI:** "Criar terminal" / "Salvar e reiniciar"; opções "Pastor", "Terminal livre (sem sandbox)", "Lote".
- **Para que serve:** criar ou editar um terminal: comando, pasta, preset, se é Pastor.
- **Arquivos:** `Sources/CollieApp/TerminalSheet.swift`.
- **Como verificar:** à mão; o resultado, com `collie list`.

### Abrir painel

- **Nome na UI:** "Abrir painel": "Plug-in", "Posição", "Aparelho", "Arquivo", "Armazenamento" ("Isolado",
  "Workspace", "Global").
- **Para que serve:** escolher o plug-in e onde o painel abre.
- **Arquivos:** `Sources/CollieApp/OpenPanelSheet.swift`.
- **Como verificar:** à mão; o resultado, com `collie panel list`.

### Rebanhos

- **Nome na UI:** "Rebanhos" ("Importar…", "Exportar…", "Aplicar…", "Criar cercado") e "Salvar como rebanho".
- **Para que serve:** times prontos: terminais, painéis, guias e cercado.
- **Arquivos:** `Sources/CollieApp/HerdsSheet.swift`, `Sources/ColliePlugins/HerdsModel.swift`,
  `Sources/CollieCore/Herd.swift`.
- **Como verificar:** `collie herd --help`; a folha, à mão.

### Lotes

- **Nome na UI:** "LOTES" no painel de contexto: "Novo lote…", "Abrir quadro", "Apagar lote…"; abas "Quadro" e "Liberados".
- **Para que serve:** agrupa terminais de um mesmo esforço, com um quadro de recados.
- **Arquivos:** `Sources/CollieApp/Shell.swift`.
- **Como verificar:** `collie lot list`, `collie lot board`.

### Cartões de acesso e de aprovação

- **Nome na UI:** cartões com "Negar", "Liberar este caminho", "Liberar a pasta", "para o lote"; "Conectar" /
  "Recusar" (pedido de guia); "Permitir nesta sessão" (comando de app); "Responder no lugar do servidor?" (rede);
  "LIBERADOS PARA ESTE TERMINAL", "Revogar".
- **Para que serve:** o dono aprova o que um agente pede fora do sandbox; um agente nunca aprova.
- **Arquivos:** `Sources/CollieApp/AccessViews.swift`, `Sources/CollieApp/Notifier.swift`.
- **Como verificar:** `collie access request <caminho> --write --reason "…"` faz o cartão aparecer; `collie access list`.

### Preferências

- **Nome na UI:** "Preferências" (⌘,). Páginas: "Aparência", "Terminal e fontes", "Atualizações" (grupo "Interface");
  "Desenho e sandbox", "Memória", "Plug-ins" (grupo "Agentes"); "Celular", "Android" (grupo "Dispositivos").
- **Para que serve:** aparência, fontes, atualização, sandbox, curador da memória, plug-ins, iPhone pareado, Android.
  Na estrutura Completa a aba "Preferências" as mostra no lugar do canvas, que continua vivo por baixo: ⌘,, o comando
  "Preferências…", a engrenagem do trilho e "Abrir Preferências" abrem a aba (Esc ou a aba "Canvas" voltam, na mesma
  página ao reabrir); na Compacta abrem a janela de Ajustes.
  "Aparência" tem a galeria de temas: cartões Escuro, Claro e Sistema, os temas do usuário (arquivos JSON em
  `~/Library/Application Support/Collie/themes/`) e os quebrados (com o motivo; não selecionam). "Novo a partir de…"
  copia um tema válido ("<nome> (cópia)") e o seleciona; "Importar…" aceita só `.json` válido; "Mostrar no Finder"
  abre a pasta; apagar (menu de contexto, com confirmação) manda o arquivo para o Lixo e, se era o selecionado,
  volta para Escuro. Arquivo do selecionado que muda no disco é reaplicado; que some ou quebra volta para Escuro.
  Na partida o tema salvo (`custom:<id>`) é aplicado antes da primeira janela; ausente ou quebrado aplica Escuro e
  mantém a preferência.
  Abaixo da galeria, com um tema do usuário selecionado e válido, aparece o editor: nome editável, "estende
  Escuro/Claro", nome do arquivo e o seletor **Lista | JSON** (duas vistas do mesmo arquivo), com a prévia à direita
  (embaixo se couber menos de 720 pt). Lista: os 18 papéis em Fundos, Texto, Destaques e Outros, cada um com seletor
  de cor, hex (com ou sem `#`; inválido volta ao anterior), "alterado" com voltar ao herdado ou "herdado" e a leitura
  de contraste ("5,8"; "3,7 baixo" em cor de atenção). JSON: texto sem correção automática; inválido mostra "não
  aplicado: …" e nada muda. O arquivo é gravado 300 ms depois da última mudança válida (e ao sair da página ou fechar
  a janela); erro de gravação mostra uma linha e mantém o texto. Arquivo alterado por fora recarrega o editor, se não
  houver edição pendente; com pendência a edição vence. A prévia usa só a paleta em edição.
- **Arquivos:** `Sources/CollieApp/PreferencesView.swift`, `Sources/CollieApp/PreferencePage.swift`,
  `Sources/CollieApp/UpdatePreferences.swift`, `Sources/CollieApp/CuratorPreferences.swift`,
  `Sources/CollieApp/CursorMemoryPreferences.swift`, `Sources/CollieApp/PluginsPreferences.swift`,
  `Sources/CollieApp/CelularPreferences.swift`, `Sources/CollieApp/AndroidPreferences.swift`,
  `Sources/CollieApp/DesignEnginePreferences.swift`, `Sources/CollieApp/ThemeGallery.swift`,
  `Sources/CollieApp/ThemeLibrary.swift`, `Sources/CollieApp/ThemeEditorView.swift`,
  `Sources/CollieApp/ThemePreview.swift`.
- **Como verificar:** `swift test --disable-sandbox --filter 'ThemeEditorTests|ThemeEditorModelTests'` (coordenador
  com relógio injetado) e, à mão no app: trocar três cores na Lista e vê-las no JSON; editar o JSON e ver a Lista
  mudar; deixar o JSON inválido (o app não muda); salvar o arquivo num editor externo (o editor recarrega); com um
  terminal rodando um comando, nada é recriado; conferir "baixo" numa leitura com pouco contraste.

### Atualização e serviço

- **Nome na UI:** "Procurar agora", "Baixar o dmg", "Voltar e reabrir"; alerta "Reiniciar serviço" / "Depois";
  consentimento inicial "Continuar" / "Sair".
- **Para que serve:** instalar versão nova do app e manter o serviço (`collied`) na mesma versão.
- **Arquivos:** `Sources/CollieApp/UpdateInstallSheet.swift`, `Sources/CollieApp/UpdateModel.swift`,
  `Sources/CollieApp/CollieApp.swift`.
- **Como verificar:** à mão; `scripts/ci/test-update-manifest.sh` e `scripts/ci/test-update-pin.sh` cobrem o manifesto.

## CLI (`collie <grupo>`)

- **Nome na UI:** `collie <grupo> <comando>`; a lista inteira sai de `collie --help`.
- **Para que serve:** o que os agentes (e o dono, no terminal) pedem ao Collie.
- **Arquivos:** `Sources/collie/CLI.swift`, `Sources/collie/MCPServer.swift`,
  `Sources/CollieDaemonKit/CommandRouter.swift`; texto em `docs/referencia.md`.
- **Como verificar:** `collie <grupo> --help` e o próprio comando com `--json`.
- **API tipada (cr-1):** a ferramenta MCP `collie_api` (sempre listada) dá os comandos como TypeScript
  (`collie.work.taskAdd(args): Promise<any>`): sem argumento o índice por namespace, `namespace` a declaração, `search`
  a busca. Gerador puro `DtsGenerator` em `Sources/CollieRunKit/`; teste `CollieRunDtsTests` e `MCPTests/mcpCollieApi`.
- **Script de leitura (cr-2):** a ferramenta MCP `collie_run` (só com `COLLIE_TOKEN`) roda JavaScript contra
  `collie.<namespace>.<fn>(args)` da lista fechada `ReadOnlyAPI`, num `JSContext` novo dentro do filho oculto
  `collie __sandbox` (`Sandbox` em `Sources/CollieRunKit/`); cada chamada volta ao pai e vai por `Client.call` depois de
  `MCPSchema.refusal`. Limites: 20 s, 50 chamadas, 64 KB, memória do filho. Teste `CollieRunSandboxTests`.

| Grupo | Para que serve | Superfície ligada |
| --- | --- | --- |
| `list`, `check`, `ask`, `wait`, `reply`, `model` | ver, ler e falar com os agentes ligados por guia | Nó de terminal |
| `summon`, `dismiss`, `leash`, `unleash` | criar e ligar agentes | Canvas |
| `notify`, `open` | avisar o dono; abrir URL ou app | Notificações |
| `paddock` | criar, listar, dar status, land e excluir cercados | Barra do cercado |
| `panel`, `events` | abrir, mover, fechar e listar painéis; eventos dos plug-ins | Nó de painel e docas |
| `browser` | dirigir um painel Browser | Browser |
| `device`, `android` | aparelhos, emuladores e o SDK Android | Dispositivo, Preferências → "Android" |
| `network` | fluxos e regras do interceptador | Rede |
| `design`, `font` | arquivos de design, design systems e fontes | Design, Design Systems |
| `diagram` | desenhar no painel Diagrama | Diagrama |
| `artifact`, `preview`, `comment` | páginas guardadas, Prévias e comentários | Artifacts, Prévia |
| `memory` | memória do projeto: salvar, buscar, revisar, curador | Memória |
| `work` | registro de trabalho e o laço (`work run`) | Trabalho |
| `lot` | lotes e o quadro de recados | Lotes |
| `herd` | rebanhos | Rebanhos |
| `access` | pedir e listar liberações do sandbox | Cartões de acesso |
| `plugin`, `app` | plug-ins externos e apps do cercado | Plug-ins externos e apps |
| `admin` | comandos do app e do dono (não dos agentes) | Preferências |
