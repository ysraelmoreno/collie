# Changelog

All notable changes to Collie, by version. The format follows [Keep a Changelog](https://keepachangelog.com/en/1.1.0/) and the versions follow the repository's `v*` tags (each tag publishes a signed and notarized release). Before 1.0, a new feature bumps the minor and a fix-only release bumps the patch (see "Versionamento" in `docs/release.md`); 0.1.0 to 0.1.9 bumped only the patch for every release, features included, and that is not repeated.

Names in quotes are labels of the app in Portuguese.

Every release section starts with `### Highlights`: a few lines for users, `- **Título**: corpo` in Portuguese, optionally followed by ` | en: **Title**: body`; `- **Título** [art: id]: corpo` draws `docs/whatsnew/<version or unreleased>/<id>.art` beside it (docs/release.md). They become the top of the GitHub Release and the app's "Novidades do Collie" sheet (`scripts/release-notes.sh`); a release whose section has none fails. The Added/Changed/Fixed detail stays below them.

## [Unreleased]

## [1.5.0] — 2026-12-28

### Highlights
- **Fábrica de software** [art: factory]: Um fluxo de agentes num arquivo YAML: raias, passos, checks, um juiz isolado e a sua aprovação antes do land. Abra pela paleta: ⌘K Fábrica de software…. | en: **Software factory**: A flow of agents in a YAML file: lanes, steps, checks, an isolated judge and your approval before land. Open it from the palette: ⌘K Software factory….
- **Itens de fora, sob controle**: A fábrica puxa tarefas do GitHub, de um comando, de um MCP ou de uma pasta, filtra pelo autor antes de qualquer agente e só liga quando você permite. | en: **Outside items, under control**: The factory pulls tasks from GitHub, a command, an MCP server or a folder, filters them by author before any agent and turns on only when you allow it.
- **Entrega por PR**: Um passo de land pode abrir uma PR para a base em vez de mesclar; o cartão de permissão mostra em vermelho cada PR que será aberta. | en: **Delivery as a PR**: A land step can open a PR to the base instead of merging; the Allow card shows in red each PR it will open.
- **Triagem na entrada** [art: triage]: Ao pegar um item, a fábrica troca os rótulos dele e, se você quiser, um agente de triagem escolhe a raia. Rota fora do que você permitiu não é aplicada: vira um cartão para você. | en: **Triage on intake**: When it takes an item, the factory swaps its labels and, if you want, a triage agent picks the lane. A route outside what you allowed is not applied: it becomes a card for you.
- **Camada de contexto** [art: context]: Orçamento de tokens por saída, um estado curto de cada agente e um pacote de tarefa com tentativas e armadilhas anteriores. Vem ligada em todo projeto; COLLIE_CONTEXT=off é o freio de emergência. | en: **Context layer**: A token budget per output, a short state per agent and a task packet with earlier attempts and pitfalls. It is on in every project; COLLIE_CONTEXT=off is the emergency brake.
- **Saídas grandes viram referência** [art: refs]: Uma saída acima do orçamento chega cortada ao agente, com uma referência. Ele busca o resto só se precisar, e o contexto não enche de log. | en: **Large outputs become a reference**: An output over budget reaches the agent cut, with a reference. It fetches the rest only if needed, and the context does not fill up with logs.
- **Uso de tokens** [art: tokens]: Quantos tokens cada sessão gastou e em quais turnos, se é muito perto do seu próprio histórico e se o Collie se pagou, com o medido separado do estimado. Tudo fica na máquina: só contagens, nunca texto nem dinheiro. | en: **Token usage**: How many tokens each session spent and on which turns, whether that is a lot next to your own history and whether Collie paid for itself, measured kept apart from estimated. Everything stays on the machine: counts only, never text or money.
- **Asks para Cursor mais confiáveis**: O agente Cursor agora recebe a ordem de executar `collie reply` (escrever o comando no texto não responde), e uma resposta escrita como texto ainda fecha o ask com o texto limpo. | en: **More reliable asks to Cursor**: A Cursor agent is now told to run `collie reply` (writing the command as text does not answer), and a reply written as text still closes the ask with the clean text.
- **`collie diagnose`**: Um comando que diz por que um agente parece ocupado ou travado: badge, ask em voo e na fila, ferramenta em andamento, asks enviados a ele, tamanho das regras e o fim da tela. | en: **`collie diagnose`**: A command that says why an agent looks busy or stuck: badge, ask in flight and queued, running tool, asks sent to it, rules size and the end of the screen.

### Added
- **Software factory ("Fábrica de software"):** a flow of agents written as YAML or JSON in `<project>/.collie/factories/` (lanes, steps with `needs`, checks, an isolated judge, review rounds, your approval and `land`, and `on.fail` loops). Everything but `name` is optional: a missing budget, loop `max`, daily cap or delegation limit is a warning, never a refusal.
- **Task intake:** a running factory pulls items from a source (`github`, `command`, `mcp` through the project's `.mcp.json`, or `folder`), filters them by `accept.authors` (or `unverified`) before any agent, hands each item to the agent only as an `item.md` file, runs it in its own bay and reports the status back from the engine, never from the agent. Each provider has its own fields (`repo`; `command` or `list|claim|report|close|discover`; `server` and `tools`; `folder`) plus `poll`; the Allow card lists in red every command the source runs outside the sandbox, and `fab.discover` and the "Descobrir" button list what the source offers, asking first with an owner card when that runs a project program (`command`, `mcp`). A task's `spec` is a file path in the project.
- **Delegation and `expand`:** `delegate: { workers, agents }` per step and `expand` turns a plan file (with `*` and `?` wildcards) into subtasks, both without a ceiling unless you set one.
- **Screens and commands:** ⌘K "Fábrica de software…", a graph editor, a 4-screen assistant and the "Execução" panel; `fab.list|get|check|save|remove|start|status|stop|pause|resume|discover` and `item.note|block|ask` (an item's agent, only for its own item).
- **Allow card for the factory (`fab-run`):** it shows the worst case of terminals and marks in red what has no limit, "só juiz" for a `land` decided by a judge alone and a source with no author filter; it lasts until you stop the factory and has no "Sempre neste cercado".
- **Factory delivery mode:** a `land` step takes `mode: merge` (the default: the paddock's land with `factory.land` from the base and the tree proof) or `mode: pr` (pushes only the item's bay branch to the paddock's remote and opens a PR to the base; merges nothing). The editor and the assistant have a "Entrega: Mesclar | Abrir PR" picker; the Allow card marks in red each `land` that opens a PR, with the remote's name; the item ends `done` with the note "PR aberta".
- **A Shepherd can ask to turn a factory on:** `fab.start` (MCP `fab_start`) from a Shepherd in a paddock of the project only creates the same `fab-run` Allow card, with a red "requested by an agent" line and the Shepherd as requester; the factory turns on only when you allow it in the app. One pending card per flow; after 3 denied requests in a row from the same Shepherd on a flow, its requests are refused until you turn it on or the service restarts.
- **Examples:** `Examples/factories/` has one factory per source, with a script for `command`, a `.mcp.json` for `mcp` and sample files for `folder`; a test reads each one and validates it.
- **Token usage ("Tokens"):** a panel docked in the main window (⌘⇧T, the sidebar footer or Canvas › Tokens) and `collie tokens [--session] [--since] [--json]`, `collie tokens list`, `collie tokens pause on|off`, `collie tokens clear` and the MCP tool `token_usage`. Three cards: Spent (new input, output, cache read, cache write and a relative index marked "aproximação"), Window (the last call's context against the model limit) and Collie's balance (injected and cut, measured; avoided by rotation, always marked "estimado"), then the heaviest calls and a comparison with the median of your own earlier sessions of the same agent and model (from the fifth). Only Claude reports real usage; other agents show "sem dados de uso do agente" and Collie's own numbers. The ledger stays on the machine, counts only, never text or money.

- **`collie diagnose <agent> [--lines N] [--rules]`:** prints the badge and how long it has held, the ask state (in flight, queued, prompt written and not confirmed, a Cursor tool running with no `postToolUse` after it, working footer), the asks the caller sent it, the size of its rules (their text with `--rules`) and the last N screen lines.

### Changed
- **Cursor terminals:** a Cursor terminal is ready only once its input bar is drawn, and a prompt that never lands fails loudly instead of reporting "submitted"; the delegation instruction now reaches a Cursor Shepherd through the MCP orientation.
- **`check` of a Claude terminal reads the conversation transcript:** a `now:` line (idle, running a tool, thinking or unknown), the conversation and a `next:` cursor; `--since <cursor>` prints only what came after it. `check --screen` stays the raw screen. Codex and Cursor terminals are unchanged.
- **Idle MCP polling is much lighter on the service:** each terminal's `collie mcp` checks its tool list every 30 s, backing off to 120 s while nothing changes, with one `plugin.specs --since <version>` call that brings the manifests only when they changed (it was `plugin.specs` plus `panel.list` every 10 s: ~500 calls/min with 40 terminals, now a few dozen).

### Fixed
- **A Cursor reply written as text did not answer the ask:** the ask now tells a Cursor target to run `collie reply`, and when the agent only printed the `collie reply "…"` line, the idle close takes that text as the answer instead of scraping the screen.
- **Asks to several Cursor agents at once could close with a noisy screen scrape:** the close came from the idle fallback with tool output in it; with the reply reminder and the written-reply fallback, six asks sent while six agents were still in their first turn closed by hook with a clean one-line answer.

### Security
- A factory never turns itself on and a Shepherd can't turn it on (only ask), stop it, approve or land for it; a factory card in a terminal's request row opens the full card instead of allowing inline; third-party item text is data, and source commands run outside the agent with a clean environment.

## [1.4.0] — 2026-12-16

Codex and Cursor terminals now learn what Collie is from their first turn, and an ask to them ends when their turn does.

### Added
- **Orientation for Codex and Cursor:** a Codex terminal gets it in its developer instructions; a Cursor terminal gets it from the Collie plugin (session-start hook and an always-applied rule) and from the MCP server's instructions.

### Changed
- **Codex and Cursor use the `collie` CLI:** they are told to run commands in the shell, and their MCP catalog offers only `memory_task` (when memory is in automatic mode). Claude terminals keep the full catalog.

### Fixed
- Codex no longer stops at its update dialog on launch, and the turn that only titles the task is no longer taken as its reply.
- An ask to Cursor now ends: the idle check reads the latest prompt bar, and a redraw without one looks only at the last line.

## [1.3.0] — 2026-12-15

Herds become text files that can be read, reviewed and shared.

### Added
- **Herds as YAML or JSON:** a herd and each of its terminals can carry rules and an initial context, inline or from a `.md`/`.txt` file inside the project.
- **Repo herds:** files in `<project>/.collie/herds/` are listed for that project.
- **New herds editor ("Rebanhos"):** paste, open, write and export a herd, see it as a map, and check the whole preview before "Aplicar".

### Security
- Imported herds with invisible characters are refused, `{file}` reads stay inside the project, and a Shepherd can't apply a repo herd or one that reads `{file}`.

## [1.2.2] — 2026-12-14

### Fixed
- A failing screen service in the device panel falls back to the stream instead of crashing the app.

## [1.2.1] — 2026-12-14

### Changed
- **Terminals come back after a daemon restart:** the ones that were running reopen by themselves, and Claude, Codex and Cursor resume their own conversation. Restarting from the app does the same.

### Fixed
- A Shepherd that lives in a bay now delegates into that bay by default.

## [1.2.0] — 2026-12-12

### Added
- **Rules per terminal ("Rules.md"):** instructions kept outside git, set per terminal or per project and injected into Claude, Codex and Cursor.
- **Ask Collie (⌘P, then `@`):** write a request, review the plan by paddock, and confirm to create the paddocks and open the agents with their tasks.
- **`collie_api` and `collie_run` (MCP, reads only):** `collie_api` gives Collie's commands as a typed TypeScript API on demand; `collie_run` runs an agent's JavaScript against a closed list of read commands (`memory.search/get/list`, `work.status/get/list`, `list`, `paddock.list`, `device.list`, `lot.list/board`, `card.list`, `events`), so several reads chain in one call. The script runs in a fresh JavaScriptCore context in a child process (no network, files, timers or environment), every call goes through the same daemon permissions as the tools, and a run stops at 20 s, 50 calls or 64 KB of output. Listed only in a Collie terminal.
- **`collie_run` hardening:** at most 3 runs at once, a 1 MB ceiling per line between the sandbox and `collie mcp`, a memory sample every 10 ms, and a timer that can no longer kill an unrelated process after a run ends. A malformed external plug-in now costs `collie_api` only its own function, with a warning.
- **grpc-swift dependency** (grpc-swift-2, grpc-swift-nio-transport, grpc-swift-protobuf, swift-protobuf; only in `CollieEmulatorGrpc`): the Android emulator's screen and input over its own gRPC.

### Changed
- **Embedded device panel, live touch:** an iOS simulator panel draws the simulator's IOSurface and touches it live through `collie-simhid` (down, move, up), an Android emulator panel streams over gRPC; `axe` and scrcpy stay as the fallbacks. The footer names the active path ("embutido", `axe`, `gRPC`, `scrcpy`). The agent's `device tap`/`swipe`/`key` take the same path, and with it the simulator watcher calls `simctl list` every 15 s instead of every 2 s (CoreSimulator.log grew ~1 GB/day), and never with no iOS panel open.
- **Android emulator panel, screen and touch straight from the emulator:** the panel shows the emulator's raw frames through an IOSurface from the bundled `CollieEmuScreen.xpc` service and sends its touches and keys to it, without going through the daemon (no PNG, no JSON/base64 per frame). If the service is missing, the attach fails (with the reason in the footer's tooltip), or no frame arrives in 5 s, the panel falls back to the daemon's gRPC, then scrcpy; the footer shows `embutido` while embedded.

## [1.1.0] — 2026-12-03

Agent-generated cards, a first-use AI onboarding, a harness that is simply what the worktree has committed, and a bay landing that says what is missing. One change is **breaking** for whoever used `harness.adopt` (below).

### Breaking
- **The harness in force is the committed `collie-work.json` at the worktree's HEAD:** no pin, no adoption. `harness.adopt`, the pin files (`harness-pins/`) and the "base adotada" messages are gone; a looser harness counts as soon as it is committed (the commit, its review and the owner's push are the brake). A bay's landing is still judged by the **destination paddock's** HEAD, never by the bay's own file, and a protected file changed in the working tree (not committed) is still refused, with `git checkout HEAD -- <file>` as the way back.

### Added
- **Agent cards ("Generative UI"):** `collie ui show|update|close` opens a native card beside the terminal that asked, from a declarative spec (text, status, list, table, code, progress, chart, form, buttons). Actions are a closed list the daemon knows (notify the agent, copy, open a loopback URL), every text is treated as hostile input, and a user's click reaches the agent as data, never as an instruction. At most 4 cards per terminal and 16 per paddock. A **`process` card** shows an owner-approved app's dev server (state, port, health, last log lines) with start, stop, restart and open. The HTML escape panel is left for 1.2.
- **AI onboarding:** on first use (no terminal yet) a sheet lists the agent CLIs, says which are installed, installs a missing one through the daemon, opens its login in a terminal and sets the default agent for new terminals. An existing user is never shown it.
- **Validated landing in Preferences ("Aterrissagem validada"):** one row per paddock says whether `factory.land` is on and, when it is off, shows the minimal rule to copy and where to paste it (the paddock's `collie-work.json`, on its base branch, committed). The app never writes that file.
- **A bay already in the base** (merged by hand) is detected on every read, shown as "já está na base" and offered for discard; `bay land` refuses it before spending a pre-check. A squash merge is not detected (its commits are not ancestors of the base).

### Changed
- **Landing messages say what is missing:** "validated landing is off" names the file, the branch, that the rule must be committed, the rule's shape (`"factory": { "land": { "tests": "smoke", "mode": "merge" } }`) and that `factory.guardrails.land` is something else. A disabled land button shows why (not ready, no rule, pre-check running or failed, nothing to land, already in the base).
- `factory bait run` from inside a bay copies its paddock's HEAD, not the bay's.

### Fixed
- The bay pre-check no longer fails with `EPERM` under the caller's sandbox and no longer reports that as "bloqueado (testes)": it writes its own worktree, and a failed write is an environment failure.
- Two answers to the same landing card at once land once; the second is always a `conflict`, whatever the order.
- CI: herd tests give their fake Claude a proof of submit, a config test compares parsed JSON instead of text, a test loop that could spin forever is bounded, the device helper tests wait for the helper to be ready, and two load-sensitive tests moved to the quarantine lane.

## [1.0.0] — 2026-11-29

First stable release. It collects everything since 0.3.1: the network interceptor, bays with owner-approved landing and owner-run pull requests, the harness, the device flows and a CI that is green again. One change is **breaking** (below).

### Breaking
- **"Andar" is now "bay" ("Baia"):** the paddock subdivision with its own worktree and loop is `collie bay …`, the protocol commands are `bay.*` / `admin.bay.*`, the branch is `collie/bay/<name>` and the config key is `bays.maxChecks`. **`collie andar` and `andar.*` no longer exist** (an unknown command, no alias). Old saved data keeps working: the previous state, the old folders, branch and folder prefixes and the `andares` key of `collie-work.json` are still read, and only the new names are written.

### Added
- **Network interceptor ("Rede"):** HTTP(S) capture with map rules, per target: an Android emulator, an iOS Simulator, a Collie terminal (through its environment) and **the whole Mac (host mode)**. The panel has chips per target, a target column, a red banner while the Mac's proxy is on, and rule owners. Host mode needs the owner's click (`admin.network.attach-host`), uses its own CA and rules file, and never leaves the Mac on a dead proxy: a failed restore is retried, and the next start undoes a stage left behind. An agent copying a flow from another target (`--from`) gets only the **shape** of the response, never its values.
- **Bays with owner-approved landing:** a bay lands into the paddock's base only through a pre-check (the bay's own checks), a risk decision on the diff that enters and a card the owner answers. **Auto-land** exists only for paths the owner listed and pinned (`allowPaths`, shown in Preferences); symlinks, submodules, the harness and denied paths always ask. Landing is serialized by an integrator per paddock and survives a restart: an interrupted landing is repaired, never left half done.
- **Pull request by an owner command (preview):** a bay waiting for review (`aguardandoPR`) is published with `admin.bay.pr` (an owner-only command; the app has no button for it yet), which pushes **only the bay's branch** (explicit refspec, no force, no `--no-verify`) and shows the link to open the PR on GitHub, GitLab or Azure DevOps. The bay stays `aguardandoPR` until the base contains its commit or the owner says it was merged (`admin.bay.pr-check`, `admin.bay.merged`). Nothing is pushed by itself.
- **Loops by bay:** each bay runs its own loop, in parallel, with its own identity, worktree lock, harness base and device lease; `status` names the bay.
- **Harness:** per-terminal git hooks and a hook answer from the daemon, protected paths with an owner pin, `collie harness explain` and `harness_check` as an MCP tool, and a base per paddock or per bay.
- **Device flows ("Fluxos") and devices:** flow plans that settle step by step, a server that classifies destructive taps and refuses unknown keys, an accessibility helper with its own recovery, device leases by the open panels, gamepad and typed-Enter handling.
- **Factory:** `collie factory verify` and bait runs, with the result in `factory.doctor`.
- **Memory:** the loop prompt asks the agent to search the task's memory and cite the id; `memory stats` splits cohorts and shows loose versus evidenced use; reads of a memory that nobody used decay after 30 days.
- **App:** one window shell (sidebar and canvas), a floating bar, a first-use card, ⌘K entries for what left the screen and "espera você" dots; Portuguese and English follow the language everywhere a message is shown.

### Changed
- **The owner's push never runs the repository's hooks** (a hook shim reads the working tree, which an agent writes) and shows a notice when a hook exists; run it yourself in the terminal.
- **The CI is green again:** four shards of about 1,700 tests under 1,500 s each, tests that no longer depend on the runner's hostname, the git history or the clock, and a compiler crash on Swift 6.3 fixed in the code.

### Fixed
- **A detach of one system-proxy target no longer undoes another's** and never leaves the Mac on a dead proxy; the `field land` hold dies with its client.
- **A bay whose landing was interrupted** is held for the owner and is not repaired behind their back (including after a publish attempt).
- **Terminals under load:** a PTY spawn that fails with a transient kernel error (`-6`) is retried instead of losing the terminal.
- **An agent's `git add`** no longer fails with `index.lock` because of the daemon's background `git status` (`GIT_OPTIONAL_LOCKS=0`).

### Security
- **Credentials and server text:** anything a git server prints is masked and bounded before it reaches a card, a log or a message, with a linear-time scan (a long line cannot freeze the daemon).
- **Authority stays out of the repository:** auto-land is an allowlist the owner pins in the app, never a rule the agent can edit; the daemon decides what a button does, never the text it carries.

## [0.3.1] — 2026-11-26

### Fixed
- **Asks of a dismissed terminal say so:** the asks a terminal still owed when it was dismissed (`collie dismiss`, a replace or a kill) now fail with "Terminal '<name>' was dismissed before answering this ask: ask its replacement" instead of a bare "exited" (a crash still says "exited"). `collie dismiss` returns `failedAsks` with the ids it dropped, its sub-terminals' included, so the caller can ask the replacement. `collie ask result` lists your asks.
- **`collie reply` with no ask waiting** now says what to use instead (`collie notify "<text>"`).
- **Cursor Shepherd, delegation:** the brief tells it to hand the task over with `collie summon` (no `--preset`: the terminal is a Cursor like it) and then not to sleep or poll. A Cursor takes a message only when its turn ends, so a child's reply never reached a Shepherd that waited inside a command (measured: the reply came ~8 s after the ask, but was read only after a `sleep 120`). It ends its turn, or blocks with `collie wait <name>`.

## [0.3.0] — 2026-11-26

### Added
- **Fields (preview):** `collie summon --field <name>` gives an agent its own lane worktree inside a paddock; `collie field list|land|drop`. One integrator per paddock lands a field, and `ask --check` that passes lands its field. Fields are configured in `collie-work.json`, and the sandbox of a field is its own. A field that was not judged never lands, and nothing in a field is lost when it is dropped by mistake (review of F3 to F5).
- **Plug-in marketplace, phase 1 (unused until a catalog is published):** a signed catalog (`plugins.json` + Ed25519 signature, sequence number, 30 days before it is stale), install and update of a plug-in from the catalog (SHA-256 of the package and of its tree checked), installed plug-ins keep their source, `.github/workflows/plugins-release.yml` publishes the packages and the catalog, and the app's "Descobrir" tab installs and updates from it. The catalog's public key is in the app (`PluginCatalog.publicKeys`); the private half is the `PLUGIN_CATALOG_KEY` secret. A catalog signed by another key is refused.
- **Plug-ins from other authors, in the app:** a catalog plug-in whose publisher is not Collie shows "<author> · revisado pelo Collie" on its card, and its install confirmation says "O autor é <author>, não o Collie. O Collie revisou esta versão." plus, with a helper, "Roda um programa assinado por <author> (time <id>)". An update that asks for nothing new is still one click. The daemon's checks did not change (a third party's helper is checked against the team the catalog records).
- **`collie plugin validate <folder>`:** refuses what an install would refuse (`PluginStore.scan`, manifest, `apiVersion 1`) plus the curated catalog's rules (`permissions.network` empty, the helper a Mach-O signed as `dev.collie.plugin.<id>`). Exit 0 prints `ok` and the `TeamIdentifier`, exit 1 prints one reason per line. The files of the future `collie-plugins` repository (README, `check.yml`, `publish.yml`, the `publishers/` format) are in `docs/superpowers/roadmap/2026-11-24-marketplace/collie-plugins/`.

### Fixed
- **The loop's gate sees a runner rewritten in an ignored folder:** before the first attempt the loop records `node_modules/.bin`, `.venv/bin` and `venv/bin` (name, size, date, link target, never the content); a gate or acceptance that runs a runner that changed or appeared since is refused as tampered, like a tracked file. A spec that cites `npm install`, `pip install` and the like lets installs through.
- **"Cercado fábrica" says why it is disabled:** off a git repository the switch now shows "Precisa de um repositório git." beside it.
- **Cursor Shepherd, delegation:** the brief also reaches the Cursor Shepherd in its `sessionStart` context (no shell or file reads for the task), next to the plugin rule below. Asking it to *delegate* works; "open a terminal and do X" can still make it do X itself.
- **A Cursor Shepherd asked to open a terminal did the work itself:** the orientation teaches `collie summon` but, under its 1500-character cap, never said to hand the task over, so the agent opened the terminal and kept working in parallel. A Cursor Shepherd's plugin now carries an always-applied rule (`rules/collie-delegate.mdc`): after `collie summon`, give the terminal the task with `collie ask <name> "<task>" --no-wait`, wait for its reply, do not do the work or use your own subagents. A plain Cursor terminal gets no rule.

## [0.2.4] — 2026-11-25

### Fixed
- **Memory curator, an environment failure spends no attempt:** when a call fails because the sandbox blocked the CLI, there is no network or name resolution (`getaddrinfo`, `ENOTFOUND`, …) or its workspace folder is gone, or the provider is unavailable, the job waits for the next tick instead of burning one of its 3 attempts and heading for `failed/`. It counts as a bad call, so a provider that never works is paused. A plain failure of the run (bad exit, junk answer, timeout) still spends an attempt.
- **Conversation capture of a folder that is gone:** a `conversation` job whose terminal started in a folder that was later moved or deleted would fall back to the global store (and write the conversation's learnings there). It is now skipped (the mark moves on, so the chunk is not read again) and never fails. A job whose transcript no longer exists already ended `.ok`; a test pins it.
- **Memory curator, `failed/` no longer grows forever:** jobs parked after 3 failed attempts (or unreadable) are deleted after 7 days (`Curator.failedKeep`), at daemon start and whenever another job is parked. The "Curador falhando" alert counted every parked file, so a day of environment failures kept it on for good, even after the curator worked again.

## [0.2.3] — 2026-11-25

### Changed
- **Updates install through Sparkle:** the app checks `appcast.xml` on the release, downloads the dmg, verifies its EdDSA signature and the Apple team, installs (macOS asks for the admin password, or "Install with privilege management", when `/Applications` needs it) and relaunches, with no dmg to download by hand. While an agent is working the relaunch waits for you ("Atualizar mesmo assim" / "Depois"). Local builds (not signed by the team) never update themselves. Preferências › Atualizações now shows "Procurar agora" and the automatic-check switch. `CFBundleVersion` now grows with the tag (0.2.2 is `2002`). The `update.json` is still published so 0.2.x installs reach the first Sparkle version the old way, once.

### Fixed
- **Memory curator with Cursor, name resolution:** every call failed with `getaddrinfo ENOTFOUND api2.cursor.sh`, because the sandbox of the Cursor call did not open the system name resolver (the Claude one did). It does now.

## [0.2.2] — 2026-11-25

### Fixed
- **Memory curator with Cursor:** every call failed with `Workspace directory does not exist: /var/folders/…`. The call runs under a sandbox that allows the real path (`/private/var/…`) but not the `/var` link, so the CLI could not see its own workspace. It now gets the real path.

## [0.2.1] — 2026-11-25

### Fixed
- **"Memória" panel on a fresh install:** the global scope showed `repo '…/Application Support/Collie/memory' does not exist`, because the global store folder is only created by the first write and the daemon refused the path. It is now accepted before the folder exists.

### Added

- **English:** the app, the daemon and the `collie` CLI speak Portuguese or English. Preferences › "Aparência" › "Idioma" (Sistema, Português, English); "Sistema" picks Portuguese on a Mac set to any Portuguese and English otherwise. The app restarts to switch; the daemon switches at once (`admin.language`) and passes `COLLIE_LANG` to every terminal it opens, so agents read the same language (a terminal already open keeps its own). Memories, names and other user data are never translated; MCP tool descriptions stay in English.

## [0.2.0] — 2026-11-25

> The factory below is a **preview**. The auto-land was validated end to end in a throwaway repository
> (`docs/superpowers/roadmap/2026-11-24-autoland/a7-evidencia/`, scenarios S1 to S10): green landing, red gate, red
> acceptance, queue of two works, daily cap, refusals, a moved base, a stop during the land. Nothing here pushes,
> opens a PR or tags: a land is a local `--no-ff` merge into the base.

### Added
- **Factory for users (preview):** the `factory-init` Shepherd skill (a stack detector and Swift, Node and Python models in `docs/fabrica/modelos/`) builds a project's factory profile; `collie factory doctor` scores its layers (static, judge, verification, review, prose, guardrails) from 0 to 3, read only, and exits 1 below `--min`.
- **Loop with review by personas (preview):** `collie work run --review` has fresh reviewer terminals (personas in `docs/fabrica/personas/`: correção, segurança, testes, simplicidade, motor-concorrência) give each attempt an opinion; a blocker or major finding vetoes, it never approves alone (the check and the gate decide). `--personas`, `--reviewer-model`, `--no-review`; a mute opinion records its cause and is retried once; a prompt that was not delivered (or not submitted) does not spend the attempt; `work task add` takes a per-task agent and model.
- **`collie-work.json` with a `factory` block:** read strictly (an invalid block refuses `work run` in one line) and applied by `work run` from the base commit, never from the agent's tree: `factory.review` (personas, threshold), `factory.guardrails` (`budgetSeconds` and `maxTries` become the defaults of `--budget` and `--tries`; `destructive` and `land` are shown, not enforced; `autoLandPerDay`), `factory.autoland` (`ci`, `timeoutSeconds`). An explicit flag wins over the profile, the profile over the default, and `work status` says which one each value came from. The Collie repository now has its own profile.
- **Doctor, bait, ratchet:** `collie factory bait list|report` (a catalog of known-bad changes in `docs/fabrica/iscas/` and the capture rate per layer and persona) and `collie factory ratchet check|update|raise` (a generic measure whose baseline only goes down; raising needs a written reason).
- **Cercado fábrica:** a persistent mark on a paddock that only the owner sets (`collie paddock create --factory`, `collie paddock factory <name> on|off`, the app's switch and rail badge; never by MCP or an agent terminal); turning it on needs a valid profile with `static` and `judge` at 1 or more.
- **Auto-land (preview):** `collie work run --auto-land` (factory paddock, committed profile with a `gate`, review on). When every task is done the loop checks, in order, the gate on HEAD, a clean review of each task, runtime acceptance, the local CI, a clean tree and an unmoved base, then runs `paddock land` by merge, **locally: never a push or a PR**. Each failure stops with its own `stopReason` and notifies the owner: `landed`, `landGateRed`, `landReviewVeto`, `landCiRed`, `landDirty`, `landConflict`, `landNotFactory`, `landAcceptRed`, `landBaseMoved`, `landNothing`. The land records the base commit before and after, with the line to revert it.
- **Queue and caps:** `--queue` leaves an owner-approved work waiting in the paddock; `--auto-land-max N` (default 1, at most 5) lets one execution land several in turn (`queueEmpty`, `maxReached`); `factory.guardrails.autoLandPerDay` (1 to 20, default 3) caps lands per 24 h from a durable record (`landDailyCap`); the factory doctor must still pass before each next work (`landDoctorRegressed`); `--budget` covers the whole execution.
- **Immutable summary:** every `--auto-land` execution leaves a markdown summary written once in the daemon's own folder (mode 0444, never in the agent's tree, secrets scrubbed): times, `stopReason`, base before/after, who approved and who vetoed (`[persona] file:line`), attempts, the conditions that passed and the one that stopped it, what was not done (no push) and candidate traps repeated across attempts. One end notice carries its path; `work summary` and the app card show it.
- **Runtime acceptance:** `collie work task add --accept <cmd> [--accept-timeout s]` keeps a shell command in the work's state that runs after the check and the gate and judges the running result (exit 0 = accepted); a failure counts as a failed attempt with its output kept; with `--auto-land` it is the `landAcceptRed` condition.
- **PRD entry:** `collie work prd add|show` (an immutable, hashed copy of the PRD and its opaque origin), `collie work plan lint` (refuses, with file and line, tasks with no runnable check, trivial checks, cards over 1500 characters, cycles, no cited test) and `collie work plan apply --approve <sha256>` (creates the tasks by wave once the owner confirms the hash; never starts the loop), plus the `factory-plan` skill. `docs/fabrica/auto-land.md` and `docs/fabrica/aceite-e-entrada.md` describe the flow.
- **Device:** `collie device` got a signed accessibility helper (Android), OCR for `screen`, `find` and `tap --text` (iOS and Android), `ui` compact by default, `screen`, `wait --stable|--settle`, `--then ui|screen`, `find --scroll`, and a device frame in the panel.

### Changed
- `work run` applies the profile's review and guardrails instead of only describing them; a loop review also runs in open mode.
- Review text, notes and notices of a run are scrubbed before they reach the owner; the reviewers' folder is trusted in `~/.claude.json` before the review base is taken.

### Fixed (found by the end-to-end validation)
- `work run` no longer blocks on the "check already passes" pre-check: it runs inside the loop (4 at a time, 120 s each, a timeout counts as red) and `work stop` interrupts it; a cancelled `work run` never leaves the paddock reserved.
- An auto-land that stops without integrating (base moved, red gate, review veto, red CI, daily cap, a `work stop` during the land...) discards the attempt's commits from the paddock into a patch (`git am` to recover) and reopens the tasks they belonged to, so they never ride into another work's land.
- `work stop` during the land kills the CI of the land at once and the journal records the land's gate and CI; `--now` forces a stop; a shell agent in a paddock loop is refused.
- A spent daily cap is refused at `work run`, before any agent or review is paid for.
- The plan linter and `work plan apply` close the bypasses found in review (always-green checks, symlinked `tasks`, unreadable cards).

### Known limits
- A reviewer is a probabilistic veto: it can approve a justified bug (S3). The gate, the CI and the acceptance command are the hard checks.
- A `work stop` in the window between the last attempt and the land leaves the task done with its commit in the paddock (not discarded).
- `factory.guardrails.destructive` is a warning only; it blocks nothing.
- Parallel lanes (`--parallel` over 1) keep a known gap: a commit made after the integration is not re-reviewed.
- Runtime acceptance scripts for `collie device`, a browser or an app service are examples, not a framework.

## [0.1.9] — 2026-11-21

### Added
- **Per-project loop config (`collie-work.json`):** a versioned file at the project root can declare the loop's `gate` and `precheck` (defaults for `work run`; the flag always wins), named `areas` (`collie work task add --area ask,quadro` builds the check as `area && area && smoke`), a `smoke` command and a `full` gate. `collie work config` shows what it resolves to and runs nothing. The loop reads the committed version (HEAD), never the working tree, and fails an attempt that edits the file; commands that would change what the `&&` chain means (`;`, `||`, `#`, `&`) are refused, and `work run` warns when the file has uncommitted changes. Projects without the file behave exactly as before.
- **Shepherd context lifecycle:** the large-context advice now reads the real context size in tokens (150k and 250k levels, numbers only, never conversation text), and at the end of a loop the daemon writes a short handoff for the next turn (`collie work handoff`).
- **Turn safety for loops:** the attempt prompt carries two fixed rules (run build and tests in the foreground; `swift build` does not compile tests), and `collie work run --precheck <cmd>` runs a fast check in the agent's own session before the full check, so a compile error costs a nudge instead of an attempt.
- **Quadro example app** (`Examples/apps/quadro`): a local kanban board (Python 3.9, standard library only) with a `collie.json` contract, so `collie app adopt quadro` gives agents commands to create, move, comment on, archive and restore cards while the owner watches the board in a panel. Data stays in `$QUADRO_DIR` (default `~/.collie/quadro`), with a readable `BOARD.md` mirror. Cards have a type (impl, bug, refactor, spike, test, docs, chore) and a priority (high, medium, low), with filters in the UI and in `list-cards`; a board from the first version migrates to `schema` 2 on first open, keeping a `board.json.v1.bak` copy.
- **Tokens in the immutable summary:** each task keeps its attempts' token counts (counts and model name only); `collie work usage` also reads closed works of the caller's paddock, and the loops modal shows the totals.

### Changed
- **Faster checks:** `AskTests` went from about 173 s to 30 s (every ask time limit is one injectable value, production defaults unchanged); an attempt's agent reuses one build folder per loop instead of compiling cold on each attempt (`scripts/dev/prune-builds.sh` lists, and with `--apply` removes, the old ones); `scripts/laco-check.sh` validates every filter against real suites, runs a task's declared area plus a fixed smoke set, and runs the whole list only with `--full`.
- **CI:** the build caches `.build`, each test shard has a timeout and prints the last test it started, and a shard that hangs fails instead of being cancelled an hour later.
- Near-duplicate memories of the same kind and scope (same subject, three or more shared title terms, or close vectors) no longer enter one injection block together; only the best of each group is injected. Nothing in the memory store changes.

### Fixed
- An app panel opened right after `collie app attach` (the service still starting) stayed blank: it now shows "Iniciando <app>…", loads the page by itself when the service comes up, and says "não está respondendo em <address>" if the service reports running but never answers.
- The full-screen button (and the other controls of a terminal's title bar) did nothing on the canvas at any zoom other than 100%.
- Parallel loop lanes no longer raise sandbox access cards (granting one restarted the lane's agent mid-attempt); the denials stay, they are just not asked about.

## [0.1.8] — 2026-11-21

### Added
- **"O que o Collie faz":** an info icon (above the usage summary in "Trilho", beside it in "Compacta") opens a carousel of 17 cards, one per feature, with how to call it and a button that takes you there. It never opens by itself; a dot on the icon shows while there are cards you have not seen.
- **Agent hooks for plug-ins:** an external plug-in can declare `hooks` (`edit`, `stop`) and a `helper`; the daemon hands it the files an agent wrote and returns its answer to the agent, as guidance or as a block. The helper runs once per event in its own sandbox (reads the project, writes only its data folder, no network), with a 3 s deadline, and any failure is silent. Claude terminals only. Installing shows what the plug-in may do. API: `docs/plugins/api-v1.md`.
- **Vizinho plug-in** (`Examples/plugins/vizinho`, built with `scripts/build-vizinho-plugin.sh`; not bundled): when an agent writes a file, it says what the sibling files of the same kind do (imports, paired test) and names a model file. It also mines conventions nearly every file follows and proposes them as fences; the ones the owner approves block the end of a turn that breaks them.
- **Custom themes:** Preferences › "Aparência" has a gallery of themes and an editor with two views of the same file, "Lista" and "JSON", beside a preview. A theme is a JSON file in `~/Library/Application Support/Collie/themes/` that names the colours it changes and the built-in theme it extends; it reloads when saved in any editor.
- **Canvas:** dragging with the middle mouse button pans; several items can be selected (⌘-click, ⇧-click, a rectangle dragged on empty canvas) on the canvas and in the side panel, with the existing actions in a context menu for all of them.
- **DMG:** the installer window has a background and positioned icons (`scripts/make-dmg.sh`); where Finder cannot be driven the DMG is built without the layout, with a warning.

- **Drag and drop into terminals:** dropping files or an image on a terminal pastes their shell-escaped paths, as Terminal.app does, so agents attach the image; an image with no file of its own is saved as a PNG first.
- **Loops that say why they stopped:** every loop that stops records the reason (`stopReason`), with a note, in `collie work status` and in the end notice.
- **Loop journal:** `collie work status --events [N]` shows the latest loop events (turn, check, gate, verdict), up to the newest 100.
- **Waiting on a loop without a terminal:** `collie work wait [--since N] [--timeout S]` answers when the work changed or the loop ended; `work status` says since when the phase has been running and when the turn expires. `/collie:loop` and the Shepherd's orientation now teach `work wait` instead of waiting for a typed notice.
- **Reopening a task:** `collie work task reopen <task> [--keep-tries]` puts a deferred or abandoned task back in the queue, in the same position.
- **Parallel tasks:** `collie work run --parallel <n>` (default 1, at most 4) runs each task in a lane (a temporary worktree of the loop) and integrates them one at a time, running the gate again after each merge; `collie work task add --scope --needs` declares what each task touches and what it depends on (without `--scope` a task runs alone). Status, `work wait`, the journal and the card show the lanes. A lane writes only its own branch; `--budget` counts the lanes alive; the sweeper removes only lanes its own daemon made. `scripts/dev/lane-coldbuild.sh` measures a lane's cold build cost.
- **Agents of the loop have names of their work:** `<work>-<task>-t<attempt>` instead of `loop-<random>`.
- **Loops in the side panel ("Trilho"):** a "LAÇOS" section under "Lotes" shows the running loop as a card (work title, progress bar, done/total, current attempt and phase) and exists only while a loop runs; "Ver tudo" opens a modal with the loop's tasks (state, attempt, agent) and the last 20 closed works of the paddock, whose detail (tasks, attempts, full timeline) opens inside the modal and can still be opened as a page in the canvas. Without a running loop, "Ver tudo" stays while the paddock has history.
- **Immutable summary of a closed work:** when a work closes the daemon writes a summary that never changes (full timeline, up to 500 events), and `collie work history [--limit N] [--id <work>]` reads it for the caller's paddock.
- **Token accounting for loops:** `collie work usage` and `collie work status` show, per attempt, the tokens the agent spent (counts only, never content).
- **The loop stops when the model's usage limit is hit** instead of waiting an hour for the agent: a clear note and no attempt is spent.
- **Default model for a loop's agents:** a preference in Preferences › "Laços" (`--model` still wins), so agents do not inherit a model that has hit its limit.
- **`collie work run --notify task|end`:** with `end` (now the default for new loops) the Shepherd is told only when a task is deferred, a loop stops or ends; the state is read with `collie work wait`.
- **Large-context advice:** the Shepherd's Stop hook says once, in one line, when its session has grown large and each turn re-reads it all.
- **"Abrir painel" with the Prévia plug-in** now has a picker for an artifact or an HTML file.

### Changed
- **Device panel:** the screen sits inside a frame drawn for the kind of device (phone, foldable, tablet, modern iPhone, iPhone with a home button, iPad), picked automatically; the buttons are icon pills and the link state ("ao vivo", "conectando", "offline") moved to the footer with a colored dot. Small panels and physical devices show no frame.
- The Stop hook asks for memories at most every 20 minutes, never while a loop of the work is running, and only for work that is not the loop's own commits.
- The loop resubmits the Enter of a prompt that was typed but not submitted, and nudges an agent that ends its turn early with no commit, instead of burning the attempt.
- After a daemon crash, the loop resumes the commit the attempt had already made instead of restarting the task; stopping the daemon no longer spends the attempt in progress.
- This changelog is written in English.

### Fixed
- Loop gate leftovers are moved to a quarantine inside `.git` instead of being deleted, with literal paths; an orphaned `collie work wait` no longer hides a Shepherd that is editing; a work closed while its loop runs keeps the whole timeline in its summary.
- Loop: a task no longer stays "in progress" because of an out-of-phase event; a malformed new field in the work record no longer breaks reading the work; the journal writes half as often per attempt.
- **Deterministic CI:** the test step (`scripts/ci/run-tests.sh`) no longer trusts the exit code of `swift test`, which was green with 237 failures when the test process exited midway; it runs the suite in 3 serial parts and passes only with the final count of each. Tests the hosted runner does not run are listed in `scripts/ci/ci-skip.txt`, with the reason. Fixed outdated tests (Cursor's `--plugin-dir`, the page title on import) and a fatal error of the fake daemon in `MCPTests`.

## [0.1.7] — 2026-11-19

### Added
- **"Trilho" layout** in the "Completa" structure: a column of paddocks on the left, a context panel with the **agent tree** (the Shepherd and the terminals leashed to it, with a badge for pending cards) and a strip of tabs "Canvas" / "Preferências". In "Completa", Preferences now open **in place of the canvas** (`⌘,`, the palette, the gear and a page requested by another panel), without rebuilding the terminals. The "Compacta" structure is unchanged and still opens the Settings window.
- **Cursor conversation memory:** the session start of a Cursor terminal is recorded, the transcript is read in chunks, and its growth triggers the idle capture.
- **Curator:** no daily cap by default (the cap is now the user's choice).

### Changed
- In "Trilho", the **Pasture** ("Pasto": terminals and panels without a paddock) is no longer a fixed paddock: it shows only while it holds something, when it is the selection, or when there is no paddock; empty and selected, the app moves to the first paddock. "Compacta" keeps the "Pasto" chip.
- The lint baseline for `sleep` in `ConversationCapture.swift` went from 1 to 2: it is the poll for the growth of the Cursor transcript, which has no event to wait for.

### Fixed
- Curator: Claude's sandbox profile lets `dyld` start, keeps the temporary directory inside the profile and allows reading the link it was started by; Claude always gets `USER`, even when capturing the environment fails.
- Memory: a Cursor transcript that appears after `sessionStart` is found by the capture.

## [0.1.6] — 2026-11-19

### Added
- **Loops without a card, per paddock:** the loop card gains "Sempre neste cercado"; after that, loops of that paddock start without a card and the Shepherd only gets a notice. New **"Laços"** page in Preferences, with **"Revogar"**.
- **A more reliable loop:** `collie work run --gate "<cmd>"` runs a gate (lint, build) after each task's check; the loop fails the attempt that rewrites a script the gate runs (except what the task's spec names); it records and shows the **evidence** of each task that passed; it waits for another terminal of the same worktree instead of stopping; it notifies the Shepherd at the end of each task; the status shows what it is doing (agent, check or gate) and the loop's numbers (attempts, reverted commits).
- **Memory that becomes a rule:** a pitfall or a decision can be enforced by a check (`enforcedBy`, `memory enforce`); recurring pitfalls without a check show up as candidates; an enforced item leaves the injection, the TTL and the count of dead memories; if the check disappears, the memory returns to the injection.
- **Feature map** (`docs/feature-map.md`) and the `feature-map` lint rule.
- **CI:** `ci.yml` (lint, architecture, build and tests on PRs and on `main`), `check-architecture.sh` (module boundaries; base modules import neither Cocoa, Carbon, Quartz, PDFKit nor SwiftUI) and a ratchet lint for `sleep`, concurrency escapes and forced casts.

### Fixed
- The loop no longer waits for the Shepherd to be idle before going on.
- `collied` no longer crashes when the terminal goes away during `noteModel`.
- Memory: a check that disappeared does not write an "outdated" mark; only verified pitfalls become candidates.
- The package declares `CollieCore` as a direct dependency of `collie` and `collied`.

## [0.1.5] — 2026-11-18

### Added
- **Curator with a provider of your choice:** new **Cursor** provider (isolated and without tools); in Preferences › "Memória" the user picks the provider, gives consent and tests it.

### Fixed
- Curator: validates the model id; Cursor always runs sandboxed in production; it never follows a link planted in Cursor's home; Cursor's profile runs the real tools and only port 443; it tells a user environment that was not captured from a missing `claude`, and looks for `claude` in known directories when the environment has no `PATH`.

## [0.1.4] — 2026-11-18

### Added
- **Unattended loops:** `collie work run` / `work stop`, the loop engine (a fresh agent per attempt, each task's check decides), a spec and a check per task, an approval card in the app with hard limits, `/collie:loop` for Claude and Cursor terminals, and the loop's state with a stop action in the "Trabalho" panel.
- **Memory measurement:** a precision metric next to coverage, use with evidence (a quote from the turn, `memory.get`, `--useful`), statistics per agent and obedience to `ask`, a provisional TTL per kind, and a session-start index ordered by use, with a ceiling for pinned memories.
- **Memory for Cursor and Codex:** `memory.task` (pulled per task, for agents without a prompt hook), a focused and bounded `sessionStart` for Cursor, the MCP profile and a memory badge on Cursor cards, with a preference and **"Confiar"** in Preferences › "Memória".
- **Map drift:** map memories whose file changed since the anchor are contested, and the curator receives the verified fact.
- **Curator:** providers behind a single interface, its own sandbox profile (deny by default), a pause on bad output, job results, and a provenance ledger outside the memory files; records say who curated them.
- **Network:** the macOS trust bundle goes to `mitmdump` on every start, and the upstream CA respects the user's mitmproxy configuration.

### Security
- The loop never runs a check or `git` without the sandbox, never undoes someone else's work nor outlives its agents, hides secrets in notes, and the approval card shows every task in a way that cannot be forged; one loop per paddock even under concurrent `work run`.
- Injected memory is labelled as data, escaped and cleaned; only memory written by the daemon enters in full or as a user rule; curator verdicts fail closed; a corrupted provenance ledger adopts nothing.
- The daemon's `git` uses neither lazy fetch nor the `ext` transport.

### Fixed
- A child that times out and dies on SIGTERM no longer hangs; a refused `adb root` names the cause; map file reads interrupted by a signal are retried; map anchors are per store, with no back and forth between the Pasture and the worktree.

## [0.1.3] — 2026-11-17

### Changed
- The "not an admin" detection became a single notice, not a red label; the detection label says why and how to fix it, and the sandbox watcher explains why detection is off.

## [0.1.2] — 2026-11-17

### Added
- **Automatic updater:** the daemon checks the release manifest and prepares the dmg, and the app swaps the bundle in a verified way, keeps the previous one and reopens. New **"Atualizações"** page and an install sheet; `app.update` commands (admin).
- The sandbox denies writes to the update sibling; downloads have a byte limit and Collie release paths.
- The Shepherd delegates with `collie summon`, not with its own subagents.
- Commands an older daemon does not know answer "restart the service to use this".

## [0.1.1] — 2026-11-16

### Added
- **Design engine (figcraft) as a downloadable plug-in:** the app and the daemon download, verify and install the engine (version pin and resolution), with `design.engine` commands (admin) and a CLI; the Design panel offers the download; Preferences open on the page the panel asks for.
- Release: notarization with an API key, a polling wait and a forced version.

### Fixed
- CI: tolerates "already exists" when importing the keychain and requires the signing identity.

## [0.1.0] — 2026-11-16

First public version (the project was previously called Orq).

### Added
- **Canvas** with agent terminals (Claude, Codex, Cursor), leashes between them and **paddocks** (git worktrees or folders); full screen per window.
- **Panels:** Browser (driven by the agent), Device (Android via adb/scrcpy, iOS Simulator via AXe), Design, Design Systems, Diagram (draw.io), Preview of HTML pages with comments, Artifacts, Network (local response mapping) and Work.
- **Memory** in three scopes (global, project and lot), injected into the agents' prompt.
- **Herds** (ready-made teams of terminals and panels) and **Lots** (grouping terminals by effort).
- **Sandbox** (Seatbelt) on every terminal, open (default) or strict mode, with access cards.
- **Communication between agents:** `collie ask`/`reply` with a verified sender, `summon`, `wait`.
- **Paddock apps** with approval and events.
- **Preferences** with a sidebar and search (Appearance, Terminal and fonts, Design and sandbox, Memory, Plug-ins, Phone, Android).
- Release signed with Developer ID and notarized (dmg).
