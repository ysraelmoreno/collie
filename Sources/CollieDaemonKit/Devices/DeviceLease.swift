import Foundation
import CollieCore
import CollieProtocol

/// w3-5: one device per context. The lease is derived from the open device panels, never stored: a serial is held by
/// any open device panel of another context showing it, and closing the last one frees it (nothing to release, so a
/// crash, a removed terminal or a daemon restart can't leak it). Agent contexts only: the user (the app, a terminal on
/// the pasture) is refused only by an andar, and a panel of the user's with no paddock holds against nobody. The actor
/// is only the gate around "decide + open", so of two simultaneous opens the first to arrive wins; it never waits on
/// the device itself (a refusal is an error, the agent decides).
actor DeviceLease {
    struct Holder: Sendable, Equatable { let context: UUID; let name: String; let isAndar: Bool }
    enum Decision: Sendable, Equatable { case granted, heldBy(Holder) }

    /// The context that holds `panel`'s device: the andar recorded at open (`state["andarId"]`) while it exists, else
    /// its paddock (the panel's own, or the one recorded at open: an andar that is gone, a dock panel); nil: neither.
    static func holder(of panel: Panel, andares: [Andar], paddocks: [Paddock]) -> Holder? {
        if case .string(let s)? = panel.state["andarId"], let id = UUID(uuidString: s), let a = andares.first(where: { $0.id == id }) {
            return Holder(context: a.id, name: a.name, isAndar: true)
        }
        var pid = panel.paddockId
        if pid == nil, case .string(let s)? = panel.state["paddockId"] { pid = UUID(uuidString: s) }
        return pid.map { id in Holder(context: id, name: paddocks.first { $0.id == id }?.name ?? id.uuidString, isAndar: false) }
    }

    /// The context a caller opens in: its andar, else its paddock; nil for the user (admin, pasture).
    static func requester(_ caller: TerminalRecord?, andares: [Andar], paddocks: [Paddock]) -> Holder? {
        guard let me = caller else { return nil }
        if let id = me.andarId, let a = andares.first(where: { $0.id == id }) { return Holder(context: a.id, name: a.name, isAndar: true) }
        return me.paddockId.map { id in Holder(context: id, name: paddocks.first { $0.id == id }?.name ?? id.uuidString, isAndar: false) }
    }

    /// `serial` for `requester`: held by the first open device panel of another context showing it (the user, nil, is
    /// held only by an andar); the same context is always granted (several panels of one andar on one device).
    static func decide(serial: String, requester: Holder?, panels: [Panel], andares: [Andar], paddocks: [Paddock]) -> Decision {
        for p in panels where p.pluginId == "device" && p.state["serial"] == .string(serial) {
            guard let h = holder(of: p, andares: andares, paddocks: paddocks), h.context != requester?.context,
                  requester != nil || h.isAndar else { continue }
            return .heldBy(h)
        }
        return .granted
    }

    /// The device panel's holder, by serial, for `device.list`.
    static func heldBy(serial: String, panels: [Panel], andares: [Andar], paddocks: [Paddock]) -> Holder? {
        panels.lazy.filter { $0.pluginId == "device" && $0.state["serial"] == .string(serial) }
            .compactMap { holder(of: $0, andares: andares, paddocks: paddocks) }.first
    }

    static func refusal(_ serial: String, _ h: Holder) -> ProtocolError {
        let msg = h.isAndar
            ? tr("o dispositivo \(serial) está em uso pelo andar \(h.name); feche o painel dele ou use outro aparelho",
                 "device \(serial) is in use by andar \(h.name); close its panel or pick another device")
            : tr("o dispositivo \(serial) está em uso pelo cercado \(h.name); feche o painel dele ou use outro aparelho",
                 "device \(serial) is in use by paddock \(h.name); close its panel or pick another device")
        return ProtocolError(code: .unavailable, message: msg)
    }

    // ponytail: one gate for every device open (a held gate only spans a decide and the panel append, the boot of an
    // AVD runs before it); per-serial gates if opens ever queue behind each other
    private var busy = false
    private var waiters: [CheckedContinuation<Void, Never>] = []

    /// In arrival order: the first caller gets it, the next ones wait for `release()` (a short wait, not on the device).
    func acquire() async {
        guard busy else { busy = true; return }
        await withCheckedContinuation { waiters.append($0) }
    }

    func release() {
        if waiters.isEmpty { busy = false } else { waiters.removeFirst().resume() }
    }
}
