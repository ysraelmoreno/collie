import SwiftUI
import CollieCore
import CollieTheme

struct ComponentGallery: View {
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack(spacing: 0) {
            PanelHeader(tr("Componentes", "Components")) {
                CollieIconButton(.close, help: tr("Fechar (esc)", "Close (esc)")) { dismiss() }
                    .keyboardShortcut(.cancelAction)
            }
            ScrollView {
                HStack(alignment: .top, spacing: 0) {
                    ComponentGalleryColumn(title: tr("Claro", "Light")).environment(\.colorScheme, .light)
                    ComponentGalleryColumn(title: tr("Escuro", "Dark")).environment(\.colorScheme, .dark)
                }
            }
        }
        .frame(width: 980, height: 700)
        .background(CollieRole.surface)
    }
}

private struct ComponentGalleryColumn: View {
    let title: String

    private static let sample = CollieNoun(pt: "item", "itens", none: "Nenhum item ainda",
                                           en: "item", "items", none: "No items yet")

    var body: some View {
        VStack(alignment: .leading, spacing: CollieSpace.xxl) {
            Text(title).collieText(.heading).foregroundStyle(CollieRole.text)
            typeScale
            scales
            buttons
            compact
            iconButtons
            iconTable
            rows
            chips
            tags
            banners
            cards
            plural
            nouns
            empty
            panelChrome
        }
        .padding(CollieSpace.xxl)
        .frame(maxWidth: .infinity, alignment: .topLeading)
        .background(CollieRole.background)
    }

    private var typeScale: some View {
        CollieSection(tr("Tipo", "Type")) {
            ForEach(CollieTextStyle.allCases, id: \.self) { s in
                Text(verbatim: s.rawValue).collieText(s).foregroundStyle(CollieRole.text)
            }
            Text(verbatim: "sheetTitle = heading").collieText(.sheetTitle).foregroundStyle(CollieRole.text)
        }
    }

    private var scales: some View {
        CollieSection(tr("Espaço e raio", "Space and radius")) {
            HStack(alignment: .bottom, spacing: CollieSpace.m) {
                ForEach(Array(CollieSpace.all.enumerated()), id: \.offset) { _, s in
                    VStack(spacing: CollieSpace.xs) {
                        Rectangle().fill(CollieRole.accent).frame(width: s.value, height: s.value)
                        Text(verbatim: "\(s.name) \(Int(s.value))").collieText(.micro).foregroundStyle(CollieRole.muted)
                    }
                }
            }
            HStack(spacing: CollieSpace.m) {
                ForEach(Array(CollieRadius.all.enumerated()), id: \.offset) { _, r in
                    VStack(spacing: CollieSpace.xs) {
                        RoundedRectangle(cornerRadius: r.value).strokeBorder(CollieRole.border, lineWidth: CollieStroke.hairline)
                            .frame(width: 44, height: 28)
                        Text(verbatim: "\(r.name) \(Int(r.value))").collieText(.micro).foregroundStyle(CollieRole.muted)
                    }
                }
            }
        }
    }

    private var compact: some View {
        CollieSection(tr("Densidade compacta", "Compact density")) {
            HStack(spacing: CollieSpace.m) {
                CollieButton(tr("Ligar", "Turn on"), icon: .turnOn, kind: .primary) {}
                CollieButton(tr("Cancelar", "Cancel"), symbol: nil) {}
                CollieIconButton(.retry, help: CollieIcon.retry.label) {}
                CollieIconButton(.more, help: CollieIcon.more.label) {}
            }
            .collieDensity(.compact)
        }
    }

    private var rows: some View {
        CollieSection(tr("Linhas de lista", "List rows")) {
            VStack(spacing: CollieSpace.xxs) {
                ForEach(0..<3, id: \.self) { i in
                    Button {} label: {
                        HStack(spacing: CollieSpace.m) {
                            Image(systemName: CollieIcon.map.symbol).foregroundStyle(CollieRole.muted)
                            Text(Self.sample.number(i + 1)).collieText(.body).foregroundStyle(CollieRole.text)
                            Spacer(minLength: 0)
                            CollieTag(tr("rodando", "running"), tone: .accent)
                        }
                    }
                    .collieRowButton(selected: i == 1)
                }
                Button {} label: { Text(tr("Desativada", "Disabled")).collieText(.body) }
                    .collieRowButton().disabled(true)
            }
        }
    }

    private var tags: some View {
        CollieSection(tr("CollieTag (ponte para o chip)", "CollieTag (bridged to the chip)")) {
            HStack(spacing: CollieSpace.s) {
                ForEach(CollieTag.Tone.allCases, id: \.self) { t in CollieTag(String(describing: t), tone: t) }
            }
        }
    }

    private var nouns: some View {
        CollieSection(tr("Substantivos do app", "App nouns")) {
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 140), alignment: .leading)], alignment: .leading, spacing: CollieSpace.xs) {
                ForEach(Array(CollieNoun.shared.enumerated()), id: \.offset) { _, n in
                    Text(verbatim: "\(n.count(1)) · \(n.count(2))").collieText(.caption).foregroundStyle(CollieRole.textSecondary)
                }
            }
        }
    }

    private var panelChrome: some View {
        CollieSection(tr("Cabeçalho e rodapé de painel", "Panel header and footer")) {
            VStack(spacing: 0) {
                PanelHeader(tr("Rebanhos", "Herds"), subtitle: tr("rebanhos", "herds"))
                PanelFooter(CollieNoun.herd.count(1), trailing: CollieNoun.herd.count(1))
            }
            .collieCard(tier: nil)
            VStack(alignment: .leading, spacing: CollieSpace.s) {
                Text(tr("Cartão por modificador", "Card by modifier")).collieText(.itemTitle).foregroundStyle(CollieRole.text)
                Text(tr("mesmo corpo do CollieCard", "same body as CollieCard")).collieText(.small).foregroundStyle(CollieRole.muted)
            }
            .padding(CollieSpace.l)
            .collieCard(highlight: CollieTier.accent.color)
        }
    }

    private var buttons: some View {
        CollieSection(tr("Botões", "Buttons")) {
            HStack(spacing: CollieSpace.m) {
                CollieButton(tr("Ligar", "Turn on"), icon: .turnOn, kind: .primary) {}
                CollieButton(tr("Novo", "New"), icon: .new) {}
                CollieButton(tr("Mais", "More"), symbol: nil, kind: .quiet) {}
                CollieButton(tr("Revisar", "Review"), symbol: nil, kind: .attention) {}
            }
            HStack(spacing: CollieSpace.m) {
                CollieButton(tr("Permitir", "Allow"), icon: .allow, kind: .primary) {}
                CollieButton(tr("Negar", "Deny"), icon: .deny) {}
                CollieButton(tr("Apagar", "Delete"), icon: .delete) {}
                CollieButton(tr("Ligar", "Turn on"), icon: .turnOn, kind: .primary) {}.disabled(true)
            }
        }
    }

    private var iconButtons: some View {
        CollieSection(tr("Só ícone", "Icon only")) {
            HStack(spacing: CollieSpace.xs) {
                ForEach(CollieIcon.allCases.filter { !$0.keepsText }, id: \.self) { icon in
                    CollieIconButton(icon, help: icon.label) {}
                }
            }
            HStack(spacing: CollieSpace.xs) {
                CollieIconButton(.edit, help: tr("Editar", "Edit"), kind: .secondary) {}
                CollieIconButton(.stop, help: tr("Parar", "Stop"), kind: .secondary) {}.disabled(true)
            }
        }
    }

    private var iconTable: some View {
        CollieSection(tr("Mapa de ícones", "Icon map")) {
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 200), alignment: .leading)], alignment: .leading, spacing: CollieSpace.s) {
                ForEach(CollieIcon.allCases, id: \.self) { icon in
                    HStack(spacing: CollieSpace.m) {
                        Image(systemName: icon.symbol).frame(width: 18).foregroundStyle(CollieRole.text)
                        Text(icon.label).collieText(.body).foregroundStyle(CollieRole.text)
                        Text(verbatim: icon.symbol).collieText(.caption).foregroundStyle(CollieRole.muted)
                    }
                }
            }
        }
    }

    private var chips: some View {
        CollieSection(tr("Chips", "Chips")) {
            HStack(spacing: CollieSpace.s) {
                ForEach(CollieTier.allCases, id: \.self) { t in CollieChip(t.rawValue, tier: t) }
            }
            HStack(spacing: CollieSpace.s) {
                ForEach(CollieTier.allCases, id: \.self) { t in CollieChip(t.rawValue, tier: t, symbol: true) }
            }
        }
    }

    private var banners: some View {
        CollieSection(tr("Avisos", "Banners")) {
            CollieBanner(.info, tr("Rodando em segundo plano", "Running in the background"))
            CollieBanner(.attention, tr("Aguardando o seu Allow", "Waiting for your Allow"),
                         message: tr("O cartão está no app.", "The card is in the app."))
            CollieBanner(.danger, tr("Sem teto de terminais", "No ceiling on terminals")) {
                CollieButton(tr("Editar", "Edit"), icon: .edit) {}
            }
        }
    }

    private var cards: some View {
        CollieSection(tr("Cartões", "Cards")) {
            CollieCard {
                CollieSection(tr("Execução", "Run"), trailing: { CollieChip(tr("rodando", "running"), tier: .info) }) {
                    CollieKeyValueRow(tr("hoje", "today"), "3")
                    CollieKeyValueRow(tr("pior caso", "worst case"), tr("sem teto", "no ceiling"), tier: .danger)
                }
            }
            CollieCard(tier: .danger, elevation: .floating) {
                Text(tr("Cartão com faixa e elevação", "Card with a tier and elevation")).collieText(.body).foregroundStyle(CollieRole.text)
            }
        }
    }

    private var plural: some View {
        CollieSection(tr("Plural e vazio", "Plural and empty")) {
            ForEach([0, 1, 2], id: \.self) { n in
                Text(verbatim: Self.sample.count(n)).collieText(.mono).foregroundStyle(CollieRole.textSecondary)
            }
        }
    }

    private var empty: some View {
        CollieSection(tr("Estado vazio", "Empty state")) {
            CollieCard {
                CollieEmptyState(symbol: "tray", Self.sample.none, message: ".collie/items") {
                    CollieButton(tr("Novo", "New"), icon: .new, kind: .primary) {}
                }
            }
            CollieCard {
                CollieEmptyState(symbol: "square.stack", noun: .herd, action: tr("Novo rebanho", "New herd")) {}
            }
            CollieCard {
                CollieEmptyState(noun: .memory)
            }
        }
    }
}
