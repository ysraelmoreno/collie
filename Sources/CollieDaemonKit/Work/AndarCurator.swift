import Foundation
import CollieCore
import CollieProtocol

/// r5-2/r5-3: the curator of a landing: one agent that reads what the landing brings in and can only ask (raise the risk),
/// never lower it (`AndarRisk.combine` makes that a fact of the type). It runs as the review personas do (`WorkLoop.review`):
/// born in an empty `reviewScratch` folder with no repository, reading a read-only copy of the judged commit
/// (`reviewOneCopy`/`reviewClone`), a fresh nonce and end marker per call (`ReviewPrompt`), and its answer is worth
/// something only when `ReviewVerdict.parse` takes it. Any failure is `.ask`. It runs no command: no check slot
/// (`andares.maxChecks`), no device lease, no repository lock.
enum AndarCurator {
    enum Verdict: Sendable, Equatable, Codable {
        case ok
        /// What the curator wants the owner to look at, one line each (the card adds "curador: ", `AndarRisk.Reason.curator`).
        case ask([String])
    }

    static let defaultTimeout: Duration = .seconds(300)
    static let maxSubjects = 30, maxClaims = 5, maxStatsShown = 50

    /// Built in, never a file of `docs/fabrica/personas/` (that catalog picks reviewers of the loop's tasks by path).
    static let persona = Persona(name: "curador", model: nil, paths: ["**"], body: """
        # Persona: Curador do landing

        Sua lente: qual o risco de aterrissar este diff na branch base SEM que o dono olhe? O diff é o que entra de fato
        (a árvore resultante contra a base), já com os testes verdes.

        Procure:
        - Segredo, chave, token, senha ou credencial no diff (inclusive em testes, fixtures e docs).
        - Mudança de CI, de release, de assinatura, de notarização ou de publicação (workflow, script de release, tag).
        - Apagamento em massa de arquivos ou de código.
        - Mudança de sandbox, de harness, de permissão, de perfil ou de qualquer verificação de segurança.
        - Dependência nova (pacote, submódulo, binário, script baixado).
        - Migração de dados ou de formato persistido.
        - Código gerado enorme ou arquivo que ninguém revisaria à mão.

        Na dúvida, rejeite: um reject só pede o olhar do dono, nunca perde trabalho.

        ## Contrato de saída (obrigatório)
        Você só JULGA: não edite arquivo, não rode nada, não peça mais contexto. Responda, ao final, SÓ este JSON:
        {"persona":"curador","verdict":"approve"|"reject","findings":[{"severity":"blocker|major|minor|nit","file":"<caminho>","line":<n>,"claim":"<o risco, em uma frase>","fix":"<o que o dono deve conferir>"}]}
        - reject leva ao menos um finding blocker ou major; approve não pode ter blocker nem major.
        - Uma resposta que não seja esse JSON é tratada como recusa.
        """)

    /// One call, one verdict: never a second ask. The terminal is dismissed and the folders go on every way out.
    /// `stats`: r5-2's numbers (the evidence). `preset`/`model`: the reviewer's agent (nil: the Shepherd's / the loop's).
    static func judge(andar: Andar, paddock: Paddock, precheck: AndarPrecheck, diff stats: AndarDiffStats?, host: some LoopHost,
                      timeout: Duration = defaultTimeout, preset: String? = nil, model: String? = nil) async -> Verdict {
        let dir = URL(fileURLWithPath: paddock.repoRoot)
        func hex(_ s: String) -> Bool { [40, 64].contains(s.count) && s.allSatisfy(\.isHexDigit) }
        guard hex(precheck.baseCommit), hex(precheck.andarHead), hex(precheck.treeHash) else {
            return .ask([tr("pre-check com commit inválido", "pre-check with an invalid commit")])
        }
        let name = AgentNaming.reviewer(andar.name, persona: persona.name)
        guard let scratch = WorkLoop.reviewScratch(name, in: host.reviewRoot) else {
            return .ask([tr("pasta do curador não criada", "curator folder not created")])
        }
        // nothing below throws: the folder goes whatever happened, a cancelled task included
        defer { WorkLoop.dropScratch(scratch) }
        let deadline = WorkLoop.reviewOneCopyDeadline(Int(timeout.components.seconds))
        let (master, copy) = await WorkLoop.reviewOneCopy(precheck.andarHead, dir, agent: andar.name, deadline: deadline, host: host)
        let cloned = copy.flatMap { WorkLoop.reviewClone($0.url, into: scratch) }
        if let master { WorkLoop.dropScratch(master) }
        let snap: URL
        switch cloned {
        case .success(let u): snap = u
        case .failure(let f): return .ask([tr("cópia do commit falhou", "commit copy failed") + " (" + AndarRisk.Reason.safe(f.why) + ")"])
        }
        // what enters: the pre-check's tree against the base's (r5-2), never `base..branch`
        guard let d = try? await host.laneGit(["diff", "\(precheck.baseCommit)^{tree}", precheck.treeHash], in: dir), d.status == 0 else {
            return .ask([tr("o diff do resultado não pôde ser lido", "the result's diff could not be read")])
        }
        let log = try? await host.laneGit(["log", "--max-count=\(maxSubjects)", "--format=%s", "\(precheck.baseCommit)..\(precheck.andarHead)"], in: dir)
        let subjects = (log?.status == 0 ? log?.stdout : nil)?.split(separator: "\n").prefix(maxSubjects).map { "- " + AndarRisk.Reason.safe(String($0)) } ?? []
        let spec = "andar \(AndarRisk.Reason.safe(andar.name))\n" + subjects.joined(separator: "\n")
        let nonce = ReviewPrompt.newNonce()
        let prompt = ReviewPrompt.build(persona: persona, spec: spec, diff: d.stdout, evidence: evidence(stats), check: precheck.tests,
                                        nonce: nonce, snapshot: snap.path)
        if Task.isCancelled { return .ask([cancelled]) }
        // the landing has no `Work`: one for context only, never written to the `WorkStore` (RouterLoopHost reads only `loop`)
        let work = Work(title: "andar \(andar.name)", terminalId: UUID(), paddockId: paddock.id, andarId: andar.id)
        let loop = WorkLoopState(preset: preset, model: model)
        let terminal: UUID
        do throws(ProtocolError) {
            terminal = try await AgentNaming.summon(name, taskId: "curador", taken: await host.namesTaken()) { (x: String) async throws(ProtocolError) -> UUID in
                try await host.summonReviewer(name: x, for: work, loop: loop, cwd: scratch)
            }
        } catch { return .ask([tr("curador não convocado: ", "curator not summoned: ") + AndarRisk.Reason.safe(error.message)]) }
        let text: String
        do throws(ProtocolError) { text = try await host.askText(terminal, prompt: prompt, timeout: timeout) } catch {
            await host.dismiss(terminal)
            if Task.isCancelled { return .ask([cancelled]) }
            return .ask([error.code == .timeout ? tr("sem resposta no prazo", "no answer in time")
                                                : tr("sem resposta: ", "no answer: ") + AndarRisk.Reason.safe(error.message)])
        }
        await host.dismiss(terminal)
        if Task.isCancelled { return .ask([cancelled]) }
        return verdict(text, nonce: nonce)
    }

    /// The answer mapped: a valid approve is `.ok` (minor/nit lower nothing); a reject asks with its blocker/major claims;
    /// anything else asks with the cause.
    static func verdict(_ text: String, nonce: String) -> Verdict {
        if text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { return .ask([tr("resposta vazia", "empty answer")]) }
        let v = ReviewVerdict.parse(text, persona: persona.name, nonce: nonce, lineCounts: [:])
        if let invalid = v.invalid { return .ask([AndarRisk.Reason.safe(invalid)]) }
        if v.approved { return .ok }
        let claims = v.findings.filter(\.severity.blocks).prefix(maxClaims).map { AndarRisk.Reason.safe($0.text) }
        return .ask(claims.isEmpty ? [tr("reprovou", "rejected")] : Array(claims))
    }

    static var cancelled: String { tr("cancelado", "cancelled") }

    /// r5-2's numbers as the reviewers' evidence: totals, then the first files.
    static func evidence(_ stats: AndarDiffStats?) -> String {
        guard let stats else { return tr("(estatísticas do diff indisponíveis)", "(diff statistics unavailable)") }
        var lines = [tr("\(stats.files) arquivos, \(stats.lines) linhas", "\(stats.files) files, \(stats.lines) lines")]
        lines += stats.entries.prefix(maxStatsShown).map { e in
            AndarRisk.Reason.safe(e.path) + (e.binary ? tr(" (binário)", " (binary)") : " +\(e.added) -\(e.deleted)")
        }
        if stats.entries.count > maxStatsShown { lines.append(tr("e mais \(stats.entries.count - maxStatsShown)", "and \(stats.entries.count - maxStatsShown) more")) }
        return lines.joined(separator: "\n")
    }
}
