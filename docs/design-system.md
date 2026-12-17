# Collie design system

The app's own design system lives in the `CollieTheme` module (`Sources/CollieTheme`). Views use its tokens and
components; they do not draw their own controls, pick colours or set font sizes. Issue #14 holds the plan; this page is
the contract and must match the code.

The gallery shows every component in every state, light and dark: Preferences › Appearance › Theme › **Components…**
(`Sources/CollieApp/ComponentGallery.swift`). A change to a component is reviewed there.

## Tokens (`Tokens.swift`)

`Sources/CollieTheme` is the one source of truth. `CollieTokens` (`TokenExport.swift`) exports it, deterministically, to
two versioned files:

- `docs/design-system/tokens.json`: every variable with its `Light` and `Dark` values, the text styles (family, size,
  weight, tracking) and the icon map. For people and agents to read.
- `docs/design-system/tokens.batch.json`: the same variables as figcraft steps (`variable.createCollection` +
  `variable.create`, the format of the agents' design systems), for `collie design batch --file`.

`TokenExportTests` fails when a token changes and the files were not regenerated. The test never writes to the
repository: on a mismatch it writes the fresh file to the temporary directory and its message gives the `cp` to run;
then commit the file.

Variable names: `color/<role>`, `tier/<tier>`, `space/<step>`, `radius/<name>`, `stroke/<name>`, `opacity/<name>`,
`type/<style>` (size), `control/<density>` (height), `elevation/<level>/blur|y|opacity`. Colours come from the built-in
dark and light themes (`Palette.dark`/`.light`), not from a theme the user picked.

| Token | What | Values |
|---|---|---|
| `CollieRole` | colour roles | `background`, `surface`, `sunken`, `raised`, `text`, `textSecondary`, `muted`, `accent`, `onAccent`, `border`, `borderSoft`, `scrim` |
| `CollieTier` | risk and state tiers (chips, banners, cards, the Allow cards of #13) | `neutral` (muted), `info` (secondary), `attention`, `danger`, `accent` (the accent colour: "on", "running", "selected", "Shepherd"); each has `color`, `tint`, `symbol`, `spoken` (`accent`: `sparkle`, "destaque"/"highlight") |
| `CollieTextStyle` | type scale, applied with `.collieText(_:)` | `overline` (mono 11, tracked), `micro` (mono 10), `caption` (mono 11), `label` (mono 11 medium), `mono` (mono 12), `footnote` (UI 11), `small` (UI 12), `body` (UI 13), `bodyStrong` (UI 13 medium), `itemTitle` (UI 14 semibold), `title` (UI 16 semibold), `heading` (UI 18 semibold). `sheetTitle` is a name for `heading`, not a separate size |
| `CollieSpace` | spacing | `xxs` 2, `xs` 4, `s` 6, `m` 8, `ml` 10, `l` 12, `xl` 16, `xxl` 20 |
| `CollieRadius` | corner radius | `chip` 6, `row` 8, `control` 9, `field` 10, `card` 12, `panel` 14 |
| `CollieStroke` | border widths | `hairline` 1, `focus` 2 |
| `CollieOpacity` | opacities | `tint` 0.12, `disabled` 0.45, `pressed` 0.8, `outline` 0.5 |
| `CollieDensity` | the one `controlSize` policy, `.collieDensity(_:)` | `regular` (sheets, panels: control 32, label 13), `compact` (dense lists, inline rows, tables: control 26, label 12); icon glyph 12 in both. `CollieButtonStyle` reads the `controlSize` it is given, so `.collieDensity(.compact)` (or an old `.controlSize(.small)`) makes it compact |

### Scale decisions (issue #14, slice 0)

- **Sheet title**: one style, `.collieText(.sheetTitle)` (= `heading`, UI 18 semibold, the same as `PanelHeader`). It
  replaces the nine sheet titles from 14 to 22 pt. Titles of a row, a card or a list item (the old `collieUI(13|14|15,
  .semibold)`) use `itemTitle`.
- **Frequent sizes**: `collieUI(12)` → `small`, `collieUI(11)` → `footnote`, `collieMono(11)` → `caption`,
  `collieMono(12)` → `mono`, `collieMono(10)` → `micro`, `collieUI(13)` → `body`, `collieMono(11, .medium)` → `label`.
  `collieMono(11.5)` and `collieUI(10.5)` fold into the nearest (`caption`, `footnote`).
- **Radius**: 8 is added as `row` (list rows, highlights inside a card, previews clipped inside a card: 33 sites).
  10 already is `field`. 7 folds into `row`, 5 into `chip`.
- **Spacing**: 10 is added as `ml` (60 sites; folding it into 8 or 12 would move every layout that uses it).
- **Icon size**: one, 12 pt medium, inside a 32 (regular) or 26 (compact) square. The `+` drawn at 10, 11 and 12 pt
  becomes `CollieIconButton(.new)`.
| `CollieElevation` | shadow, `.collieElevation(_:)` | `flat`, `raised`, `floating` (cards that float over the canvas, sheets) |

The roles map onto the active theme (`ActivePalette`): themes are not changed by the design system, and a theme file
does not know about roles.

## Components

| Component | Use |
|---|---|
| `CollieButton(title, icon:, kind:)` | a button with an icon and a label, on `CollieButtonStyle` (`primary`, `secondary`, `quiet`, `attention`) |
| `CollieButtonStyle(kind)` | a label-only button |
| `CollieIconButton(icon, help:)` / `CollieIconButton(symbol:, label:, help:)` | icon-only. The initialiser fails (`nil`) on an empty label, tooltip or symbol, and on an icon that keeps its text (`allow`, `deny`, `delete`) |
| `CollieChip(text, tier:, help:, symbol:)` | state, not prose. Tooltip defaults to the text; VoiceOver reads the text and the tier |
| `CollieBanner(tier, title, message:) { actions }` | a message the owner must see: info, attention, danger |
| `CollieCard(tier:, elevation:) { content }` | a surface with a border; `tier` colours the border |
| `CollieSection(title, trailing:) { content }` | an overline heading (a header for VoiceOver) with optional trailing chips or buttons |
| `CollieKeyValueRow(key, value, tier:)` | one fact: key muted, value mono |
| `CollieEmptyState(symbol:, title, message:) { action }` | the list is empty: what is missing, where it comes from, and the action that fills it when the view has no other place for it. Shortcuts: `CollieEmptyState(noun: .herd)` (title from `noun.none`), `CollieEmptyState(symbol:, noun:, message:, action: "New herd", icon: .new) { … }` (the action as a primary `CollieButton`) |
| `CollieNoun(pt:…, en:…)` | plural and empty: `count(1)` "1 factory", `count(2)` "2 factories", `count(0)` "No factories yet"; `number(0)` "0 factories" beside other counts |
| `CollieRowButtonStyle(selected:, padded:)` / `.collieRowButton(selected:)` | a list row that is a button (sidebar, ⌘K, herds, artifacts): full width, `row` radius, hover on `raised`, selection on an accent tint (and `isSelected` for VoiceOver), focus ring in `accent`. `padded: false` when the row already pads itself |
| `.collieCard(tier:, elevation:)` | the `CollieCard` surface on a view that keeps its own padding |
| `CollieCopy.subtitle(_:under:)` | the subtitle to show, or `nil` when it is empty or repeats the title (what `PanelHeader` and `PanelFooter` now do) |

Older pieces stay and are used as they are: `CollieField`/`.collieField()`, `ChoiceCard`. The ones below now draw with
the kit (see the bridge).

### Bridge: what was X is now Y

| Old | Now draws as | Call sites | Change on screen |
|---|---|---|---|
| `CollieTag(text, tone:)` | `CollieChip(text, tier: tone.tier)` with no default tooltip (a `.help` added by the caller still works) | 32, unchanged | tinted fill for every tone but `neutral`, padding 6/2 instead of 7/3, VoiceOver reads the tier |
| `CollieTag.Tone.neutral` | `CollieTier.neutral` | | |
| `CollieTag.Tone.secondary` | `CollieTier.info` (same colour, `secondary`) | | |
| `CollieTag.Tone.attention` | `CollieTier.attention` | | |
| `CollieTag.Tone.danger` | `CollieTier.danger` | | |
| `CollieTag.Tone.accent` | `CollieTier.accent` (new) | | |
| `.collieCard()` / `.collieCard(highlight:)` | `CollieCardStyle`, the same surface as `CollieCard` (radius `card` 12, `surface`, hairline `border`) without its padding | 21, unchanged | radius 14 → 12 |
| `PanelHeader(title, subtitle:)` | title in `sheetTitle`, subtitle in `mono`, subtitle hidden when it repeats the title | 14, unchanged | none, unless the subtitle repeated the title |
| `PanelFooter(leading, trailing:)` | trailing hidden when it repeats the leading text | 7, unchanged | same |
| `CollieButtonStyle` under `.controlSize(.small)` | compact density (26 high, label 12) | | buttons in dense rows get shorter |
| `NoticeCard` (`Sources/CollieApp/UpdateInstallSheet.swift`) | not bridged: it lives outside `CollieTheme`; slice 5 replaces it with `CollieBanner` | 1 | |

New code uses the right-hand side directly; slice L adds `CollieTag(` to the lint ratchet.

### Which component, when

| You need | Use | Not |
|---|---|---|
| a state word next to a name (running, off, built-in, 3 errors) | `CollieChip(text, tier:)` | `CollieTag` in new code, a coloured `Text` |
| a sentence the owner must read (error, warning, "no connection") | `CollieBanner(tier, title, message:)` | red or amber `Text` |
| a grouped surface | `CollieCard { }`; `.collieCard(tier:)` when the view pads itself | `background(RoundedRectangle(cornerRadius: N))` |
| the top of a panel or sheet | `PanelHeader(title, subtitle:) { trailing }` | a `Text` in `collieUI(14…22, .semibold)` |
| a title inside a sheet without a header | `.collieText(.sheetTitle)` | a literal size |
| a heading inside a view | `CollieSection(title) { }` | an uppercased `Text` |
| a row of a list that acts on click | `Button { } label: { … }.collieRowButton(selected:)` | `.buttonStyle(.plain)` plus a hand-made hover |
| a toolbar or repeated action | `CollieIconButton(.icon, help:)` | `Image(systemName:)` + `.font(.system(size:))` + `.plain` |
| the primary action of a view | `CollieButton(title, icon:, kind: .primary)` | `.borderedProminent`, a glyph in the label ("＋ Novo") |
| a form action | `Button(title).buttonStyle(CollieButtonStyle(.secondary))` | the system bezel |
| a dense row of controls | `.collieDensity(.compact)` | `.controlSize(.small)` |
| a fact (key: value) | `CollieKeyValueRow(key, value)` | `Text(verbatim: "Key: \(v)")` |
| an empty list | `CollieEmptyState(noun:)` | a sentence that explains the UI |
| a count | `CollieNoun.<noun>.count(n)` / `.number(n)` | `n == 1 ? … : …`, "arquivo(s)" |

### Nouns (`CollieNoun`)

In `CollieTheme`: `agent`, `paddock` (cercado), `bay` (baia), `herd` (rebanho, fixes "1 rebanhos"), `terminal`,
`panel`, `file`, `page`, `loop` (laço), `task`, `memory`, `request` (pedido), `comment`; `CollieNoun.shared` lists them.
`factory`, `step`, `lane`, `error`, `warning` already live in `ColliePlugins/FabSheetCopy.swift` and stay there (the
same names in `CollieTheme` would be ambiguous). A new noun goes next to these, not into a view.

## Icons (`Icons.swift`, `CollieIcon`)

SF Symbols only, chosen once here. A view never writes the symbol name of an action.

| Action | `CollieIcon` | Symbol |
|---|---|---|
| New / add | `new` | `plus` |
| Close / dismiss | `close` | `xmark` |
| Edit | `edit` | `pencil` |
| Delete / remove | `delete` | `trash` |
| Turn on / run | `turnOn` | `play.fill` |
| Stop | `stop` | `stop.fill` |
| Pause | `pause` | `pause.fill` |
| Resume | `resume` | `play.fill` |
| Retry / refresh | `retry` | `arrow.clockwise` |
| Allow / approve | `allow` | `checkmark` |
| Deny | `deny` | `xmark` |
| Search | `search` | `magnifyingglass` |
| Copy | `copy` | `doc.on.doc` |
| Open externally | `openExternally` | `arrow.up.right.square` |
| Settings | `settings` | `gearshape` |
| Undo / redo | `undo` / `redo` | `arrow.uturn.backward` / `arrow.uturn.forward` |
| Duplicate | `duplicate` | `plus.square.on.square` |
| Move up / down | `moveUp` / `moveDown` | `arrow.up` / `arrow.down` |
| Minimize (a floating panel) | `minus` | `minus` |
| Clear (a field, a filter) | `clear` | `xmark.circle.fill` |
| Details / info | `info` | `info.circle` |
| More actions (a menu) | `more` | `ellipsis.circle` |
| Full screen / leave it | `fullscreen` / `exitFullscreen` | `arrow.up.left.and.arrow.down.right` / `arrow.down.right.and.arrow.up.left` |
| Minimap | `map` | `map` |
| Zoom in / out (canvas) | `zoomIn` / `zoomOut` | `plus.magnifyingglass` / `minus.magnifyingglass` |

All of these go icon-only. Only `allow`, `deny` and `delete` keep their text (`keepsText`). "Refresh", "Reload" and "Check
again" use `retry` with their own `label:`; "New folder", "New lane" use `new` with their own `label:`.

Tier symbols (`CollieTier.symbol`): `info.circle`, `exclamationmark.triangle`, `exclamationmark.octagon`, `sparkle`
(accent).

## When a button is icon-only, icon + label, or label-only

1. **Icon-only** (`CollieIconButton`): repeated or toolbar actions (close, edit, pause, stop, resume, retry, copy).
   Always with a tooltip and a VoiceOver label; the initialiser refuses otherwise.
2. **Icon + label** (`CollieButton` with an icon): the one primary action of a view, and the action that fills an
   empty state.
3. **Label, with the icon next to it when there is one**: permission and irreversible actions (Allow, Deny, Delete,
   Land/Deliver). They never go icon-only.
4. **Label-only** (`CollieButtonStyle`): form actions (Create, Cancel, Save) and anything without an icon in the table.

## Copy rules

- A line that restates the title or a heading is removed. An explanation goes to a tooltip (`.help`).
- A fact appears once per screen, at the level that needs it: a count in the list, the detail in the header; not both.
- When every item of a group shares a value, it is said once for the group, not on each item.
- Chips carry state (`no limit`, `running`), not sentences; the sentence is shown only where the owner decides
  (the Allow card), and red warnings stay where the owner needs them.
- Plural and empty states come from `CollieNoun`, never from a view's own `"\(n) factories"`.
- Every string goes through `tr(pt, en)`; text that comes from outside (flow names, sources, items, errors) goes through
  `FabText.shown` / `AccessCopy.shown` before it is shown.
- Remove repetition, not information.

## Rules for view code

- No colour literals and no `.font(.system…)` in views: use `CollieRole`, `CollieTier` and `CollieTextStyle`.
- No `.buttonStyle(.plain)` on an actionable control outside `CollieTheme`, except the allowed list below.
- No ad hoc `controlSize`: `.collieDensity(.compact)` where a view is dense, nothing elsewhere.

### Allowed exceptions

- `ChoiceCard` (`CollieTheme`): a whole card as a button, keeps the system focus ring.
- Rows that expand or select in place (for example a run item that opens its log in `FabRunView`): the row is the
  control, `.plain` keeps it flat.
- Graph and canvas nodes (`FabGraphView`, canvas panels): drawn shapes with their own hit areas and accessibility
  actions.
- Link-style buttons inside a broken theme card in the theme gallery (`.link`).
- `Color.clear` and opacity applied to a token.
- Canvas nodes in AppKit (`TerminalNodeView`, `PanelNodeView` title bars, `CanvasViewport` selection and zoom): the
  `NSView` parts keep their own drawing; only the SwiftUI hosted inside them moves to the kit.
- The Device frame (`DeviceBezel.swift`, the `CALayer`/`CGColor` of the phone in `DevicePanel.swift`): it is art of the
  device, not UI.
- The feature tour art (`FeatureArt` in `FeatureTourView.swift`: `ArtRect`, `ArtDisc`, `ArtInk`): illustration with its
  own measures; its controls (close, next) use the kit.
- The theme gallery and the theme editor (`ThemeGallery`, `ThemeEditorView`, `ThemePreview`): they show colours of other
  palettes, so `Color(nsColor: palette…)` is legitimate there.
- Native menus, context menus, `.alert` and `confirmationDialog`: system controls with text.

The list shrinks as screens move onto the components (issue #14, slices 1 to 16). Enforcement in
`scripts/ci/lint.sh` comes in slice L, as a ratchet.

## Proposal for the owner: one name per Allow action

Not applied; slice 1 (`AccessViews.swift`, #13) applies it once the owner agrees. Today the same action has five names
(Liberar, Liberar este caminho, Permitir, Aprovar, Conectar) and the refusal two (Negar, Recusar).

| Action | Name (pt / en) | Icon | Replaces |
|---|---|---|---|
| grant what was asked (path, network, app, guide, fab run) | **Permitir** / **Allow** | `allow` (`checkmark`), with text | Liberar, Liberar este caminho, Aprovar, Conectar |
| refuse it | **Negar** / **Deny** | `deny` (`xmark`), with text | Recusar |

What is granted (the path, the host, the app) goes in the card's `CollieKeyValueRow`s, not in the button's label; the
scope (this time, this lot) is a separate control, not a third button name.

## For agents

An agent that draws or changes a screen of Collie itself (a SwiftUI view in `Sources/CollieApp` or `ColliePlugins`, a
plug-in panel, an artifact that mocks a Collie screen) follows this page, not the workspace's web design system
(`collie-web` is for web pages).

In SwiftUI:

1. Build from the components first: `CollieButton`, `CollieIconButton`, `CollieChip`, `CollieBanner`, `CollieCard`,
   `CollieSection`, `CollieKeyValueRow`, `CollieEmptyState`, `PanelHeader`/`PanelFooter`, `.collieField()`,
   `.collieRowButton()` for list rows.
2. When a component does not fit, use tokens only: `CollieRole.*` and `CollieTier.*.color` for colour,
   `.collieText(.body)` (and the other `CollieTextStyle`s) for type, `CollieSpace`/`CollieRadius`/`CollieStroke` for
   layout, `.collieDensity(.compact)` for dense views. No hex, no `Color(red:…)`, no `.font(.system…)`.
3. Icons only from `CollieIcon` (table above). Icon-only for repeated and toolbar actions, with `help:` (the initialiser
   refuses an empty one); icon + label for the one primary action of a view; Allow, Deny, Delete and Land keep their
   text. A new action gets a row in `CollieIcon` and in the table, not a symbol name in a view.
4. Text: `tr(pt, en)` for every string; counts and empty states with `CollieNoun`; outside text through
   `FabText.shown`/`AccessCopy.shown`; each fact once per screen; state in chips, sentences only where the owner decides.
5. Check it in the gallery (Components…), light and dark, and add the new state there when a component gains one.

In the Design panel (figcraft), once the owner has imported `collie-app` (below) and made it the system of the paddock:

- `collie design system tokens` lists the variables (`color/surface`, `tier/danger`, `space/m`, …).
- Bind instead of typing values: `collie design system bind --variable color/surface --field fill --ids <id>`;
  switch the preview with `collie design system mode --mode Dark --collection CollieApp`.
- `docs/design-system/tokens.json` carries the text styles and the icon map, which the figcraft library does not hold.

### Importing `collie-app` (the owner)

The agents' design systems have no "import a JSON" button; a new system starts from the starter file or a copy. These
steps put Collie's tokens into a new system without touching the active one:

1. **Open panel… → Design Systems**. Type the **Reason** (for example "Collie native UI tokens"), open
   **New design system…**, Name `collie-app`, From `(vazio)`, **Create**. This makes the design file `collie-app` with
   the starter `Tokens` collection, the `Heading` style and the `Button` component, published as v1.
2. Open the design file `collie-app` in a Design panel and connect a terminal to it (for example
   `collie panel open design --file collie-app --connect <terminal>` from a Shepherd, or leash it in the app).
3. In that terminal, at the root of this repository (`--file` must be inside the current directory):
   `collie design batch --file docs/design-system/tokens.batch.json --label "collie-app tokens"`.
   It adds the `CollieApp` collection (`Light`, `Dark`) with every variable, in one undo step.
4. Back in **Design Systems**: select `collie-app`, type the **Reason**, **Publish version**.
5. Do not press **Use in this scope** with **Workspace** selected: `collie-web` stays the workspace system for web
   pages. For a paddock that works on Collie's own UI, pick it under **Scope** and press **Use in this scope**
   (**Undo switch** goes back).

After a token change, the batch cannot be run again on the same file (it would create a second `CollieApp`
collection): delete the `CollieApp` collection in the file first, or create a new system from the batch.
