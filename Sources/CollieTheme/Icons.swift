import CollieCore

public enum CollieIcon: String, CaseIterable, Sendable {
    case new, close, edit, delete, turnOn, stop, pause, resume, retry, allow, deny, search, copy, openExternally,
         settings, undo, redo, duplicate, moveUp, moveDown, minus, clear, info, more, fullscreen, exitFullscreen, map,
         zoomIn, zoomOut

    public var symbol: String {
        switch self {
        case .new: "plus"
        case .close: "xmark"
        case .edit: "pencil"
        case .delete: "trash"
        case .turnOn: "play.fill"
        case .stop: "stop.fill"
        case .pause: "pause.fill"
        case .resume: "play.fill"
        case .retry: "arrow.clockwise"
        case .allow: "checkmark"
        case .deny: "xmark"
        case .search: "magnifyingglass"
        case .copy: "doc.on.doc"
        case .openExternally: "arrow.up.right.square"
        case .settings: "gearshape"
        case .undo: "arrow.uturn.backward"
        case .redo: "arrow.uturn.forward"
        case .duplicate: "plus.square.on.square"
        case .moveUp: "arrow.up"
        case .moveDown: "arrow.down"
        case .minus: "minus"
        case .clear: "xmark.circle.fill"
        case .info: "info.circle"
        case .more: "ellipsis.circle"
        case .fullscreen: "arrow.up.left.and.arrow.down.right"
        case .exitFullscreen: "arrow.down.right.and.arrow.up.left"
        case .map: "map"
        case .zoomIn: "plus.magnifyingglass"
        case .zoomOut: "minus.magnifyingglass"
        }
    }

    public var label: String {
        switch self {
        case .new: tr("Novo", "New")
        case .close: tr("Fechar", "Close")
        case .edit: tr("Editar", "Edit")
        case .delete: tr("Apagar", "Delete")
        case .turnOn: tr("Ligar", "Turn on")
        case .stop: tr("Parar", "Stop")
        case .pause: tr("Pausar", "Pause")
        case .resume: tr("Retomar", "Resume")
        case .retry: tr("Tentar de novo", "Retry")
        case .allow: tr("Permitir", "Allow")
        case .deny: tr("Negar", "Deny")
        case .search: tr("Buscar", "Search")
        case .copy: tr("Copiar", "Copy")
        case .openExternally: tr("Abrir fora", "Open externally")
        case .settings: tr("Ajustes", "Settings")
        case .undo: tr("Desfazer", "Undo")
        case .redo: tr("Refazer", "Redo")
        case .duplicate: tr("Duplicar", "Duplicate")
        case .moveUp: tr("Subir", "Move up")
        case .moveDown: tr("Descer", "Move down")
        case .minus: tr("Minimizar", "Minimize")
        case .clear: tr("Limpar", "Clear")
        case .info: tr("Detalhes", "Details")
        case .more: tr("Mais ações", "More actions")
        case .fullscreen: tr("Tela cheia", "Full screen")
        case .exitFullscreen: tr("Sair da tela cheia", "Exit full screen")
        case .map: tr("Minimapa", "Minimap")
        case .zoomIn: tr("Aproximar", "Zoom in")
        case .zoomOut: tr("Afastar", "Zoom out")
        }
    }

    public var keepsText: Bool {
        switch self {
        case .allow, .deny, .delete: true
        default: false
        }
    }
}

extension CollieTier {
    public var symbol: String {
        switch self {
        case .neutral: "circle"
        case .info: "info.circle"
        case .attention: "exclamationmark.triangle"
        case .danger: "exclamationmark.octagon"
        case .accent: "sparkle"
        }
    }
}
