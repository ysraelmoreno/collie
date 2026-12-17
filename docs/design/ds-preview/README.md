# Design system preview (#14)

This is a static mock-up of the whole Collie app after the design-system update in issue #14, shown before and after. It is plain HTML/CSS with no network and no framework, and it is not app code.

Open `index.html` in a browser or in Collie's Preview. The top bar has these toggles:
- the screen;
- before / after / side by side;
- light / dark;
- pt / en.

The same choices work as a query string, which is how the PNGs were taken:

```
index.html?screen=<id>&state=before|after|both&theme=light|dark&lang=pt|en
```

Screen ids, in order: `main`, `palette`, `allow`, `prefs`, `plugins`, `network-work`, `memory-artifacts`, `new`, `herds`, `loops`, `onboarding`, `cards`, `factory`, `gallery`.

Sources:
- **Colours** are the hex values from `Palette.swift`.
- **Measures** come from `Tokens.swift` / `Kit.swift`:
  - radius: chip 6, row 8, control 9, field 10, card 12, panel 14;
  - space: 2…20;
  - density: regular 32 / compact 26;
  - tier tint: 12%, with a 50% outline.
- **Fonts** are the bundled Space Grotesk and DM Mono (`fonts/`).
- **Icons** are inline `<symbol>` SVGs, drawn as thin-stroke stand-ins for the SF Symbols named in `CollieIcon`.
- **Structure and labels** come from the real views in `Sources/CollieApp` and `Sources/ColliePlugins`.
- **The "before" problems** are the ones measured in `docs/design/ds-audit.md`, cited with file:line in each legend.

All data is made up:
- paddocks `alpha` / `beta` / `gamma`;
- terminals `api` / `web` / `docs`;
- herd `revisao`;
- flow `feature`;
- host `api.ex.com`.

The pink numbered dots are annotations, not UI. Each screen has a legend: "O que a auditoria mediu" in before and "Ganhos" in after. A purple **PROPOSTA** badge marks a change in product text or behaviour that the owner has not approved yet.

## Captures (1440×900, pt)

Every screen has four files: `<id>-before-light.png`, `<id>-before-dark.png`, `<id>-after-light.png` and `<id>-after-dark.png` (56 in all).

| # | Id | Screen | What it shows |
|---|---|---|---|
| 1 | `main` | Main window | <ul><li>Sidebar with paddocks, bay and the status footer.</li><li>Context tabs, canvas bar (zoom, fit, minimap) and bay bar.</li><li>A terminal and a panel with title bars.</li></ul> |
| 2 | `palette` | ⌘K palette | Today's 17 text rows → the groups Ações / Ir para, with icons, keys and a danger entry, and one factory entry. |
| 3 | `allow` | Permission and request cards | The node strip plus the sandbox, guide, app, network and factory cards. After: one anatomy, three tiers, and **Permitir / Negar** everywhere. |
| 4 | `prefs` | Preferences › Appearance | Glyph sidebar → SF Symbols. No repeated subtitle; close is an icon; the restart note is an attention Banner. |
| 5 | `plugins` | Preferences › Plug-ins + install sheet | <ul><li>System-blue Install/Update → kit buttons.</li><li>Permissions become chips.</li><li>The sheet gets a PanelHeader.</li><li>A catalogue failure shows as a danger Banner.</li></ul> |
| 6 | `network-work` | Network and Work panels | Tags → chips, kit fields, the count shown once, no CLI footer, and the loop approval as an attention card. |
| 7 | `memory-artifacts` | Memory and Artifacts panels | <ul><li>`(s)` plural → CollieNoun.</li><li>Untranslated chips.</li><li>Footer without the command.</li><li>Per-card text buttons → icons.</li></ul> |
| 8 | `new` | New paddock, New bay, New terminal | Three title sizes → one sheetTitle. Explanations move behind (?), and the risk of a free terminal becomes a danger Banner. |
| 9 | `herds` | Herds sheet | No subtitle; `1 rebanhos` → `1 rebanho`; top actions as icons; the editor's `+ Terminal` → plus icon. |
| 10 | `loops` | Loops sheet + loop float | Glyph states (✔ ● ◌ –) → the same SF Symbols as the sheet, with minimize, stop and history as icon buttons. |
| 11 | `onboarding` | Welcome sheet + first-run card | <ul><li>English-only steps.</li><li>`1 pronto(s)`.</li><li>The app's only `.borderedProminent .large` becomes the Collie primary.</li></ul> |
| 12 | `cards` | Agent cards (generative UI) + lot Board | <ul><li>Every JSON button is secondary → style mapped to the kit.</li><li>Process actions as icons.</li><li>The Board's empty state no longer teaches the CLI.</li></ul> |
| 13 | `factory` | Software factory sheet | The original #14 reference, with the slice-0 note. |
| 14 | `gallery` | Design-system gallery | <ul><li>**Before:** what CollieTheme had before slice 0.</li><li>**After:** the kit as `ComponentGallery.swift` shows it:<ul><li>roles and tiers (light/dark);</li><li>12 text styles;</li><li>buttons, icon buttons, chips and the CollieTag→CollieChip bridge;</li><li>banners, card + key/value, row buttons;</li><li>PanelHeader/Footer, 3 empty states;</li><li>13 nouns + plural;</li><li>the 29 CollieIcon cases;</li><li>space and radius.</li></ul></li></ul> |

## From the audit and the issue (not decided here)

- The icon table and its rule:
  - the main action gets an icon and a label;
  - repeated or toolbar actions are icon-only, with a tooltip and an accessibility label;
  - `allow`, `deny` and `delete` keep their text.
- One action, one word. Each fact appears once per screen. Plurals come from `CollieNoun`, never `(s)`. No subtitle that repeats the title. No CLI command as a footer. An empty state does not explain the UI.
- Chips by tier: neutral / info / attention / danger / accent.
- No system blue (`.borderedProminent`) and no stray `.mini` / `.small` / `.large`.
- Every literal "before" string, its file:line, and the counts (`1 rebanhos`, `2 rodada(s)`, `Land alpha…`, `Choose / Connect / Ready`, …) come from `ds-audit.md`.

## Proposed here, for the owner to approve

1. **Permitir / Negar** as the only names for grant/refuse. They replace Liberar, Liberar este caminho, Conectar, Aprovar and Recusar. What is granted goes in key/value rows, not in the button label. The Work panel's Aprovar becomes Permitir.
2. **The sandbox scope as its own control**: este caminho / a pasta as a segmented control, plus a "todo o lote" toggle. This replaces a third button. The lot note moves behind a (?), and the resume note becomes a short footer line.
3. **A destructive look**: outlined in danger, with the text kept, for Delete / Discard / Remove. The kit has no such kind today.
4. **Context tabs without counts.** The agent count lives in the bay bar.
5. **Icons outside the CollieIcon map**, used for destinations and types:
   - layout and actions: viewfinder (fit), lock, link, app.badge, network, hammer, repeat, square.stack, square.and.arrow.down, terminal;
   - Preferences pages: circle.lefthalf.filled, waveform.path.ecg, paintbrush, brain, puzzlepiece, iphone, desktopcomputer;
   - other: checklist, sparkles, clock, forward (defer task), folder, bubble.

   Each would be added as a CollieIcon case if approved.
6. **Palette**:
   - one factory entry ("Fábrica…" for a factory paddock moves inside it);
   - "Ir para" paddocks/bays appear only after typing;
   - ⌘P leaves the menu.
7. **"Artefatos"** as the pt title of the Artifacts panel.
8. **Plug-ins**: Install is secondary with an icon; Update is attention; "installed" is an accent chip.
9. **Network**: "Copiar body" goes away, because the body is selectable. Copy URL is an icon; cURL and Mapear… keep their labels.
10. **Loop chip** "laço 2/3", with the long sentence in a tooltip.
11. **Preferences sidebar** uses SF Symbols, one per page.
12. **New bay / New terminal**: the bay concept and the comparison cards move behind a (?), and so does the trust-folder note.
13. **Agent cards**: the JSON `style` maps to `CollieButtonStyle.Kind`. This changes the card contract (slice 15).
14. **The loop float**: Defer and History become icon buttons.

## Not covered

- Ask view and Diagnostics.
- The other Preferences pages (Terminal, Updates, Sandbox, Loops, Memory, Devices).
- The Network rules / map sheet, Memory › Observability, the full-screen HerdEditor, Device panels, web panels, and the feature-tour art.
- The collapsed sidebar is described in the main-window notes but not drawn.
- `1 rebanhos` is shown by filtering the herd list to one item.
