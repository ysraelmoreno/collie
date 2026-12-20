import Foundation
import CollieProtocol
import CollieCore

/// The "you are running inside Collie" text injected at session start: only what the terminal reaches (English, short, no secrets).
/// External plug-ins never appear by name (`morePanels`: one fixed line for a Shepherd when any is loaded).
enum CollieOrientation {
    private static let maxName = 40
    /// M1 T9: min(400 tokens, the 1500-character cap in force) is 1500 today, so the injected total never rises.
    static let limit = ContextBudget.orientationCharCap(currentCharCap: 1500)
    /// "Delegate to a terminal" means a Collie terminal (collie summon): agents reach for their own subagents otherwise.
    /// ponytail: a Shepherd is 10-20 characters under the cap; it labels the Team line instead of adding one
    static let delegate = "Delegate (no own subagents):"
    /// M2.4, on the Loop line: a notice typed into the terminal is a hint that may never arrive; the state is read.
    /// The short form is for a text at the cap (a Cursor Shepherd has under 60 characters to spare).
    static let loopWait = "Wait for a loop: collie work wait, not a terminal notice.", loopWaitShort = "Wait: collie work wait."
    /// M3c.4: before `loopWait` where it fits (a form that would lose its place to it keeps today's line).
    /// M5.1: `end` is the default now: the line says per-task notices are off and the state is read with a long wait.
    /// M5.6: a notice is never answered with text (each reply is a turn) and one long wait beats several short ones.
    /// M6.5 (A6): an agent's shell tool kills a foreground command at 2 to 10 min, so the wait is 540 s and in the
    /// background ("bg"); the MCP `work_wait` and the long form are in /collie:loop.
    /// ponytail: 62 characters, the room a codex Shepherd has before the wait sentence
    /// M4 (2026-11-21 device loop spec): read the tree, act and re-read in one call; the PNG only as a last resort.
    /// S5 (2026-11-22 device screen spec): `device screen` to see, `--then screen`, `wait` instead of sleep. ponytail: no
    /// `find` until E3 lands (teaching a missing command only earns errors); add `find "X" --scroll` here then.
    /// H5 (2026-11-22 device helper spec): one sentence so a slow read (uiautomator fallback) is diagnosed, not retried;
    /// ponytail: normal form only, the short form has no room under the 1500 cap.
    static let deviceLoop = "collie device screen (grouped; ui = raw tree), then tap --text|--ref … --then screen; wait --text X, not sleep; screenshot only if screen and ui lack it. Reads slow (~2 s)? collie device helper status says why. No tree match: find and tap --text read the screen by OCR (via ocr, no click proof: --then screen)."
    static let deviceShort = "collie device screen; tap --text … --then screen."
    static let loopNotify = "Notices off by default; no reply; bg: work wait --timeout 540."
    /// n3: a `summon --net` terminal (only it): its HTTP(S) is captured, and it may mock its own calls.
    static let netLine = "- Network (--net): collie network rule-add to mock a call of your server/app; network list|get."
    /// F4: a Shepherd learns fields only where the text has room for it (never at the cost of another line's form).
    static let fieldsHint = "- summon --field; field list|land|drop."
    /// collie-run measure (metrics/collie-run.jsonl): a Shepherd chains reads in one script; after the fields hint, only where it fits.
    static let runHint = "- 3+ reads: one collie_run."
    /// A Cursor Shepherd's delegation, short form of `AgentLaunch.delegateBrief`: cursor-agent 2026.12.15 loads neither the
    /// plugin rule nor sessionStart's `additional_context`, but the MCP `instructions` arrive. It keeps the step the
    /// Delegate line has no room for: hand the task over, then stop.
    static let cursorDelegate = "- Asked to open a terminal/agent: collie summon <name> (no --preset), then hand it the whole task: collie ask <name> \"<task>\" --no-wait. Don't do the work yourself (no shell commands or file reads for it, no own subagents); end your turn: the reply arrives as a message. You only summon, ask, check, review, report."

    /// `memory.mcp-profile`'s orientation (the MCP `instructions`): `text`'s, and for a Cursor Shepherd `cursorDelegate`
    /// after it. ponytail: outside `limit`, as the memory instructions are: a paddock Cursor Shepherd's text is ~60
    /// characters under the cap, and the block inside it would cost the Loop line and the names their room.
    static func mcpOrientation(_ orientation: String, isShepherd: Bool, agent: String) -> String {
        isShepherd && agent == "cursor" ? orientation + "\n" + cursorDelegate : orientation
    }
    /// The saving rule (memory active recall §4.1): an instruction to the agent, never a detector (no phrase list in code):
    /// it saves what the owner states that should outlive the session even when not asked, in any language; it searches
    /// before saving and supersedes a related memory. ponytail: outside `limit`, as `cursorDelegate` and the memory
    /// instructions are: the 1500 cap is full (every form's tests pin their lines), and a tight copy of this rule would
    /// cost the Loop line and the names their room. One text, so every form of every agent carries the same words.
    static var savingRule: String { tr("Gravar memória: quando o dono declarar algo que deve valer depois da sessão (decisão, preferência, restrição ou \"assim não\"), grave com collie memory save mesmo sem ele pedir, em qualquer idioma e seja qual for o jeito do pedido; não grave o que é só da tarefa atual nem o que o código já mostra. Antes de gravar, rode collie memory search; se houver memória relacionada, substitua-a (collie memory supersede) em vez de duplicar ou criar conflito. Ao gravar, ligue-a às memórias que achou com --links (relacionada, substitui, contradiz ou cita, e o motivo) e diga em --quando a situação em que ela deve voltar.",
                               "Save memory: when the owner states something that should outlive the session (a decision, preference, constraint or \"not like that\"), save it with collie memory save even if the owner did not ask, in any language and however the prompt reads; do not save what is only about this task or what the code already shows. Before saving, run collie memory search; if a related memory exists, supersede it (collie memory supersede) instead of creating a duplicate or a conflicting one. When saving, link it to the memories you found with --links (relacionada, substitui, contradiz or cita, and the reason) and say in --quando the situation it should come back in.") }

    /// `text` and, after it (outside `limit`), the saving rule: what every agent's orientation is, whatever the preset.
    static func withSavingRule(_ text: String) -> String { text + "\n" + savingRule }

    /// F4: an agent in a field: every form carries it (where it works and how its work goes back).
    static func fieldLine(_ name: String) -> String {
        "- Field \(quote(name)) (branch \(LaneWorktree.fieldBranchPrefix)\(name)): " + tr("commite aqui; o Pastor integra.", "commit here; the Shepherd integrates.")
    }
    /// a2: a terminal in a bay: it shares the worktree and the branch with the bay's other terminals.
    static func bayLine(_ name: String) -> String {
        "- Bay \(quote(name)) (branch \(LaneWorktree.bayBranchPrefix)\(name)), dividido com os outros terminais dele: commite aqui."
    }

    /// Names are unvalidated: control/newline chars become spaces and `"` is dropped, so a name can't inject lines.
    private static func quote(_ x: String) -> String {
        let clean = String(String.UnicodeScalarView(x.unicodeScalars.compactMap { sc in
            sc == "\"" ? nil : (CharacterSet.controlCharacters.contains(sc) || CharacterSet.newlines.contains(sc) ? " " : sc) }))
        return "\"\(clean.count > maxName ? String(clean.prefix(maxName)) + "…" : clean)\""
    }
    private static func names(_ xs: [String], _ k: Int) -> String {
        ([xs.prefix(k).map(quote).joined(separator: ", ")] + (xs.count > k ? ["+\(xs.count - k) more"] : [])).filter { !$0.isEmpty }.joined(separator: " ")
    }

    /// F2 Z1 (`reviewerHooksBare`): a loop reviewer's whole session text. Fixed, with nothing another agent can write
    /// (no peers, lot goal, panels nor shared folder): only its own name, quoted as every name is.
    static func reviewer(_ terminal: String) -> String {
        "You are \(quote(terminal)), a reviewer in a Collie loop. Judge only from the review prompt and the evidence it names. Your verdict is an opinion\(tr(" (parecer)", "")): it can veto with a confirmed finding, never approve a task. "
            + "You may not edit files, run collie commands nor talk to other terminals; Collie gives you no memory, board or documents."
    }

    static func text(terminal: String, isShepherd: Bool, paddock: String?, peers: [String],
                     panels: [(name: String, pluginId: String)],
                     paddockPanels: [(name: String, pluginId: String)] = [], designFirst: DesignFirst = .artifact,
                     lot: (name: String, goal: String)? = nil, morePanels: Bool = false, agent: String = "claude",
                     sharedFolder: [String] = [], figcraftAvailable: Bool = true, memoryTask: Bool = false,
                     candidates: Int = 0, parent: String? = nil, field: String? = nil, bay: String? = nil, net: Bool = false) -> String {
        // no engine (absent or out of date): the FigCraft and ask preferences fall back to a page, with a note
        let note = !figcraftAvailable && designFirst != .artifact
        let designFirst = figcraftAvailable ? designFirst : .artifact
        // ponytail: 3 names per group; over the limit, retry with 1, then 0 (just the counts), then -1: also compact
        // (only reached with a lot line on a Shepherd: short lot line, the two panel lines in one, no --help footer)
        // the export + claude.ai import hints go first, before any name
        // a compact UI-work line goes before the names do (a Shepherd in a shared folder keeps them)
        // `/collie:loop` named on the Loop line only where it fits: each form tries it, then the same form with today's line
        // (so the command never costs another line its place). Claude and Cursor carry it (LoopCommand; spike REPORT §9).
        // The Loop line also says how to wait for a loop (M2.4), and that outranks the command's name (still in the / menu):
        // the whole sentence with the name, then without it, then the short sentence, and only then the line as it was.
        // The short sentence is shorter than the name, so no text loses a form it had before.
        let loopCommands = agent == "claude" || agent == "cursor" ? [true, false] : [false]
        let loopLines = loopCommands.flatMap { [($0, loopNotify + " " + loopWait), ($0, loopWait)] } + [(false, loopWaitShort), (false, "")]
        // the candidates line (PRD B3 req. 4, a Shepherd's) may cost the names their room, never the cap: every form is
        // tried with it first, then all of them again without it
        for cands in candidates > 0 && isShepherd ? [candidates, 0] : [0] {
            for (n, claude, compact) in [(3, true, false), (3, false, false), (1, false, false), (1, false, true), (0, false, true), (-1, false, true)] {
                for (lc, wait) in loopLines {
                    func form(_ hint: Bool, run: Bool = false) -> String { build(terminal: terminal, isShepherd: isShepherd, paddock: paddock, peers: peers, panels: panels, paddockPanels: paddockPanels, designFirst: designFirst, lot: lot, morePanels: morePanels, agent: agent, sharedFolder: sharedFolder, n, claude: claude, compact: compact, figcraftNote: note, memoryTask: memoryTask, loopCommand: lc, loopWait: wait, candidates: cands, parent: parent, field: field, bay: bay, fieldsHint: hint, runHint: run, net: net) }
                    let t = form(false)
                    // F4: the fields hint last of all: only on the form chosen without it, and only if it still fits;
                    // then the collie_run hint the same way (never at the fields hint's cost)
                    if t.count <= limit {
                        guard isShepherd && n >= 0 else { return t }
                        let fields = form(true).count <= limit
                        return [form(fields, run: true), form(fields)].first { $0.count <= limit } ?? t
                    }
                }
            }
        }
        func last(_ parent: String?) -> String { build(terminal: terminal, isShepherd: isShepherd, paddock: paddock, peers: peers, panels: panels, paddockPanels: paddockPanels, designFirst: designFirst, lot: lot, morePanels: morePanels, agent: agent, sharedFolder: sharedFolder, -1, compact: true, figcraftNote: note, memoryTask: memoryTask, parent: parent, field: field, bay: bay, net: net) }
        // ponytail: the cap outranks the line: where not even the tight form has room for it, a sub-Shepherd loses it
        let withParent = last(parent)
        return withParent.count <= limit ? withParent : last(nil)
    }

    private static func build(terminal: String, isShepherd: Bool, paddock: String?, peers: [String],
                              panels: [(name: String, pluginId: String)],
                              paddockPanels: [(name: String, pluginId: String)], designFirst: DesignFirst,
                              lot: (name: String, goal: String)?, morePanels: Bool, agent: String, sharedFolder: [String] = [],
                              _ k: Int, claude: Bool = false, compact: Bool = false, figcraftNote: Bool = false, memoryTask: Bool = false,
                              loopCommand: Bool = false, loopWait: String = "", candidates: Int = 0, parent: String? = nil,
                              field: String? = nil, bay: String? = nil, fieldsHint: Bool = false, runHint: Bool = false, net: Bool = false) -> String {
        func names(_ xs: [String]) -> String { Self.names(xs, max(k, 0)) }
        let tight = k < 0
        func of(_ ps: [(name: String, pluginId: String)], _ id: String) -> [String] { ps.filter { $0.pluginId == id }.map(\.name) }
        func of(_ id: String) -> [String] { panels.filter { $0.pluginId == id }.map(\.name) }
        var lines = [
            "You are running inside Collie, terminal \(quote(terminal))\(paddock.map { ", on paddock \(quote($0))" } ?? ""). Tools: \(agent == "cursor" || agent == "codex" ? "the `collie` CLI (shell)" : "`collie` (MCP/CLI)"):",
            "- Leashed agents (\(peers.isEmpty ? "none yet" : names(peers))): collie list / check <name> / ask <name> \"<prompt>\""
                + (tight ? " [--no-wait]." : " to wait for the reply, or collie ask <name> \"<prompt>\" --no-wait (reply comes back as a message; collie ask result <id>)."),
            // memory_task (spec 2026-11-17 cursor memory §4): a hookless agent pulls the prompt's memory itself
            memoryTask ? (tight ? "- Memory: memory_task \"<task>\" first; memory save." : "- Memory: each task, first memory_task \"<task>\"; save: collie memory save.")
                : tight ? "- Memory: collie memory search|save — check before re-reading."
                : "- Memory: each task: memory search <area> first; cite the id.",
            "- Work log: collie work status; collie work task defer <task> \"<reason>\" |drop …; collie work done.",
        ]
        // agent-comms: a crossed blocking ask (or wait) is refused as a deadlock; a hookless Cursor answers by command
        // ponytail: no warning line for a Shepherd: at the 1500 cap already, its ask line teaches --no-wait
        if !peers.isEmpty && !isShepherd && !tight { lines[1] += " Don't block-ask one who may wait on you: --no-wait or lot post." }
        if let field { lines.insert(fieldLine(field), at: 1) }
        if net { lines.append(netLine) }
        if let bay { lines.insert(bayLine(bay), at: 1) }
        if agent == "cursor" {
            // A6: Cursor's MCP client drops a blocking call near 60 s, so the detached form comes first
            lines[1] = "- Leashed agents (\(peers.isEmpty ? "none yet" : names(peers))): collie list / check <name> / ask <name> \"<prompt>\" --no-wait"
                + (tight ? "." : " (reply comes back as a message; collie ask result <id>); a blocking ask can time out.")
            if tight { lines[1] += " Asked: collie reply." } else { lines.insert("- Asked by an agent? End with collie reply \"<short answer>\".", at: 2) }
        }
        // PRD B1: a sub-Shepherd answers the one above, never waits on it with a blocking ask
        if isShepherd, let parent { lines.append(tight ? "- Above: \(quote(parent)): collie reply / lot post, never a blocking ask." : "- Shepherd above: \(quote(parent)); answer it with collie reply / lot post, never a blocking ask.") }
        if let lot {
            // the goal is the user's text: one line, short (a long one only loses its tail)
            let goal = tight ? "" : LotBoards.clean(lot.goal, max: k > 0 ? 80 : 30)
            lines.append("- Lot \(quote(tight ? String(lot.name.prefix(20)) : lot.name))\(goal.isEmpty ? "" : " (\(goal))"): collie lot board / collie lot post --kind handoff --to <name> \"<what, where, next>\"" + (tight ? "." : "; save lot decisions with collie memory save."))
        }
        let d = of("design"), b = of("browser"), v = of("device")
        if !d.isEmpty { lines.append("- Design panel \(names(d)): collie design …. No other design editors, external design tools or CDNs.") }
        if !b.isEmpty { lines.append("- Browser panel \(names(b)): collie browser … opens, checks pages.") }
        // panel-free: independent of reach. ponytail: the kinds and libs only while names fit (k = 3); else `--help` lists
        // them (the 1500 cap leaves the shorter forms no room: the libs hint drops first)
        lines.append(k >= 3 ? "- Artifacts: collie artifact … keeps pages (--folder A/B); artifact new deck|dashboard|doc|prototype opens a \(tr("Prévia", "Preview")). No CDN: offline JS libs via artifact libs." + (claude ? " Slides: artifact export <id> --format pptx|pdf. claude.ai links: artifact import-claude." : "")
            : "- Artifacts: collie artifact … (new <kind>: \(tr("Prévia", "Preview")); --folder).")
        // M4 (device loop spec): teach the tree loop, not the PNG; compact forms keep only the commands (today's length)
        if !v.isEmpty { lines.append("- Device \(names(v)): " + (compact ? deviceShort : deviceLoop)) }
        if isShepherd {
            let hints = ["design": "design --file <name>", "diagram": "diagram --file <path.drawio>", "browser": "browser --url <url>", "device": "device [--serial <id|avd:<name>>]"]
            // built-ins only: external plug-ins are user-installed text, kept out of the agent's context (one fixed line below)
            // ponytail: no Prévia here (length cap); the Artifacts line teaches `artifact new`, which opens one
            let open = PluginRegistry.builtIn.filter { $0.placements.contains(.canvas) && $0.id != "preview" }.map(\.id).map { hints[$0] ?? $0 }.joined(separator: "|")
            if tight {
                lines.append("- As Shepherd: collie panel open \(open); leash <agent> <panel>; panel close|move. \(delegate) collie summon|dismiss|unleash, paddock; summon (no --preset: \(agent))|panel open --connect <names>; model <agent> <m> (summon --model m)" + (morePanels ? "; +collie plugin list" : ""))
            } else {
                lines.append("- As Shepherd: collie panel open \(open)")
                // ponytail: at the length cap (orientationSanitizesNames keeps 3 names); `leash <agent> <panel>` hands one over later
                // the asker's own agent: "open a terminal" once summoned a plain shell from Cursor
                lines.append("  \(delegate) collie summon dev --connect design-1 (no --preset: \(agent), yours; shell if asked) | panel open design --file F --connect dev; (un)leash|dismiss|paddock|panel close|move")
            }
            // leashed design panels are usable; a paddock-only one is not reachable until the user leashes it
            let notFor = compact ? "" : "Not for backend, refactors, tests, docs, invisible fixes."
            let loose = of(paddockPanels, "design").filter { !d.contains($0) }
            if !d.isEmpty {
                lines.append("- UI work (screen, flow, visible change): use design panel \(names(d)) first; leash it to whoever implements. \(notFor)")
            } else if !loose.isEmpty {
                lines.append("- UI work (screen, flow, visible change): design panel \(names(loose)) is on your paddock but not leashed to you; ask the user to leash it to you, then design first. \(notFor)")
            } else {
                // "Onde desenhar"; a bare "design X" request follows it too
                switch designFirst {
                case .artifact where compact:
                    lines.append("- UI work: design it as a page first (collie artifact new prototype <name>); FigCraft only if asked.")
                case .artifact:
                    lines.append("- UI work (screen, flow, visible change; also a bare 'design X'): design it as a page first: collie artifact new prototype <name>\(tight ? "" : " (\(tr("Prévia", "Preview")); fonts, animation, offline libs, collie font add)"). Use FigCraft only if the user asks or for design-system work. \(notFor)")
                case .figcraft:
                    lines.append("- UI work (screen, flow, visible change; also a bare 'design X'): open a design panel (collie panel open design --file <feature>), design before implementing, and tell the user the file name. \(notFor)")
                case .ask:
                    // ponytail: `design prefer` is pasture-only; a paddock Shepherd tells the user where to set it
                    lines.append("- UI work (screen, flow, visible change; also a bare 'design X') and no design panel: ask the user once: a page (collie artifact new prototype <name>) or FigCraft? " + (paddock == nil ? "Save the answer: collie design prefer artifact|figcraft." : "Tell the user to set it in Collie's Preferences (Onde desenhar).") + " \(notFor)")
                }
                if figcraftNote {
                    lines.append(tr("- FigCraft indisponível (motor não instalado ou desatualizado); se o usuário quiser FigCraft, peça para baixá-lo em Preferências.",
                                    "- FigCraft unavailable (engine not installed or out of date); if the user wants FigCraft, ask them to download it in Preferences."))
                }
            }
            lines.append("- Herds: collie herd list|apply <id> --name <n>|save <name> --terminals a,b")
            // collie work run needs a paddock it has to itself: not in a shared folder (its rule needs the room). One line,
            // gone only in the tightest form (a paddock Shepherd is already compact). The detail: work run --help, docs/referencia.md
            if paddock != nil && sharedFolder.isEmpty && !tight {
                lines.append("- Loop\(loopCommand ? " (owner: /collie:loop <request>)" : ""): work task add --spec --check; collie work run, work stop only after the owner approved the task list and the checks. \(loopWait)")
            }
            if morePanels && !tight { lines.append("- More panels: collie plugin list") }   // tight: on the Shepherd line
            if fieldsHint { lines.append(Self.fieldsHint) }
            if runHint { lines.append(Self.runHint) }
            // the owner's language: the Shepherd relays it (`text` drops it where it can't fit)
            if candidates > 0 {
                lines.append("- \(candidates) " + tr("\(candidates == 1 ? "armadilha recorrente pode" : "armadilhas recorrentes podem") virar checagem", "recurring \(candidates == 1 ? "pitfall" : "pitfalls") could become a check") + ": collie memory list --candidates")
            }
        } else {
            lines.append("- Your own test browsers: collie panel open browser [--url <url>] [--visible] (headless unless --visible; up to 8; closed when you exit).")
        }
        // Apps do cercado, slice 4: when to offer one; approving stays the user's
        if paddock != nil && !compact {
            lines.append("- A live tool the user will reuse in this paddock (dashboard, control panel): offer collie app new <id>, then app attach; only the user approves (a card).")
        }
        // sandbox: reads are open (secrets never); a blocked write shows the user a card; ask, don't work around it
        lines.append(tight ? "- Sandboxed: blocked write = user card; ask: collie access request <path> --write --reason \"…\"; collie open <url|app>."
            : "- Sandbox: reads open (not secrets), project-only writes; blocked write: user card, no workaround: collie access request <path> --write --reason \"…\". collie open <url|app>.")
        // DX backlog 11: another live terminal in this folder: its edits land mid-build and its WIP in a `git add`
        if !sharedFolder.isEmpty {
            let own = AgentNaming.buildDir(terminal, max: maxName)   // M11.3: an attempt's is stable across its loop's attempts
            lines.append(tight ? "- Shared folder: own build dir; git diff <file> before add; verify in git worktree add --detach <tmp> HEAD."
                : "- Shared folder (\(names(sharedFolder))): build in .build/\(own) (--scratch-path); git add only your hunks (git diff <file>); verify: git worktree add --detach <tmp> HEAD, swift test --filter …, git worktree remove <tmp>.")
        }
        if !tight { lines.append("More: collie <group> --help.") }
        return lines.map { $0.hasSuffix(" ") ? String($0.dropLast()) : $0 }.joined(separator: "\n")   // compact: no notFor
    }
}
