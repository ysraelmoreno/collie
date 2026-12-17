# Auditoria do design system: todas as superfícies (#14)

Auditoria só de leitura do app inteiro para a issue #14. A fábrica de software foi a tela de referência; este documento
cobre o resto. Base: `b39f7572` (branch `collie/field/ds-audit`, que já inclui `CollieTheme/Kit.swift`, `Tokens.swift`,
`Icons.swift`, `Copy.swift` e `docs/design-system.md`). Nenhum código foi alterado.

Leitura rápida: o kit existe e está bom, mas **fora da fábrica e da galeria ninguém usa**. Os números abaixo medem o
tamanho da migração; as seções finais dizem a ordem, as fatias e o que a lint deve cobrar.

## Método

Todas as contagens são de `grep`, não estimativas. Ocorrências contadas com `-o | wc -l` (uma linha pode ter duas);
o tamanho da baseline da lint (seção "Lint") usa `-c` (linhas por arquivo), que é o que `scripts/ci/lint.sh` conta.

Script usado para a tabela por arquivo (rodado sobre `Sources/CollieApp`, `Sources/ColliePlugins`,
`Sources/CollieTerminal` e `Sources/CollieTheme`):

```bash
g(){ rtk proxy grep -oE -- "$1" "$2" | wc -l; }
# por arquivo, na ordem das colunas:
'Button\('                                   # Btn
'Button\((tr\(|")'                           # BtnTxt: botão só com texto
'\.buttonStyle\((\.plain|PlainButtonStyle\(\))\)'
'\.borderedProminent'   '\.buttonStyle\(\.link\)'
'Image\(systemName:'    '\.font\(\.system\('    '\.controlSize\('
'Color\((red|white|hue|nsColor):|Color\.(red|orange|green|yellow|blue|purple|pink|gray|black|white|mint|teal|cyan|indigo|brown)\b|[(:, ]\.(red|orange|green|yellow|blue|purple|pink|gray|mint|teal|cyan|indigo|brown)\b'
'\.help\('              '\.accessibilityLabel\('  '\btr\('
'CollieButton\(' 'CollieIconButton\(' 'CollieChip\(' 'CollieBanner\(' 'CollieCard[ ({]' 'CollieEmptyState\(' 'CollieSection\(' 'CollieNoun\('
'\.padding\([^)]*[0-9]'  '(cornerRadius|radius): *[0-9]'  'spacing: *[0-9]'
```

Comandos avulsos (todos com `A=Sources/CollieApp P=Sources/ColliePlugins`):

```bash
rtk proxy grep -rhoE '\.padding\([^)]*[0-9][^)]*\)' $A $P | sort | uniq -c | sort -rn | head      # padding literal
rtk proxy grep -rhoE '(cornerRadius|radius): *[0-9.]+' $A $P | sort | uniq -c | sort -rn | head  # raio literal
rtk proxy grep -rhoE 'spacing: *[0-9.]+' $A $P | sort | uniq -c | sort -rn | head                # spacing literal
rtk proxy grep -rhoE '\.(collieUI|collieMono)\([0-9.]+' $A $P | sort | uniq -c | sort -rn        # tamanho de fonte literal
rtk proxy grep -rhoE '\.collieText\(' $A $P | wc -l                                              # estilo de texto do DS
rtk proxy grep -rhoE '\.collieUI\((1[4-9]|2[0-9]), \.(semibold|bold)\)' $A $P | sort | uniq -c   # títulos
rtk proxy grep -rhoE '\.buttonStyle\([A-Za-z.]+' $A $P | sort | uniq -c                          # estilos de botão
rtk proxy grep -rhoE 'CollieButtonStyle\(\.[a-z]+' $A $P | sort | uniq -c
rtk proxy grep -rhoE '\.controlSize\(\.[a-z]+\)' $A $P | sort | uniq -c
rtk proxy grep -rhoE 'systemName: *"[^"]+"|systemImage: *"[^"]+"' $A $P | sort | uniq -c        # símbolos SF em uso
rtk proxy grep -rcE 'CollieTag\(' $A $P ; rtk proxy grep -rhoE 'collieCard\(|PanelHeader\(' $A $P | sort | uniq -c
rtk proxy grep -rhoE 'foregroundStyle\(Color\.collie(Danger|Attention)\)' $A $P | wc -l           # texto vermelho solto
rtk proxy grep -rnE '== 1 \?' $A $P | wc -l                                                      # plural à mão
rtk proxy grep -rnE '"[^"]*[a-z]\((s|es)\)[^"]*"' $A $P                                           # "arquivo(s)"
rtk proxy grep -rlE 'Collie(IconButton|Button|Chip|Banner|Card|EmptyState|Section|KeyValueRow|Noun)\b[ ({(]' $A $P
```

Botões sem estilo nenhum (bezel padrão do macOS): `awk` que marca cada `Button(` sem `buttonStyle` nas 8 linhas
seguintes e fora de `Menu`/`contextMenu`/`.alert`/`confirmationDialog`/`CommandGroup` nas 12 anteriores. Heurística:
o número (63) é bom para ordem de grandeza, não para baseline.

Limites: `Button(` também conta botões de menu e de diálogo (onde texto é o certo); `tr(` conta chamadas, não strings
únicas; a regex de cor não pega `Color(nsColor: palette…)`, que é legítimo na galeria de temas.

## Totais

| Módulo | Linhas | `Button(` | só texto | `.plain` | `.borderedProminent` | `.link` | `Image(systemName:` | `.font(.system(` | `.controlSize(` | cor literal | `.help(` | `.accessibilityLabel(` | `tr(` | componentes do kit |
|---|---|---|---|---|---|---|---|---|---|---|---|---|---|---|
| CollieApp | 17 827 | 298 | 217 | 45 | 5 | 3 | 51 | 34 | 38 | 8 | 82 | 82 | 1 645 | 68 (só fábrica + galeria) |
| ColliePlugins | 12 565 | 105 | 77 | 9 | 0 | 2 | 18 | 5 | 8 | 3 | 24 | 40 | 757 | 5 (`CollieNoun` em `FabSheetCopy`) |
| CollieTerminal | 442 | 0 | 0 | 0 | 0 | 0 | 0 | 0 | 0 | 0 | 0 | 0 | 0 | sem UI (PTY, scrollback, ANSI) |
| CollieTheme | 1 412 | 3 | 0 | 1 | 0 | 0 | 5 | 0 | 0 | 21 (paleta: legítimo) | 2 | 4 | 57 | é o kit |

Outros números do app (CollieApp + ColliePlugins):

- Estilos de botão: `CollieButtonStyle` 197 (`.secondary` 80, `.quiet` 64, `.primary` 47, `.attention` 3), `.plain` 54,
  `.link` 5, `.borderedProminent` 5, e cerca de 63 botões sem estilo (bezel do sistema) fora de menus e diálogos.
- `controlSize`: `.small` 41, `.large` 3, `.mini` 2. `collieDensity(` 0.
- Fonte: 729 chamadas `.collieUI(N…)`/`.collieMono(N…)` com tamanho literal contra **10** `.collieText(`; 24
  combinações família/tamanho diferentes (inclui `collieMono(11.5`). Títulos de folha em 9 variações:
  `collieUI(14, .semibold)` 27, `(15, .semibold)` 11, `(20, .semibold)` 7, `(16, .semibold)` 4, `(22, .semibold)` 3,
  `(15, .bold)` 2, `(21|18|17, .semibold)` 1 cada. O kit tem `title` 16 e `heading` 18.
- Padding literal, 5 formas mais comuns: `.padding(12)` 26, `.padding(.horizontal, 12)` 20, `.padding(.horizontal, 8)` 19,
  `.padding(10)` 16, `.padding(16)`/`.padding(14)` 13 cada.
- Raio literal: `cornerRadius: 10` 37, `8` 33, `12` 20, `6` 9, `7` 7 (e `5` 6). `8`, `7` e `5` estão fora da escala
  `CollieRadius` (6/9/10/12/14): 46 sites.
- Spacing literal: `8` 106, `6` 92, `10` 60, `0` 58, `4` 38. `10` (60 sites) está fora da escala `CollieSpace`.
- Componentes antigos ainda em uso, paralelos aos novos: `CollieTag` 32 (10 arquivos) contra `CollieChip` 11;
  `.collieCard()` 21 contra `CollieCard` 4; `PanelHeader` 14 contra `CollieSection` 12; `NoticeCard`
  (`UpdateInstallSheet.swift:160`) contra `CollieBanner`.
- Texto em vermelho/âmbar solto (`foregroundStyle(Color.collieDanger|collieAttention)`): 118, candidatos a `CollieBanner`
  ou `CollieChip`.
- Plural à mão: 35 linhas com `== 1 ?`, 14 strings visíveis com `(s)`/`(ões)`/`(ns)`; `CollieNoun` em 1 arquivo fora da
  galeria.
- Ícones Unicode no lugar de SF Symbols: 27 strings de um glifo (`◐ ›_ ↻ ∿ ✎ ⟳ ◈ ⚙ ▯ ▮ ✕ ✓ ▲ ↓`) e 9 rótulos com glifo
  colado (`"＋ Novo agente"`, `"+ Terminal"`, `"+ Adicionar ação…"`).

Os números do issue (CollieApp em `27549616`) batem com os de hoje: `Button(` 267 → 298, só texto 205 → 217, `.plain` 45 → 45,
`Image(systemName:` 50 → 51, `.font(.system` 34 → 34, `controlSize .small` 33 → 41 no app + plug-ins.

## Inventário por superfície

Colunas: **Btn/txt** = `Button(` / só texto; **pl** = `.plain`; **sys** = `.borderedProminent` + `.link`; **SF** =
`Image(systemName:`; **fs** = `.font(.system(`; **cs** = `.controlSize(`; **cor** = cor literal; **fnt** = tamanho de fonte
literal; **h/a11y** = `.help(` / `.accessibilityLabel(`; **tr**; **kit** = componentes novos; **ant** = `CollieTag` +
`.collieCard()` + `PanelHeader`; **verm** = texto vermelho/âmbar solto; **pl#** = plural à mão (`== 1 ?`).

| # | Superfície | Arquivos (linhas) | Btn/txt | pl | sys | SF | fs | cs | cor | fnt | h/a11y | tr | kit | ant | verm | pl# |
|---|---|---|---|---|---|---|---|---|---|---|---|---|---|---|---|---|
| A | Janela principal: barra do canvas, abas de contexto, dock, barra da baia, cercados, Quadro/lotes | `Shell.swift` (CanvasBar 107–145, ContextTabBar 146–204, LotsSection/Quadro 245–369), `ContextTabs.swift`, `DockView.swift`, `BayBar.swift`, `BayActions.swift` (NewBaySheet 96, BayMenu 248), `PaddockBar.swift`, `TodosBoards.swift`, `CanvasViewport.swift` (FullscreenBar 894–941), `BayPalette.swift` (2 548) | 38/24 | 9 | 0 | 14 | 7 | 9 | 0 | 43 | 21/12 | 165 | 0 | 0 | 5 | 5 |
| B | Barra lateral e barra de status | `Sidebar.swift`, `SidebarFooter.swift`, `UsagePopover.swift`, `AgentTree.swift`, `SidebarModel.swift` (941) | 9/8 | 12 | 0 | 12 | 11 | 3 | 0 | 37 | 14/16 | 60 | 0 | 1 | 4 | 0 |
| C | Paleta de comandos ⌘K e Ask | `CommandPalette.swift`, `AskView.swift`, `AskModel.swift` (352) | 1/1 | 1 | 0 | 0 | 0 | 1 | 3 | 13 | 0/0 | 25 | 0 | 0 | 0 | 0 |
| D | Preferências (10 páginas) | `PreferencesView.swift` (casca, Aparência, Diagnóstico 509), `PreferencePage.swift`, `ThemeGallery/ThemeEditorView/ThemePreview/ThemeLibrary`, `UpdatePreferences`, `DesignEnginePreferences`, `LandRulePreferences`, `AutoPinPreferences`, `CuratorPreferences`, `CursorMemoryPreferences`, `PluginsPreferences`, `CelularPreferences`, `AndroidPreferences` + modelos (4 030) | 70/54 | 3 | 6 | 1 | 0 | 5 | 5 | 171 | 5/13 | 431 | 0 | 2 | 41 | 6 |
| E | Cartões de Allow e pedidos (sandbox, guia, app, rede, fab-run) | `AccessViews.swift` (AccessStrip 166, AccessRequestRow 242, LeashRequestRow 280, AppRequestRow 311, AccessCard 396, LotGrantsList 469, AppCardView 514) (617) | 21/20 | 1 | 0 | 1 | 0 | 9 | 0 | 56 | 16/2 | 70 | 0 | 0 | 4 | 0 |
| F | Cartões de agente (UI generativa) | `AgentCardView.swift`, `AgentCardFloat.swift` (1 143) | 6/0 | 3 | 0 | 6 | 5 | 3 | 0 | 31 | 4/23 | 62 | 0 | 0 | 4 | 0 |
| G | Nós do canvas: barra de título de terminal e de painel | `TerminalNodeView.swift` (NodeTitleBar 559), `PanelNodeView.swift` (PanelTitleBar 163, PanelMenu 202), `NodeBatch`, `NodeActions`, `LeashLayer`, `HerdMapView`, `TerminalDrop` (1 460) | 20/10 | 2 | 0 | 5 | 0 | 1 | 0 | 7 | 7/4 | 86 | 0 | 0 | 2 | 2 |
| H | Folhas avulsas: terminal, regras do projeto, abrir painel, atualização, importar do Claude | `TerminalSheet`, `ProjectRulesSheet`, `OpenPanelSheet`, `UpdateInstallSheet`, `UpdateModel`, `ClaudeImportSheet` (ColliePlugins) (1 258) | 23/20 | 0 | 0 | 0 | 4 | 4 | 0 | 47 | 1/2 | 137 | 0 | 0 | 12 | 8 |
| I | Rebanhos (herd) | `HerdsSheet.swift`, `HerdEditorView.swift` (812) | 25/21 | 1 | 0 | 0 | 0 | 0 | 0 | 41 | 1/0 | 102 | 0 | 13 | 9 | 0 |
| J | Laços (work/loop) | `LoopsSheet.swift`, `LoopFloat.swift`, `LoopSection.swift` (840) | 6/6 | 5 | 0 | 4 | 4 | 2 | 0 | 33 | 3/6 | 93 | 0 | 0 | 2 | 1 |
| K | Onboarding, primeiro uso, tour | `OnboardingSheet`, `OnboardingModel`, `FirstRun`, `FeatureTourView`, `FeatureTour` (1 274) | 12/10 | 5 | 2 | 6 | 3 | 2 | 0 | 37 | 4/5 | 115 | 0 | 0 | 2 | 0 |
| L | Fábrica (referência, já no kit) e galeria | `FabSheet`, `FabRunView`, `FabGraphView`, `FabEditorView`, `FabWizardView`, `ComponentGallery`, `FabSheetCopy` (1 757) | 55/34 | 3 | 0 | 2 | 0 | 0 | 0 | 59 | 7/1 | 266 | 73 | 11 | 6 | 0 |
| M | Menus e alertas nativos | `CollieApp.swift` (CommandGroup 124–142, alerta 731), `Notifier`, `SparkleUpdater` (904) | 16/12 | 0 | 0 | 0 | 0 | 0 | 0 | 3 | 0/0 | 44 | 0 | 0 | 1 | 0 |
| N | Painel Artefatos | `ArtifactsPanel.swift` (ArtifactsView 410) (723) | 36/28 | 2 | 0 | 9 | 4 | 1 | 0 | 15 | 6/8 | 86 | 0 | 3 | 5 | 3 |
| O | Painel Trabalho | `WorkPanel.swift` (WorkView 395) (656) | 13/10 | 1 | 2 | 4 | 0 | 3 | 0 | 32 | 7/7 | 74 | 0 | 8 | 3 | 2 |
| P | Painel Memória | `MemoryPanel.swift`, `MemoryObservability.swift` (937) | 8/6 | 1 | 0 | 0 | 0 | 0 | 0 | 36 | 1/1 | 152 | 0 | 11 | 5 | 2 |
| Q | Painel Rede | `NetworkPanelView.swift`, `NetworkPanel.swift` (1 201) | 16/12 | 2 | 0 | 3 | 0 | 2 | 0 | 37 | 4/20 | 138 | 0 | 10 | 5 | 2 |
| R | Painel Prévia e comentários | `PreviewPanel.swift` (PreviewHeader 537), `PreviewComments.swift` (922) | 12/10 | 1 | 0 | 1 | 0 | 1 | 0 | 15 | 3/0 | 56 | 0 | 1 | 5 | 0 |
| S | Painéis Design e Design Systems | `DesignPanel.swift` (DesignHeader 425), `DesignSystemsPanel.swift` (692) | 9/8 | 1 | 0 | 0 | 0 | 0 | 0 | 15 | 0/0 | 35 | 0 | 6 | 3 | 1 |
| T | Painéis web: Browser, Diagrama, plug-in web | `BrowserPanel.swift`, `DiagramPanel.swift`, `WebPluginPanel.swift`, `PluginPanelView.swift` (1 630) | 2/0 | 0 | 0 | 0 | 0 | 0 | 0 | 0 | 0/0 | 54 | 0 | 1 | 0 | 0 |
| U | Painel Device (simulador/emulador) | `DevicePanel.swift`, `DeviceBezel.swift` (934) | 5/0 | 1 | 0 | 1 | 1 | 0 | 3 (+11 `CGColor` da moldura) | 1 | 2/2 | 18 | 0 | 0 | 0 | 0 |
| V | CollieTerminal | `PTYProcess`, `ScrollbackBuffer`, `PromptInjector`, `ANSI` (442) | sem UI; o terminal visível é o nó G (SwiftTerm em AppKit) | | | | | | | | | | | | | |

### Notas por superfície

**A. Janela principal.** `CanvasBar` desenha os botões de zoom à mão (`Shell.swift:135–141`: `Image(systemName:)` +
`.font(.system(size: 11))` + `.plain` + `.help` + `.accessibilityLabel`), exatamente o que `CollieIconButton` faz; ao
lado, "Ajustar" é texto (`Shell.swift:124`) e o minimapa é `Toggle` com `.plain` (`:126`). O Quadro do lote tem
`Atualizar` com `CollieButtonStyle(.quiet)` e `Fechar` sem estilo nenhum, um ao lado do outro (`Shell.swift:312–313`).
O `+` das abas (`Shell.swift:165`) tem tamanho 11; o da barra lateral tem 10, 11 e 12 (ver B).
Texto: `Shell.swift:329` "Nenhum recado ainda. Os agentes do lote postam com collie lot post."; `TodosBoards.swift:76`
"Nenhum agente nesta baia. “＋ Novo agente” coloca o agente aqui quando esta baia está selecionada." (estado vazio que
explica a UI em vez de oferecer a ação).
Plural repetido: `agents(n)` em `ContextTabs.swift:70` e de novo em `BayBar.swift:71`.

**B. Barra lateral e status.** Maior concentração de `.plain` (12) e `.font(.system` (11) do app. O mesmo `+` em três
tamanhos: `Sidebar.swift:75` (11), `:177` (10), `:363` (12). O botão principal é um `Text("＋ Novo agente")` com glifo
(`Sidebar.swift:97`). Estado vazio explicativo: `Sidebar.swift:185` "Nenhuma baia. Uma baia é para outro contexto de
trabalho (uma feature, um bug)." `SidebarFooter` (status: desconectado, "precisa de você", uso, preferências) desenha
cada linha com `Image` + `.font(.system(size: 12))` (`SidebarFooter.swift:80,108,130`).

**C. Paleta ⌘K.** Linhas só com texto, sem ícone, sem grupo, sem atalho (`CommandPalette.swift:64–72`, `.plain` +
fundo `cornerRadius: 8` à mão). Duas entradas quase iguais lado a lado: "Fábrica…" e "Fábrica de software…"
(`CommandPalette.swift:93–94`). No menu, ⌘K "Comandos…" e ⌘P "Pedir ao Collie…" abrem a mesma paleta
(`CollieApp.swift:133,135`). `AskView` usa `Color.red`/`Color.orange` (`AskView.swift:35,92,94`): as únicas cores de
sistema puras do app fora do Device.

**D. Preferências.** A maior superfície (4 030 linhas, 431 `tr(`, 171 tamanhos de fonte literais, 41 linhas em
vermelho). Ícones da barra lateral são glifos Unicode (`PreferencePage.swift:40–49`: `◐ ›_ ↻ ∿ ✎ ⟳ ◈ ⚙ ▯ ▮`), contra a
regra "SF Symbols only". Toda página tem o subtítulo "Preferências" sob o título (`PreferencesView.swift:128`) e um
`Fechar` sem estilo, `.small` (`:130`). `PluginsPreferences` usa `.borderedProminent` 4 vezes (`:172,247,252,255`):
azul do sistema, não o acento do Collie; `UpdatePreferences.swift:86` e `ThemeGallery.swift:286` usam `.link`.
Texto que se explica: `PluginsPreferences.swift:307` "Sem rede, sem acesso ao projeto: a página vê só os argumentos
de cada comando."; `AutoPinPreferences.swift:68` "Sem regra auto no collie-work.json: toda baia pede você.";
`AndroidPreferences.swift:30` "Sem conexão com o daemon. O que aparece abaixo pode estar desatualizado." (este é um
`CollieBanner(.attention)` pronto).

**E. Allow e pedidos (#13).** Zero componentes do kit; 9 `controlSize`. A mesma ação tem cinco nomes: "Liberar"
(`AccessViews.swift:264`), "Liberar este caminho" (`:417`), "Permitir" e "Aprovar" (`:600`), "Conectar" (`:295`); e a
recusa tem dois: "Negar" e "Recusar" (`:294`). O cartão de sandbox mostra a nota do lote no tooltip e de novo como
texto (`:428–429`) e ainda uma linha de "o terminal retoma" (`:430`). `AppCardView` monta a tabela chave/valor à mão
(`:536`, `ForEach(zip(...))`), que é `CollieKeyValueRow`. Botões de permissão mantêm texto (regra 3), mas devem ganhar
o ícone ao lado (`allow`/`deny`).

**F. Cartões de agente.** Bem cobertos de acessibilidade (23 labels), mas o fechar é `xmark` com `.font(.system(size:
10, weight: .bold))` (`AgentCardView.swift:192`) enquanto o do tour é 11 `.medium` (`FeatureTourView.swift:48`).
Os botões vêm do JSON do agente (`AgentCardButtonsNode`, 618): mapear o estilo pedido para `CollieButtonStyle.Kind`.

**G. Nós do canvas.** Título de terminal e de painel em AppKit (`NSTextField` em `TerminalNodeView.swift:226`,
`PanelNodeView.swift:121`) com SwiftUI hospedado (`TitleHost`, 498). "Reiniciar" com `.controlSize(.mini)`
(`NodeTitleBar`, ~`TerminalNodeView.swift:581`). Os menus de contexto (`:620–625`) ficam com texto.

**H. Folhas avulsas.** Títulos em 14, 15, 16, 17 e 20 pt conforme a folha (`TerminalSheet.swift:82` 20,
`BayActions.swift:112` 15, `CelularPreferences.swift:219` 16, `ClaudeImportSheet.swift:112` 17, `ThemeGallery.swift:304`
14). Texto: `ProjectRulesSheet.swift:23` "Valem para todo terminal do cercado …, somadas às regras de cada um. Ficam nos
dados do Collie, fora do git."; `ClaudeImportSheet.swift:113` "Um terminal Claude já logado lê os artifacts com a
ferramenta dele; o Collie guarda as páginas sem precisar de rede."; `TerminalSheet.swift:237` "O cercado tem \(n)
linha(s) de regras."

**I. Rebanhos.** 13 componentes antigos (`CollieTag`, `PanelHeader`). Subtítulo que repete o título:
`HerdsSheet.swift:72` "times prontos: terminais, painéis, guias e cercado"; `HerdEditorView.swift:25` "formulário e
arquivo mexem no mesmo rebanho". Rodapé `"\(n) rebanhos"` sem singular (`HerdsSheet.swift:76`: "1 rebanhos" / "1
herds"). Rótulos com glifo: `"+ Terminal"`, `"+ Painel"` (`HerdEditorView.swift:72,75`).

**J. Laços.** `LoopFloat` (o flutuante) tem minimizar à mão (`LoopFloat.swift:181`, `minus` 10 bold, `.plain`) e
"Adiar tarefa / Parar / Histórico" em texto `.small` (`:205–212`): "Parar" é `CollieIcon.stop`.

**K. Onboarding e tour.** `FirstRun.swift:28` é o único `.borderedProminent` + `.controlSize(.large)` do app, ao lado
de um `.link` (`:30`): a primeira tela que o dono vê não usa o kit. `OnboardingSheet.swift:382` "\(n) pronto(s)". O tour
tem arte própria (`FeatureArt`, 158–480) com literais legítimos de ilustração.

**L. Fábrica.** Já no kit (73 usos). Sobram 59 tamanhos de fonte literais e 11 componentes antigos (`PanelHeader`,
`PanelFooter`), e `FabWizardView.swift:53` com subtítulo "assistente em 4 telas".

**M. Menus.** Nativos, com texto: fora de escopo, exceto o par ⌘K/⌘P (C).

**N–S. Painéis de plug-in.** Padrão repetido: contagem no subtítulo do cabeçalho **e** dica de CLI no rodapé
(`ArtifactsPanel.swift:427` "\(n) páginas" + `:468` "collie artifact add <página.html> · solte …";
`WorkPanel.swift:403` "\(n) ativos" + `:424` "collie work status"). Atualizar como texto ou como ícone conforme o painel:
ícone `arrow.clockwise` em `WorkPanel.swift:406` e `NetworkPanelView.swift:80`, texto "Atualizar" em
`OpenPanelSheet.swift:107` e "Recarregar" em `PreviewPanel.swift:560`. Strings fora do `tr`: rodapé só em português
`MemoryPanel.swift:356` ("ativas · para revisar") e só em inglês `DesignSystemsPanel.swift:227` ("design systems").
Plural `(s)`: `MemoryPanel.swift:366–367` "Apagar \(n) arquivo(s)", `:418`, `:581`; `MemoryObservability.swift:86,89,196`.
Rede é o painel mais acessível (20 labels); Artefatos o mais cheio de botões (36, 16 em menus).

**T. Painéis web.** Quase nada em SwiftUI: o conteúdo é `WKWebView`; o cabeçalho do Diagrama é um `PanelHeader` dentro
de `NSHostingView` (`DiagramPanel.swift:325`). Migra junto com `PanelHeader`.

**U. Device.** Moldura desenhada em `CALayer` com `CGColor(srgbRed:)` (`DeviceBezel.swift:89–95,154`,
`DevicePanel.swift:541,595`): é arte do aparelho, exceção permanente. `Color(nsColor: .systemGreen)` no estado "ao vivo"
(`DevicePanel.swift:714,727`) deve virar um papel (`CollieTier`/sucesso). "Reconectar" é `NSButton` (`:500`).

### Botões que viram ícone (tabela do issue)

Só botões de vista (menus, menus de contexto e diálogos mantêm texto).

| Arquivo:linha | Hoje | Vira |
|---|---|---|
| `Shell.swift:312` | "Atualizar" (Quadro) | `CollieIconButton(.retry)` |
| `Shell.swift:313` | "Fechar" (Quadro, sem estilo) | `CollieIconButton(.close)` |
| `Shell.swift:135–141` | zoom −/+ à mão | `CollieIconButton(symbol: "minus"/"plus")` |
| `Shell.swift:165`, `Sidebar.swift:75,177,363` | `+` à mão, 3 tamanhos | `CollieIconButton(.new)` |
| `PreferencesView.swift:130` | "Fechar" | `CollieIconButton(.close)` |
| `OpenPanelSheet.swift:107` | "Atualizar" | `CollieIconButton(.retry)` |
| `PreviewPanel.swift:560` | "Recarregar" | `CollieIconButton(.retry)` |
| `ArtifactsPanel.swift:439` | "Atualizar" | `CollieIconButton(.retry)` |
| `ArtifactsPanel.swift:438` | "Nova pasta" | `CollieIconButton(.new)` (ou ícone + rótulo se for a ação principal) |
| `NetworkPanelView.swift:364` | "Copiar corpo" | `CollieIconButton(.copy)` |
| `AskView.swift:96` | "Copiar tarefa" | `CollieIconButton(.copy)` |
| `LandRulePreferences.swift:86` | "Copiar regra" | `CollieIconButton(.copy)` |
| `LoopFloat.swift:207` | "Parar" | `CollieIconButton(.stop)` |
| `LoopFloat.swift:181` | minimizar à mão | `CollieIconButton(symbol: "minus")` |
| `WorkPanel.swift:462` | "Parar laço" | `CollieIconButton(.stop)` |
| `HerdEditorView.swift:195`, `PluginsPreferences.swift:196` | "Verificar de novo", "Tentar de novo" | `CollieIconButton(.retry)` |
| `FabEditorView.swift:66`, `FabWizardView.swift:241` | "Nova raia", "Adicionar etapa" | `CollieButton(icon: .new)` |
| `AgentCardView.swift:192`, `FeatureTourView.swift:48`, `PreviewComments.swift:251` | `xmark` à mão | `CollieIconButton(.close)` |
| `FabSheet.swift:44` (já no kit), `Sidebar.swift:97`, `FirstRun.swift:27` | "Nova fábrica", "＋ Novo agente" | `CollieButton(icon: .new, kind: .primary)`, sem glifo no texto |

### Botões que mantêm texto

Permissão e irreversível, com o ícone ao lado: `AccessViews.swift:261,263,264,294,295,325,334,414,417,420,591,597,600`
(Liberar/Permitir/Aprovar/Conectar/Negar/Recusar); `WorkPanel.swift:584` (Negar); `Shell.swift:270,278` (Apagar lote);
`PaddockBar.swift:219` (Apagar cercado); `ThemeGallery.swift:255` (Apagar tema); `MemoryPanel.swift:366` (Apagar
arquivos); `ArtifactsPanel.swift:479,504` (Remover); `FabEditorView.swift:163,178` (Remover raia/passo);
`BayBar.swift:151`/`BayActions.swift:256` (Entregar/Descartar, com "Confirmar descarte"); `FabRunView.swift:95` (Ligar:
ícone + rótulo, é a ação principal). Ações de formulário (Cancelar, Salvar, Criar) ficam só com rótulo.

### Componentes repetidos à mão

| Padrão | Sites | Vira |
|---|---|---|
| `CollieTag(…, tone:)` | 32 em 10 arquivos (Rede 10, Rebanhos 6, Trabalho 5, Memória 4) | `CollieChip(tier:)`; `CollieTier` não tem `accent` nem `secondary`: decidir o mapeamento (`secondary` → `info`, `accent` → novo tier ou chip neutro) |
| `.collieCard()` | 21 | `CollieCard` |
| `PanelHeader` / `PanelFooter` | 14 / 7 | ficam como casca de painel; subtítulo só quando não repete o título |
| `NoticeCard` (`UpdateInstallSheet.swift:160`) e texto vermelho solto | 1 + 118 | `CollieBanner(.danger/.attention)` |
| `Capsule()` / `in: .capsule` | 26 em 15 arquivos | `CollieChip` quando é estado |
| fundo `in: .rect(cornerRadius: N)` | 33 (Sidebar 5, Onboarding 4) | `CollieCard` ou token de raio |
| "Chave: \(valor)" com `Text(verbatim:)` | 16 | `CollieKeyValueRow` |
| estado vazio "Nenhum…/Nada…/Sem …" | 71 strings | `CollieEmptyState` nas listas (não nas frases de condição) |
| plural `== 1 ?` e `(s)` | 35 + 14 | `CollieNoun` |
| botão de ícone à mão (`Image` + `.font(.system)` + `.plain`) | 39 `.font(.system(`; todos são tamanho de ícone | `CollieIconButton` |

## 1. Fatias de trabalho, por custo/benefício

Impacto = quanto o dono vê (frequência × destaque). Custo = sites medidos a mexer (pl + sys + fs + cs + cor + ant + verm +
pl# + botões que viram ícone) e linhas dos arquivos. Risco = chance de regressão (testes de vista existentes, AppKit,
lógica misturada na vista). **Arquivos não se repetem entre fatias**, então cada uma pode ir para um terminal diferente.
A fatia 0 vai primeiro porque as outras usam o que ela acrescenta; a fatia L (lint) pode ir a qualquer momento depois
dela.

| Ordem | Fatia | Arquivos (exclusivos) | Impacto | Sites DS | Linhas | Risco | Por quê nesta posição |
|---|---|---|---|---|---|---|---|
| 0 | Kit: ponte e lacunas | `Sources/CollieTheme/{Kit,Tokens,Icons,Components,Copy}.swift`, `Sources/CollieApp/ComponentGallery.swift`, `docs/design-system.md` | baixo direto, alto indireto | — | ~650 | baixo | `CollieTag` passa a desenhar com `CollieChip` (32 sites mudam sem tocar neles); tier/estilo para `accent`; `CollieTextStyle` para título de folha (um só, no lugar de 14–22); ícones que faltam (`minus`, `clear`, `info`, `more`, `fullscreen`, `map`); `CollieRadius`/`CollieSpace` para 8 e 10 ou a decisão de dobrá-los |
| 1 | Allow e pedidos (#13) | `AccessViews.swift` | **muito alto**: aparece toda vez que um agente esbarra | ~45 | 617 | médio (testes de `AccessCopy`, fluxo de grant) | maior ganho por linha; um nome por ação; `CollieCard`+`CollieBanner`+`CollieKeyValueRow` |
| 2 | Barra lateral e status | `Sidebar.swift`, `SidebarFooter.swift`, `UsagePopover.swift` | **muito alto**: sempre na tela | ~35 | 718 | baixo | 12 `.plain` + 11 `.font(.system)`; `+` em 3 tamanhos; "＋ Novo agente" |
| 3 | Barra do canvas, abas, Quadro, baia, cercados | `Shell.swift`, `ContextTabs.swift`, `DockView.swift`, `BayBar.swift`, `BayActions.swift`, `PaddockBar.swift`, `TodosBoards.swift`, `BayPalette.swift` | alto | ~45 | 1 607 | médio (Entregar/Descartar, diálogos de cercado) | ícones de toolbar; Quadro; plural repetido |
| 4 | Paleta ⌘K | `CommandPalette.swift`, `AskView.swift` | alto (uso diário), pouco código | ~10 | 229 | baixo | ícones + grupos (Ações / Ir para), sem "Fábrica…" duplicada; `Color.red/orange` |
| 5 | Folhas avulsas | `TerminalSheet.swift`, `ProjectRulesSheet.swift`, `OpenPanelSheet.swift`, `UpdateInstallSheet.swift`, `Sources/ColliePlugins/ClaudeImportSheet.swift` | médio | ~40 | 1 059 | baixo | um título de folha; textos explicativos para tooltip; `NoticeCard` → Banner |
| 6 | Rebanhos | `HerdsSheet.swift`, `HerdEditorView.swift` | médio | ~35 | 812 | baixo | 13 componentes antigos, "1 rebanhos", "+ Terminal" |
| 7 | Laços | `LoopsSheet.swift`, `LoopFloat.swift`, `LoopSection.swift` | médio | ~20 | 840 | baixo | flutuante com ícones; `.plain` 5 |
| 8a | Preferências: casca + Aparência + temas | `PreferencesView.swift`, `PreferencePage.swift`, `ThemeGallery.swift`, `ThemeEditorView.swift`, `ThemePreview.swift`, `ThemeLibrary.swift` | médio | ~35 | 1 788 | médio (galeria mostra outras paletas: cores legítimas) | glifos → SF Symbols; subtítulo "Preferências"; Fechar |
| 8b | Preferências: páginas | `PluginsPreferences`, `AndroidPreferences`, `CelularPreferences`, `UpdatePreferences`, `DesignEnginePreferences`, `LandRulePreferences`, `AutoPinPreferences`, `CuratorPreferences`, `CursorMemoryPreferences` (+ modelos só se o texto mudar) | médio-baixo (visto raramente) | ~70 | 2 242 | baixo | `.borderedProminent` ×4; 41 linhas vermelhas → Banner. Pode ser dividida em duas (Agentes / Dispositivos) |
| 9 | Painel Rede | `NetworkPanelView.swift` | médio | ~25 | 517 | baixo | 10 `CollieTag` |
| 10 | Painel Trabalho | `WorkPanel.swift` | médio | ~20 | 656 | baixo | `.link` ×2, contagem duplicada |
| 11 | Painel Memória | `MemoryPanel.swift`, `MemoryObservability.swift` | médio | ~25 | 937 | baixo | rodapé sem `tr`, 6 `(s)` |
| 12 | Painel Artefatos | `ArtifactsPanel.swift` | médio | ~25 | 723 | médio (16 botões em menus, seleção em lote) | barra com 4 botões de texto |
| 13 | Prévia, Design, Design Systems | `PreviewPanel.swift`, `PreviewComments.swift`, `DesignPanel.swift`, `DesignSystemsPanel.swift` | baixo-médio | ~20 | 1 614 | baixo | rodapé sem `tr`; Recarregar |
| 14 | Onboarding e tour | `OnboardingSheet.swift`, `FirstRun.swift`, `FeatureTourView.swift` | baixo (uma vez por instalação), mas é a primeira impressão | ~25 | 930 | baixo; arte do tour fica | `.borderedProminent .large` no primeiro uso |
| 15 | Cartões de agente | `AgentCardView.swift`, `AgentCardFloat.swift` | médio | ~15 | 1 143 | **alto** (UI vinda de JSON do agente) | ver "difíceis" |
| 16 | Nós do canvas e Device | `TerminalNodeView.swift`, `PanelNodeView.swift`, `CanvasViewport.swift` (só FullscreenBar), `DevicePanel.swift` | médio | ~10 | 2 402 | **alto** (AppKit) | por último, com a lint já em modo falha nas outras |
| L | Lint de DS | `scripts/ci/lint.sh`, `scripts/ci/lint-baseline.txt`, `scripts/ci/test-lint.sh` | nenhum visível; trava regressão | — | ~40 | baixo | depois da 0; baseline só desce |

Fora das fatias: menus nativos (`CollieApp.swift`), `CollieTerminal` (sem UI), painéis web (T: só o `PanelHeader`, que muda
na fatia 0), fábrica (L, já migrada; os 59 literais de fonte entram quando a fatia 0 der o estilo de texto).

Conflitos a observar: a fatia 0 muda a aparência de `CollieTag` em seis painéis de uma vez (é o objetivo, mas o
revisor deve olhar Rede, Rebanhos, Trabalho e Memória depois dela). `docs/design-system.md` só é editado na fatia 0;
as outras anotam no PR o que sai da lista de exceções e a fatia L atualiza só a baseline.

## 2. Os 10 achados mais gritantes

1. **O kit não chegou ao app.** Fora da fábrica e da galeria, 0 usos de `CollieButton`, `CollieIconButton`,
   `CollieChip`, `CollieBanner`, `CollieCard`, `CollieEmptyState`, `CollieSection`; `CollieNoun` em 1 arquivo. São 20
   das 21 famílias de superfície.
2. **Dois kits em paralelo.** `CollieTag` (32 usos, 5 tons) contra `CollieChip` (11, 4 tiers sem `accent`);
   `.collieCard()` 21 contra `CollieCard` 4; `NoticeCard` contra `CollieBanner`. Sem uma ponte, cada tela migra duas vezes.
3. **Tipografia é literal.** 729 tamanhos de fonte escritos à mão contra 10 `.collieText(`; 24 combinações de
   família/tamanho; títulos de folha em 9 variações (14 a 22 pt) onde o kit tem duas.
4. **Botão de ícone feito à mão, em tamanhos diferentes.** O mesmo `+` em 10, 11 e 12 pt (`Sidebar.swift:75,177,363`,
   `Shell.swift:165`); o mesmo `xmark` em 10 bold e 11 medium (`AgentCardView.swift:192`, `FeatureTourView.swift:48`).
   Os 39 `.font(.system(` do app são todos isso.
5. **Allow: uma ação, cinco nomes.** Liberar / Liberar este caminho / Permitir / Aprovar / Conectar, e Negar / Recusar
   (`AccessViews.swift:264,417,600,295,294`); nota do lote no tooltip e repetida como texto (`:428–429`).
6. **Três sistemas de botão na mesma tela.** `CollieButtonStyle`, bezel do sistema (~63 botões sem estilo) e
   `.borderedProminent` azul (`PluginsPreferences.swift:172,247,252,255`; `FirstRun.swift:28`, `.large`). No Quadro,
   `Atualizar` quiet ao lado de `Fechar` sem estilo (`Shell.swift:312–313`).
7. **Ícones Unicode em vez de SF Symbols.** A barra lateral das Preferências inteira (`PreferencePage.swift:40–49`) e o
   botão mais usado do app, "＋ Novo agente" (`Sidebar.swift:97`, `FirstRun.swift:27`).
8. **Plural quebrado ou à mão.** "1 rebanhos" (`HerdsSheet.swift:76`), "Apagar 1 arquivo(s)" num diálogo destrutivo
   (`MemoryPanel.swift:366`), 35 ternários `== 1 ?`, `agents(n)` reescrito em `ContextTabs.swift:70` e `BayBar.swift:71`.
9. **Texto que repete o título ou explica a UI.** Subtítulo "Preferências" em toda página de Preferências
   (`PreferencesView.swift:128`); "times prontos: terminais, painéis, guias e cercado" (`HerdsSheet.swift:72`);
   "assistente em 4 telas" (`FabWizardView.swift:53`); contagem no cabeçalho **e** comando de CLI no rodapé dos painéis
   (`ArtifactsPanel.swift:427,468`, `WorkPanel.swift:403,424`).
10. **Strings fora do `tr` e paleta confusa.** Rodapé só em português (`MemoryPanel.swift:356`) e só em inglês
    (`DesignSystemsPanel.swift:227`); na paleta, "Fábrica…" e "Fábrica de software…" lado a lado
    (`CommandPalette.swift:93–94`) e dois atalhos para a mesma paleta (`CollieApp.swift:133,135`).

## 3. O que a lint deveria cobrar

Lugar: `scripts/ci/lint.sh`, não `check-architecture.sh`. A lint já é uma catraca por arquivo (`NAMES`/`REGEX`/`DIRS`,
`grep -rcE`, baseline em `lint-baseline.txt` que só desce, `--no-raise` contra a base): basta acrescentar regras. O
`check-architecture.sh` só olha imports e fecho de dependência entre módulos. Uma mudança pequena é necessária: `count()`
varre `Sources` inteiro e as regras de DS precisam excluir `Sources/CollieTheme` (é onde o kit usa `.plain`, cor e
símbolo de propósito).

Tamanho da baseline inicial (linhas com o padrão, fora de `CollieTheme`, comando
`rtk proxy grep -rcE --include='*.swift' -- '<regex>' Sources | grep -v '^Sources/CollieTheme/'`):

| Regra | Regex | Baseline (arquivos / linhas) | Modo |
|---|---|---|---|
| `ds-plain` | `\.buttonStyle\((\.plain\|PlainButtonStyle\(\))` | 28 / 54 | catraca já; exceções permanentes (`FabGraphView`, linhas de lista que expandem, nós do canvas) ficam na baseline com nota |
| `ds-system-button` | `\.buttonStyle\(\.(borderedProminent\|bordered\|link\|borderless)\)` | 5 / 10 | catraca; zera nas fatias 8b e 14 |
| `ds-font-system` | `\.font\(\.system\(` | 14 / 39 | catraca; zera quando os ícones à mão virarem `CollieIconButton` |
| `ds-color` | `Color\((red\|white\|gray\|hue\|srgbRed\|nsColor): *[0-9.]\|Color\.(red\|orange\|green\|yellow\|blue\|purple\|pink\|gray\|black\|white)\b\|NSColor\.system(Red\|Green\|Orange\|Yellow\|Blue)\|nsColor: \.system` | 4 / 16 | catraca; `DeviceBezel.swift` fica como exceção (arte do aparelho) |
| `ds-control-size` | `\.controlSize\(\.(mini\|small\|large)\)` | 27 / 46 | catraca; o certo é `.collieDensity(.compact)` |
| `ds-symbol-literal` | `Image\(systemName: *"(plus\|xmark\|pencil\|trash\|play\.fill\|stop\.fill\|pause\.fill\|arrow\.clockwise\|checkmark\|magnifyingglass\|doc\.on\.doc\|arrow\.up\.right\.square\|gearshape\|arrow\.uturn\.(backward\|forward)\|plus\.square\.on\.square)"` | 9 / 12 | catraca: ação com ícone passa por `CollieIcon` |
| `ds-old-tag` | `CollieTag\(` | 10 / 32 | catraca depois da fatia 0 (a ponte deixa a troca mecânica) |
| `ds-glyph-label` | `"(＋\|\+\|✕) [A-ZÀ-Úa-z]` | 6 / 9 | catraca |
| `ds-font-literal` | `\.collie(UI\|Mono)\([0-9]` | 58 / 715 | **só aviso** até a fatia 0 criar o estilo de título; depois catraca |

O que não dá para cobrar por grep, e vira teste:

- Plural com `(s)`: a regex `"[^"]*[a-z]\((s|es)\)[^"]*"` acerta 14 strings mas também pega código entre aspas
  (`http(s)`); melhor um teste que percorre os `CollieNoun` e um item na revisão.
- Todo `CollieIconButton` com label e tooltip: o inicializador falível já garante; falta o teste listado no issue.
- `tr(` com os dois idiomas: um teste de fonte que acusa `PanelFooter("` / `Text("` com letra e sem `tr(` pegaria os dois
  rodapés achados (`MemoryPanel.swift:356`, `DesignSystemsPanel.swift:227`); é ruidoso para nomes técnicos ("Host",
  "Terminal"), então vai como aviso.
- Entradas únicas na paleta: teste sobre `PaletteEntry.allCases` (títulos distintos).

## 4. Telas mais difíceis de migrar

| Tela | Por quê |
|---|---|
| Nós do canvas (`TerminalNodeView.swift`, `PanelNodeView.swift`) | Título é `NSTextField` em AppKit (`TerminalNodeView.swift:226`, `PanelNodeView.swift:121`) com SwiftUI dentro de `TitleHost`; arrastar, guia (`LeashHandle`) e foco do terminal (SwiftTerm) dependem do layout. O terminal em si não tem o que migrar: `CollieTerminal` não tem UI e as cores do SwiftTerm já vêm da paleta. |
| `CanvasViewport.swift` (941 linhas) | `NSView` com seleção em retângulo (`MarqueeView`, 822), hit-test e zoom próprios; só `FullscreenBar` (894–941) é chrome SwiftUI. |
| Device (`DevicePanel.swift`, `DeviceBezel.swift`) | Moldura em `CALayer`/`CGColor` (arte, exceção permanente), `NSButton` "Reconectar", tela do simulador/emulador por XPC. |
| Cartões de agente (`AgentCardView.swift`) | A UI vem do JSON do agente (botões, formulário, tabela, gráfico): mudar o visual muda o contrato que os agentes esperam; precisa de mapeamento de `style` → `Kind` e de testes de nó. |
| Painéis web (Browser, Diagrama, Design, Prévia, plug-in web) | O conteúdo é `WKWebView`; só a casca é SwiftUI (ou `NSHostingView`, `DiagramPanel.swift:325`). O ganho está na casca, o resto é HTML com tokens próprios (issue separada para web). |
| Preferências | Não é difícil, é largo: 19 arquivos, 4 030 linhas, controles de sistema (`Picker`, `Toggle`, `TextField .roundedBorder`) que o kit não cobre; a galeria e o editor de temas mostram cores de outras paletas (literal legítimo). |
| Tour (`FeatureTourView.swift`) | Ilustrações desenhadas com formas e medidas próprias (`ArtRect`, `ArtDisc`, `ArtInk`); só os controles (fechar, avançar) migram. |
| Allow (`AccessViews.swift`) | Fácil no código, sensível no produto: textos com `trTxt` interpolando `Text` em negrito/mono, ações com efeito real (grant, deny, lote). Uma mudança de rótulo exige revisão do dono (#13). |
