import Foundation

/// f6-1: which hooks the owner's `admin.bay.pr` push (outside the sandbox, as the daemon) may run. Only `<common>/hooks`,
/// the folder the agent's sandbox closes; a `core.hooksPath` into the working tree (`.husky`), outside the repository,
/// unresolved or through a symlink that leaves `<common>/hooks` is agent-writable code, so the push runs without hooks.
enum BayPRHooks {
    /// `hooksDir` (git's `--git-path hooks`) is `<commonDir>/hooks` once both are resolved by `realpath`, compared by path
    /// components (`<common>/hooks-evil` or `<common>/hooks2` never match). The parent is resolved, not `<common>/hooks`
    /// itself: a `hooks` symlink to the working tree resolves elsewhere and is refused. Unresolvable (missing, empty): false.
    static func trusted(hooksDir: String, commonDir: String) -> Bool {
        guard let h = real(hooksDir), let c = real(commonDir) else { return false }
        return URL(fileURLWithPath: h).pathComponents == URL(fileURLWithPath: c).pathComponents + ["hooks"]
    }

    static func real(_ path: String) -> String? {
        guard !path.isEmpty, let r = realpath(path, nil) else { return nil }
        defer { free(r) }
        return String(cString: r)
    }
}
