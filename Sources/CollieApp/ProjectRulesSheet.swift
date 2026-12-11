import AppKit
import SwiftUI
import CollieClient
import CollieCore
import CollieTheme

/// The paddock's own Rules.md (Collie's data, outside git) and, read-only, whether the repo has `.collie/rules.md`.
struct ProjectRulesSheet: View {
    let client: DaemonClient
    let paddock: Paddock
    @Environment(\.dismiss) private var dismiss
    @State private var text = ""
    @State private var loaded = false
    @State private var error: String?
    @State private var busy = false

    private var repoPath: String { paddock.path + "/.collie/rules.md" }
    private var repoExists: Bool { FileManager.default.fileExists(atPath: repoPath) }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text(tr("Regras do projeto", "Project rules")).font(.collieUI(20, .semibold)).foregroundStyle(Color.collieText)
            Text(tr("Valem para todo terminal do cercado \(paddock.name), somadas às regras de cada um. Ficam nos dados do Collie, fora do git.",
                    "Apply to every terminal in paddock \(paddock.name), added to each one's own rules. Kept in Collie's data, outside git."))
                .font(.collieUI(13)).foregroundStyle(Color.collieTextSecondary).fixedSize(horizontal: false, vertical: true)
            TextEditor(text: $text)
                .font(.system(size: 13, design: .monospaced)).scrollContentBackground(.hidden)
                .padding(8).frame(height: 220)
                .background(RoundedRectangle(cornerRadius: 8).fill(Color.collieSidebar))
                .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(Color.collieBorder, lineWidth: 1))
                .disabled(!loaded)
            HStack(spacing: 10) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(".collie/rules.md").font(.system(size: 12, design: .monospaced)).foregroundStyle(Color.collieText)
                    Text(repoExists ? tr("Existe no repositório (somente leitura aqui).", "Exists in the repository (read-only here).")
                                    : tr("Não existe no repositório (opcional).", "Not in the repository (optional)."))
                        .font(.collieUI(12)).foregroundStyle(Color.collieTextSecondary)
                }
                Spacer()
                if repoExists {
                    Button(tr("Abrir no editor", "Open in editor")) { NSWorkspace.shared.open(URL(fileURLWithPath: repoPath)) }
                        .buttonStyle(CollieButtonStyle(.secondary))
                }
            }
            .padding(.horizontal, 14).padding(.vertical, 10).frame(maxWidth: .infinity, alignment: .leading)
            .background(RoundedRectangle(cornerRadius: 12).fill(Color.collieSidebar))
            .overlay(RoundedRectangle(cornerRadius: 12).strokeBorder(Color.collieBorder, lineWidth: 1))
            Text(tr("Terminais em execução usam as regras novas depois de reiniciar.", "Running terminals pick up the new rules after a restart."))
                .font(.collieUI(12)).foregroundStyle(Color.collieMuted)
            if let error { Text(error).foregroundStyle(Color.collieDanger).font(.collieUI(12)) }
            HStack(spacing: 10) {
                Spacer()
                Button(tr("Cancelar", "Cancel")) { dismiss() }.keyboardShortcut(.cancelAction).buttonStyle(CollieButtonStyle(.secondary))
                Button(tr("Salvar", "Save"), action: save).keyboardShortcut(.defaultAction).disabled(!loaded || busy)
                    .buttonStyle(CollieButtonStyle(.primary))
            }
            .controlSize(.large)
        }
        .padding(.horizontal, 26).padding(.vertical, 24).frame(width: 560)
        .background(Color.collieSurface)
        .task {
            do { text = try await client.rules(scope: "paddock", target: paddock.name); loaded = true }
            catch { self.error = "\(error)" }
        }
    }

    private func save() {
        busy = true; error = nil
        Task {
            do { try await client.setRules(scope: "paddock", target: paddock.name, text: text); dismiss() }
            catch { self.error = "\(error)"; busy = false }
        }
    }
}
