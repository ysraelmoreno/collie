import SwiftUI
import CollieCore
import CollieProtocol
import ColliePlugins
import CollieTheme

struct FabWizardView: View {
    let cwd: String
    let onClose: (_ savedId: String?) -> Void

    @StateObject private var model: FabWizardModel
    @StateObject private var herds: HerdsModel
    @State private var editor: HerdEditorModel?
    @State private var teamLane = ""
    @State private var opened: String?
    /// The describe panel as the right column (on the start screen it is part of the screen).
    @State private var describing = false

    init(cwd: String, existing: [String], call: @escaping PanelHostContext.Call, onClose: @escaping (_ savedId: String?) -> Void) {
        self.cwd = cwd; self.onClose = onClose
        _model = StateObject(wrappedValue: FabWizardModel(cwd: cwd, existing: existing, call: call))
        _herds = StateObject(wrappedValue: HerdsModel(call: call, nodeName: { _ in nil }))
    }

    var body: some View {
        ZStack {
            if let editor {
                HerdEditorView(model: editor) { saved in closeTeam(editor, saved: saved) }.id(ObjectIdentifier(editor))
            } else {
                wizard
            }
        }
        .task {
            await herds.refresh(cwd: cwd)
            model.setHerdChoices(herds.items.map(\.herdID))
        }
        .onChange(of: model.savedId) { _, id in if let id { onClose(id) } }
    }

    private func closeTeam(_ closing: HerdEditorModel, saved: Bool) {
        let name = closing.doc.name
        let lane = teamLane
        editor = nil
        guard saved else { return }
        Task { await model.selectCreatedHerd(named: name, in: lane, herds: herds) }
    }

    private func createTeam(in lane: String) {
        teamLane = lane
        editor = herds.editor(nil, cwd: cwd)
    }

    private var wizard: some View {
        VStack(spacing: 0) {
            PanelHeader(tr("Nova fábrica", "New factory"), subtitle: tr("assistente em 4 telas", "4-screen assistant"))
            HStack(alignment: .top, spacing: 0) {
                rail.frame(width: 200)
                    .overlay(alignment: .trailing) { Rectangle().fill(Color.collieBorder).frame(width: 1) }
                VStack(alignment: .leading, spacing: 10) {
                    Text(verbatim: "\(model.screen.rawValue + 1). \(model.screen.title)").font(.collieUI(18, .semibold)).foregroundStyle(Color.collieText)
                    Text(model.screen.hint).font(.collieUI(13)).foregroundStyle(Color.collieMuted).fixedSize(horizontal: false, vertical: true)
                    ScrollView {
                        screenBody.padding(.trailing, 8).frame(maxWidth: .infinity, alignment: .leading)
                    }
                }
                .padding(16).frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                Group {
                    if describing && model.screen != .start {
                        ScrollView { FabDraftPanel(model: model, onCreateHerd: createDraftTeam).padding(10) }
                    } else {
                        flow
                    }
                }
                .frame(width: 300)
                .overlay(alignment: .leading) { Rectangle().fill(Color.collieBorder).frame(width: 1) }
            }
            footer
        }
        .frame(width: 1040, height: 680).background(Color.collieSurface)
    }

    private var rail: some View {
        VStack(alignment: .leading, spacing: 6) {
            ForEach(FabWizardScreen.allCases, id: \.rawValue) { s in
                Button { model.go(to: s) } label: {
                    HStack(spacing: 8) {
                        Text(verbatim: s.rawValue < model.screen.rawValue ? "✔" : String(s.rawValue + 1))
                            .font(.collieMono(12, .medium)).frame(width: 20)
                        Text(s.title).font(.collieUI(13)).lineLimit(2).multilineTextAlignment(.leading)
                        Spacer(minLength: 0)
                    }
                    .foregroundStyle(s == model.screen ? Color.collieText : Color.collieMuted)
                    .padding(.horizontal, 10).padding(.vertical, 8)
                    .background(RoundedRectangle(cornerRadius: 8).fill(s == model.screen ? Color.collieRaised : .clear))
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            }
            Spacer()
        }
        .padding(12)
    }

    private var footer: some View {
        VStack(spacing: 0) {
            Rectangle().fill(Color.collieBorder).frame(height: 1)
            HStack(spacing: 8) {
                Text(verbatim: model.error.map { FabText.shown($0) } ?? "").font(.collieUI(12)).foregroundStyle(Color.collieDanger)
                    .lineLimit(2).textSelection(.enabled)
                Spacer()
                if model.screen != .start {
                    Button(describing ? tr("Ver o fluxo", "Show the flow") : tr("Descrever", "Describe")) { describing.toggle() }
                        .disabled(model.saving)
                }
                Button(tr("Fechar assistente", "Close assistant")) { onClose(nil) }.keyboardShortcut(.cancelAction).disabled(model.saving)
                if model.screen != .start {
                    Button(tr("Voltar", "Back")) { model.back() }.disabled(model.saving)
                }
                if model.screen == .limits {
                    Button(model.saving ? tr("Salvando…", "Saving…") : tr("Salvar e abrir", "Save and open")) { Task { await model.saveAndOpen() } }
                        .buttonStyle(CollieButtonStyle(.primary)).disabled(!model.canSave)
                } else {
                    Button(tr("Próximo", "Next")) { model.next() }.buttonStyle(CollieButtonStyle(.primary)).disabled(!model.canNext)
                }
            }
            .buttonStyle(CollieButtonStyle(.secondary)).padding(.horizontal, 20).padding(.vertical, 12)
        }
    }

    @ViewBuilder private var screenBody: some View {
        switch model.screen {
        case .start: startScreen
        case .source: sourceScreen
        case .stages: stagesScreen
        case .limits: limitsScreen
        }
    }

    private func caption(_ title: String) -> some View {
        Text(title.uppercased()).font(.collieMono(11)).kerning(1.2).foregroundStyle(Color.collieMuted).accessibilityAddTraits(.isHeader)
    }

    private func note(_ text: String, danger: Bool = false) -> some View {
        Text(verbatim: text).font(.collieUI(12)).foregroundStyle(danger ? Color.collieDanger : Color.collieMuted)
            .fixedSize(horizontal: false, vertical: true)
    }

    // MARK: 1. start

    /// The herd a draft names and the project lacks: the team editor opens for the first lane that uses it.
    private func createDraftTeam(_ herd: String) {
        guard let lane = model.doc.lanes.first(where: { $0.herd == herd }) else { return }
        createTeam(in: lane.id)
    }

    private var startScreen: some View {
        VStack(alignment: .leading, spacing: 12) {
            FabDraftPanel(model: model, onCreateHerd: createDraftTeam)
            caption(tr("Ou comece de um modelo", "Or start from a template"))
            WizardField(tr("Nome da fábrica", "Factory name"), initial: model.name, placeholder: tr("ex.: Fábrica de features", "e.g. Feature factory")) { model.setName($0) }
                .id("name-\(model.revision)")
            caption(tr("Modelo", "Template"))
            HStack(alignment: .top, spacing: 10) {
                ForEach(FabWizardTemplate.allCases, id: \.rawValue) { t in
                    ChoiceCard(t.title, subtitle: t.detail, selected: model.template == t, action: { model.choose(t) }) { EmptyView() }
                }
            }
            note(tr("O modelo vem com valores de exemplo (times, comandos, critérios). Troque pelos seus nas próximas telas.",
                    "The template comes with example values (teams, commands, criteria). Replace them with yours in the next screens."))
        }
    }

    // MARK: 2. source

    private var sourceScreen: some View {
        let s = model.source
        return VStack(alignment: .leading, spacing: 12) {
            HStack(alignment: .top, spacing: 10) {
                ForEach(FabWizardProvider.allCases, id: \.rawValue) { p in
                    ChoiceCard(p.title, subtitle: p.detail, selected: s.provider == p.rawValue, action: { model.setProvider(p) }) { EmptyView() }
                }
            }
            if s.provider == "mcp" {
                WizardField(tr("Servidor MCP (do .mcp.json do projeto)", "MCP server (from the project's .mcp.json)"), initial: s.server,
                            placeholder: tr("ex.: linear", "e.g. linear")) { model.setServer($0) }
                    .id("server-\(model.revision)")
            }
            if s.provider == "command" {
                WizardField(tr("Comando que descreve o sistema (descoberta)", "Command that describes the system (discovery)"), initial: s.discover,
                            placeholder: "./tasks.sh discover", mono: true) { model.setDiscoverCommand($0) }
                    .id("discover-\(model.revision)")
            }
            WizardField(tr("Quais tarefas entram (filtro, na sintaxe do sistema)", "Which tasks come in (filter, in the system's syntax)"), initial: s.query,
                        placeholder: "label:ready-for-dev", mono: true) { model.setQuery($0) }
                .id("query-\(model.revision)")
            WizardField(tr("Quem pode criar tarefas para a fábrica (separe por vírgula)", "Who can create tasks for the factory (comma separated)"),
                        initial: s.authors.joined(separator: ", "), placeholder: tr("ex.: maria, joao", "e.g. maria, joao")) { model.setAuthors($0) }
                .id("authors-\(model.revision)")
            if s.authors.isEmpty {
                Toggle(tr("Aceitar de qualquer autor (sem filtro)", "Accept from any author (no filter)"),
                       isOn: Binding(get: { s.unverified }, set: { model.setUnverified($0) }))
                    .toggleStyle(.checkbox).font(.collieUI(13)).foregroundStyle(Color.collieText)
                note(tr("Sem isso, qualquer pessoa que escreva no sistema alimenta a fábrica.",
                        "Without this, anyone who writes to the system feeds the factory."), danger: true)
            } else {
                note(tr("Tarefas de outras pessoas são ignoradas.", "Tasks from other people are ignored."))
            }
            HStack(spacing: 8) {
                Button(model.discovering ? tr("Descobrindo…", "Discovering…") : tr("Descobrir", "Discover")) { Task { await model.discover() } }
                    .buttonStyle(CollieButtonStyle(.secondary)).disabled(model.discovering)
                note(tr("Pergunta ao sistema quais status e rótulos existem, para sugerir nomes e avisar se você errar um.",
                        "Asks the system which statuses and labels exist, to suggest names and warn you about a typo."))
            }
            if let d = model.discovery, d.provider == s.provider {
                discovered(d)
            }
            note(tr("O texto das tarefas chega ao agente como arquivo (dado), nunca como instrução.",
                    "The task text reaches the agent as a file (data), never as an instruction."))
        }
    }

    private func discovered(_ d: FabWizardDiscovery) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            if !d.statuses.isEmpty {
                note(tr("Status e rótulos: ", "Statuses and labels: ") + d.statuses.prefix(20).map { FabText.shown($0, max: 40) }.joined(separator: ", "))
            }
            if !d.tools.isEmpty {
                note(tr("Ferramentas: ", "Tools: ") + d.tools.prefix(20).map { FabText.shown($0, max: 40) }.joined(separator: ", "))
            }
            if !d.fields.isEmpty {
                note(tr("Campos: ", "Fields: ") + d.fields.prefix(20).map { FabText.shown($0, max: 40) }.joined(separator: ", "))
            }
            if !d.suggested.isEmpty {
                let pairs: [String] = d.suggested.sorted { $0.key < $1.key }
                    .map { "\(FabText.shown($0.key, max: 20)) → \(FabText.shown($0.value, max: 40))" }
                note(tr("Sugestão: ", "Suggested: ") + pairs.joined(separator: ", "))
            }
        }
        .padding(10).frame(maxWidth: .infinity, alignment: .leading).collieCard()
    }

    // MARK: 3. stages

    @ViewBuilder private var stagesScreen: some View {
        if model.needsEditor {
            VStack(alignment: .leading, spacing: 10) {
                note(tr("Este fluxo tem ramificações; o assistente só edita fluxos em sequência. Salve e abra o fluxo para mexer nele no editor visual.",
                        "This flow branches; the assistant only edits sequential flows. Save it and open it to change it in the visual editor."),
                     danger: true)
                Button(model.saving ? tr("Salvando…", "Saving…") : tr("Salvar e abrir", "Save and open")) { Task { await model.saveAndOpen() } }
                    .buttonStyle(CollieButtonStyle(.secondary)).disabled(!model.canSave)
            }
        } else {
            VStack(alignment: .leading, spacing: 12) {
                let s = model.source
                let entry = FabText.shown(s.query.isEmpty ? s.provider : "\(s.provider) · \(s.query)", max: 80)
                Text(verbatim: tr("Entrada: \(entry)", "Intake: \(entry)"))
                    .font(.collieMono(12)).foregroundStyle(Color.collieSecondary)
                note(tr("As tarefas entram por aqui e passam pelas etapas na ordem. Dentro de uma etapa, as ações também rodam em ordem; uma conferência pode devolver para uma ação anterior.",
                        "Tasks come in here and go through the stages in order. Inside a stage, actions also run in order; a check can send back to an earlier action."))
                ForEach(model.stages, id: \.id) { stageCard($0) }
                CollieButton(tr("Adicionar etapa", "Add stage"), icon: .new) { model.addStage() }
            }
        }
    }

    private func stageCard(_ lane: FabLane) -> some View {
        let id = lane.id
        return VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .bottom, spacing: 10) {
                WizardField(tr("Nome da etapa (Enter)", "Stage name (Enter)"), initial: id, commitOnly: true) { model.renameStage(id, to: $0) }
                    .id("lane-\(id)-\(model.revision)")
                WizardField(tr("Time que trabalha aqui", "Team working here"), initial: lane.herd, placeholder: tr("escolha ou crie", "pick or create"),
                            choices: model.herdChoices) { model.setLane(.herd, $0, of: id) }
                    .id("herd-\(id)-\(model.revision)")
                WizardField(tr("Ao mesmo tempo", "At once"), initial: String(lane.wip)) { model.setLane(.wip, $0, of: id) }
                    .id("wip-\(id)-\(model.revision)").frame(width: 90)
            }
            HStack(spacing: 8) {
                CollieButton(tr("Criar time", "Create team"), icon: .new) { createTeam(in: id) }
                CollieIconButton(.moveUp, help: tr("Subir etapa", "Move stage up"), kind: .secondary) { model.moveStage(id, by: -1) }
                CollieIconButton(.moveDown, help: tr("Descer etapa", "Move stage down"), kind: .secondary) { model.moveStage(id, by: 1) }
                Button(tr("Remover etapa", "Remove stage")) { model.removeStage(id) }
            }
            .buttonStyle(CollieButtonStyle(.secondary))
            note(tr("Time = o conjunto de terminais (herd) que executa. Se há mais tarefas que o limite, as outras esperam na fila desta etapa.",
                    "Team = the set of terminals (herd) that runs it. If there are more tasks than the limit, the others wait in this stage's queue."))
            caption(tr("O que acontece nesta etapa, em ordem", "What happens in this stage, in order"))
            let acts = model.actions(in: id)
            if acts.isEmpty { note(tr("Nenhuma ação ainda. Adicione abaixo.", "No action yet. Add one below.")) }
            ForEach(acts, id: \.id) { actionCard($0) }
            Menu(tr("+ Adicionar ação…", "+ Add action…")) {
                ForEach(FabWizardModel.addable, id: \.rawValue) { k in
                    if model.canAdd(k) {
                        Button(FabWizardModel.addTitle(k)) { opened = model.addAction(k, in: id) }
                    }
                }
            }
            .fixedSize()
            DisclosureGroup(tr("Avisar a fonte do andamento (opcional)", "Tell the source about progress (optional)")) {
                HStack(alignment: .top, spacing: 8) {
                    statusField(tr("Ao entrar, marcar como", "On enter, mark as"), .enter, id)
                    statusField(tr("Ao passar, marcar como", "On pass, mark as"), .done, id)
                    statusField(tr("Ao falhar, marcar como", "On fail, mark as"), .fail, id)
                }
                note(tr("Quem muda o status na fonte é o Collie, nunca o agente. Os nomes são os do seu sistema.",
                        "Collie changes the status at the source, never the agent. The names are those of your system."))
            }
            .font(.collieUI(12)).foregroundStyle(Color.collieMuted)
        }
        .padding(12).frame(maxWidth: .infinity, alignment: .leading).collieCard()
    }

    private func statusField(_ label: String, _ f: FabWizardLaneField, _ lane: String) -> some View {
        WizardField(label, initial: model.laneValue(f, of: lane), choices: model.statusSuggestions) { model.setLane(f, $0, of: lane) }
            .id("status-\(lane)-\(label)-\(model.revision)")
    }

    private func actionCard(_ s: FabStep) -> some View {
        let id = s.id
        let open = opened == id
        let shape = RoundedRectangle(cornerRadius: 10)
        return VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                CollieTag(FabWizardModel.kindLabel(s.kind), tone: tone(s.kind))
                Text(verbatim: FabText.shown(id, max: 40)).font(.collieMono(12, .medium)).foregroundStyle(Color.collieText)
                Text(verbatim: model.sentence(of: id)).font(.collieUI(12)).foregroundStyle(Color.collieMuted).lineLimit(1)
                Spacer(minLength: 0)
                if let back = model.backEdge(of: id) { Text(verbatim: back).font(.collieMono(11)).foregroundStyle(Color.collieAttention) }
                Button("↑") { model.moveAction(id, by: -1) }.help(tr("subir", "move up"))
                Button("↓") { model.moveAction(id, by: 1) }.help(tr("descer", "move down"))
                Button("✕") { model.removeAction(id); if open { opened = nil } }.help(tr("remover", "remove"))
            }
            .buttonStyle(CollieButtonStyle(.quiet))
            .contentShape(Rectangle())
            .onTapGesture { opened = open ? nil : id }
            if open { actionBody(s) }
        }
        .padding(10).frame(maxWidth: .infinity, alignment: .leading)
        .background(shape.fill(open ? Color.collieRaised : .clear))
        .overlay(shape.strokeBorder(Color.collieBorder, lineWidth: 1))
    }

    private func tone(_ kind: FabStepKind) -> CollieTag.Tone {
        switch kind {
        case .source: return .neutral
        case .task, .expand: return .accent
        case .decide, .review: return .secondary
        case .human: return .attention
        case .land: return .danger
        }
    }

    private func actionField(_ label: String, _ f: FabWizardField, _ id: String, placeholder: String = "", lines: Int = 1) -> some View {
        WizardField(label, initial: model.value(f, of: id), placeholder: placeholder, lines: lines) { model.set(f, $0, of: id) }
            .id("\(id)-\(String(describing: f))-\(model.revision)")
    }

    @ViewBuilder private func actionBody(_ s: FabStep) -> some View {
        let id = s.id
        VStack(alignment: .leading, spacing: 8) {
            WizardField(tr("Nome desta ação (Enter)", "This action's name (Enter)"), initial: id, commitOnly: true) { new in
                model.renameAction(id, to: new)
                if opened == id { opened = new }
            }
            .id("name-\(id)-\(model.revision)")
            switch s.kind {
            case .task:
                actionField(tr("Quem faz (agente)", "Who does it (agent)"), .agent, id, placeholder: "claude, codex, backend")
                actionField(tr("O que fazer (texto ou arquivo .md)", "What to do (text or .md file)"), .spec, id,
                            placeholder: tr("descreva a tarefa para o agente", "describe the task for the agent"), lines: 3)
                actionField(tr("Comando que prova que ficou pronto (opcional)", "Command that proves it is done (optional)"), .check, id,
                            placeholder: "swift test --filter Pay")
                DisclosureGroup(tr("Mais opções (escopo, arquivo de resultado, delegação)", "More options (scope, result file, delegation)")) {
                    VStack(alignment: .leading, spacing: 8) {
                        actionField(tr("Pastas que ele pode alterar", "Folders it may change"), .scope, id, placeholder: "services/**")
                        actionField(tr("Escreve arquivo(s) de resultado (aceita curinga)", "Writes result file(s) (wildcards allowed)"), .produces, id,
                                    placeholder: "plan.json")
                        delegation(id)
                    }
                }
                .font(.collieUI(12)).foregroundStyle(Color.collieMuted)
            case .expand:
                actionField(tr("Arquivo(s) do plano (JSON; aceita curinga)", "Plan file(s) (JSON; wildcards allowed)"), .from, id, placeholder: "plan.json")
                actionField(tr("Quem executa cada subtarefa (agente)", "Who runs each subtask (agent)"), .agent, id)
                actionField(tr("No máximo quantas subtarefas (vazio = sem limite)", "At most how many subtasks (empty = no limit)"), .max, id, placeholder: tr("sem limite", "no limit"))
                DisclosureGroup(tr("Delegação de cada subtarefa", "Delegation of each subtask")) { delegation(id) }
                    .font(.collieUI(12)).foregroundStyle(Color.collieMuted)
                note(tr("O agente anterior escreve o plano; o Collie valida e cria uma tarefa para cada item, no escopo desta ação. Se nenhum arquivo combinar, a ação falha.",
                        "The previous agent writes the plan; Collie validates it and creates a task for each item, within this action's scope. If no file matches, the action fails."))
            case .decide:
                actionField(tr("Comando que precisa passar (opcional)", "Command that must pass (optional)"), .check, id, placeholder: "scripts/ci/check-architecture.sh")
                actionField(tr("Critério em texto (opcional)", "Text criterion (optional)"), .criterion, id,
                            placeholder: tr("ex.: o diff não mexe em autenticação e toda função nova tem teste", "e.g. the diff does not touch authentication and every new function has a test"),
                            lines: 3)
                note(tr("Se preencher os dois, os dois precisam passar. O critério é julgado por um agente independente, só de leitura.",
                        "If you fill in both, both must pass. The criterion is judged by an independent, read-only agent."))
                failSection(id)
            case .review:
                actionField(tr("Perfil do revisor", "Reviewer profile"), .persona, id, placeholder: "security")
                actionField(tr("Rodadas (até não haver problema grave)", "Rounds (until no major problem)"), .rounds, id)
                failSection(id)
            case .human:
                note(tr("A fábrica espera você aprovar no cartão de Allow. Reprovando, o item vai para o humano.",
                        "The factory waits for you to approve on the Allow card. If you deny, the item goes to a human."))
            case .land(let mode):
                FabLandModePicker(mode: mode) { model.setLandMode($0, of: id) }
            case .source:
                EmptyView()
            }
        }
    }

    private func delegation(_ id: String) -> some View {
        HStack(alignment: .top, spacing: 8) {
            actionField(tr("Pode delegar a quantos workers? (vazio = não, * = sem limite)", "Delegate to how many workers? (empty = no, * = no limit)"), .workers, id)
            actionField(tr("Agentes permitidos aos workers", "Agents allowed to workers"), .delegateAgents, id, placeholder: "sonnet, haiku")
        }
    }

    private func failSection(_ id: String) -> some View {
        let goto = model.failGoto(of: id)
        return VStack(alignment: .leading, spacing: 6) {
            caption(tr("Se não passar", "If it fails"))
            Picker(tr("Se não passar", "If it fails"), selection: Binding(get: { goto ?? "" }, set: { model.setFailGoto($0.isEmpty ? nil : $0, of: id) })) {
                Text(tr("chamar você (aprovação humana)", "call you (human approval)")).tag("")
                ForEach(model.failTargets(for: id), id: \.self) { target in
                    Text(verbatim: tr("voltar para \(FabText.shown(target, max: 40))", "go back to \(FabText.shown(target, max: 40))")).tag(target)
                }
            }
            .labelsHidden().fixedSize()
            if goto != nil {
                HStack(alignment: .bottom, spacing: 8) {
                    WizardField(tr("Quantas vezes pode voltar (vazio = sem limite)", "How many times it can go back (empty = no limit)"),
                                initial: model.failMax(of: id), placeholder: tr("sem limite", "no limit")) { model.setFailMax($0, of: id) }
                        .id("failmax-\(id)-\(model.revision)")
                    Picker(tr("Depois disso", "After that"), selection: Binding(get: { model.failThen(of: id) }, set: { model.setFailThen($0, of: id) })) {
                        Text(tr("chamar você", "call you")).tag(FabThen.human)
                        Text(tr("adiar o item", "defer the item")).tag(FabThen.defer)
                        Text(tr("parar o item", "stop the item")).tag(FabThen.stop)
                    }
                    .fixedSize()
                }
            }
        }
    }

    // MARK: 4. limits

    private var limitsScreen: some View {
        let s = model.source
        return VStack(alignment: .leading, spacing: 12) {
            VStack(alignment: .leading, spacing: 4) {
                let from = FabText.shown(s.provider, max: 30)
                let filter: String = s.query.isEmpty ? "" : " (\(FabText.shown(s.query, max: 60)))"
                Text(verbatim: tr("Pega tarefas de \(from)\(filter) e fica ligada até você desligar.",
                                  "Pulls tasks from \(from)\(filter) and stays on until you turn it off."))
                    .font(.collieUI(13)).foregroundStyle(Color.collieText)
                ForEach(model.stages, id: \.id) { lane in
                    let acts: String = model.actions(in: lane.id).map { FabText.shown($0.id, max: 30) }.joined(separator: " → ")
                    let name = FabText.shown(lane.id, max: 30)
                    let team: String = lane.herd.isEmpty ? tr("(sem time)", "(no team)") : FabText.shown(lane.herd, max: 40)
                    let list: String = acts.isEmpty ? tr("sem ações", "no actions") : acts
                    Text(verbatim: tr("\(name): time \(team), \(lane.wip) ao mesmo tempo: \(list)",
                                      "\(name): team \(team), \(lane.wip) at once: \(list)"))
                        .font(.collieUI(13)).foregroundStyle(Color.collieTextSecondary).fixedSize(horizontal: false, vertical: true)
                }
                if let n = model.worstCaseTerminals {
                    Text(verbatim: tr("No pior caso, \(n) terminais ao mesmo tempo.", "In the worst case, \(n) terminals at once."))
                        .font(.collieUI(13)).foregroundStyle(Color.collieTextSecondary)
                } else {
                    Text(verbatim: tr("No pior caso, sem teto de terminais (há delegação sem limite).", "In the worst case, no terminal ceiling (there is unlimited delegation)."))
                        .font(.collieUI(13, .semibold)).foregroundStyle(Color.collieDanger)
                }
            }
            caption(tr("Limites (todos opcionais; apague para ficar sem limite)", "Limits (all optional; clear to leave unlimited)"))
            HStack(alignment: .top, spacing: 10) {
                budgetField(tr("Tentativas por tarefa", "Attempts per task"), .attempts)
                budgetField(tr("Minutos por tarefa", "Minutes per task"), .minutes)
            }
            HStack(alignment: .top, spacing: 10) {
                budgetField(tr("Tokens por tarefa", "Tokens per task"), .tokens)
                budgetField(tr("Gasto por dia (ex.: 40M)", "Spend per day (e.g. 40M)"), .daily)
            }
            note(tr("Sem limite, um laço pode rodar até passar e a fábrica gasta até você desligar; o cartão de Allow mostra isso em destaque.",
                    "With no limit, a loop can run until it passes and the factory spends until you turn it off; the Allow card shows this prominently."))
            if model.hasErrors {
                note(tr("Há erros que impedem salvar; veja os avisos à direita.", "There are errors that prevent saving; see the warnings on the right."), danger: true)
            } else {
                note(tr("✔ Nada impede de salvar. A fábrica só liga com o seu Allow, na tela da fábrica.", "✔ Nothing prevents saving. The factory only starts with your Allow, on the factory screen."))
            }
        }
    }

    private func budgetField(_ label: String, _ f: FabWizardBudgetField) -> some View {
        WizardField(label, initial: model.budgetValue(f), placeholder: tr("sem limite", "no limit")) { model.setBudget(f, $0) }
            .id("budget-\(String(describing: f))-\(model.revision)")
    }

    // MARK: flow + warnings

    private var flow: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 8) {
                caption(tr("Seu fluxo", "Your flow"))
                let s = model.source
                let entry = FabText.shown(s.query.isEmpty ? s.provider : "\(s.provider) · \(s.query)", max: 60)
                Text(verbatim: tr("Entrada: \(entry)", "Intake: \(entry)"))
                    .font(.collieMono(12)).foregroundStyle(Color.collieSecondary)
                ForEach(model.stages, id: \.id) { lane in
                    VStack(alignment: .leading, spacing: 4) {
                        Text(verbatim: "↓ \(FabText.shown(lane.id, max: 30))").font(.collieMono(12, .medium)).foregroundStyle(Color.collieText)
                        let team: String = lane.herd.isEmpty ? tr("sem time", "no team") : FabText.shown(lane.herd, max: 30)
                        Text(verbatim: tr("\(team) · \(lane.wip) ao mesmo tempo", "\(team) · \(lane.wip) at once"))
                            .font(.collieMono(11)).foregroundStyle(Color.collieMuted)
                        ForEach(model.actions(in: lane.id), id: \.id) { a in
                            HStack(spacing: 6) {
                                CollieTag(FabWizardModel.kindLabel(a.kind), tone: tone(a.kind))
                                Text(verbatim: FabText.shown(a.id, max: 24)).font(.collieMono(11)).foregroundStyle(Color.collieText).lineLimit(1)
                                Spacer(minLength: 0)
                                if let back = model.backEdge(of: a.id) { Text(verbatim: back).font(.collieMono(10)).foregroundStyle(Color.collieAttention).lineLimit(1) }
                            }
                        }
                    }
                    .padding(8).frame(maxWidth: .infinity, alignment: .leading).collieCard()
                }
                caption(tr("Avisos", "Warnings"))
                let issues = model.issues
                if issues.isEmpty { Text(tr("✔ nenhum aviso", "✔ no warnings")).font(.collieMono(11)).foregroundStyle(Color.collieMuted) }
                ForEach(Array(issues.enumerated()), id: \.offset) { _, i in
                    let color = i.level == .error ? Color.collieDanger : Color.collieAttention
                    HStack(alignment: .firstTextBaseline, spacing: 6) {
                        Text(verbatim: i.level == .error ? "✖" : "▲").foregroundStyle(color)
                        Text(verbatim: FabText.shown(i.message)).foregroundStyle(color).fixedSize(horizontal: false, vertical: true)
                    }
                    .font(.collieMono(11)).accessibilityElement(children: .combine)
                }
            }
            .padding(14).frame(maxWidth: .infinity, alignment: .leading)
        }
    }
}

private struct WizardField: View {
    let label: String
    let placeholder: String
    let lines: Int
    let mono: Bool
    let choices: [String]
    let commitOnly: Bool
    let onChange: (String) -> Void
    @State private var text: String

    init(_ label: String, initial: String, placeholder: String = "", lines: Int = 1, mono: Bool = false,
         choices: [String] = [], commitOnly: Bool = false, onChange: @escaping (String) -> Void) {
        self.label = label; self.placeholder = placeholder; self.lines = lines; self.mono = mono
        self.choices = choices; self.commitOnly = commitOnly; self.onChange = onChange
        _text = State(initialValue: initial)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(label.uppercased()).font(.collieMono(10.5)).kerning(1.0).foregroundStyle(Color.collieMuted)
                .fixedSize(horizontal: false, vertical: true)
            HStack(spacing: 6) {
                input
                if !choices.isEmpty {
                    Menu {
                        ForEach(choices, id: \.self) { choice in
                            Button(FabText.shown(choice, max: 60)) { text = choice; onChange(choice) }
                        }
                    } label: { Image(systemName: "chevron.down") }
                    .menuStyle(.borderlessButton).fixedSize()
                }
            }
        }
    }

    @ViewBuilder private var input: some View {
        if lines > 1 {
            let shape = RoundedRectangle(cornerRadius: 10)
            TextEditor(text: $text).font(mono ? .collieMono(13) : .collieUI(13)).foregroundStyle(Color.collieText)
                .scrollContentBackground(.hidden).padding(6).frame(height: CGFloat(lines) * 22 + 12)
                .background(shape.fill(Color.collieSunken)).overlay(shape.strokeBorder(Color.collieBorder, lineWidth: 1))
                .onChange(of: text) { _, new in if !commitOnly { onChange(new) } }
        } else {
            TextField(placeholder, text: $text).collieField(mono: mono)
                .onSubmit { onChange(text) }
                .onChange(of: text) { _, new in if !commitOnly { onChange(new) } }
        }
    }
}
