extension Client {
    /// Debug Mode (#27) is internal: only a `COLLIE_INTERNAL` build has `collie debug …`. Outside a terminal it is the
    /// user's admin token; inside one (`COLLIE_TOKEN`), the terminal's own: agents measure Collie themselves, and the
    /// daemon keeps a terminal's files inside its debug folder. A distributed build has no such command at all.
    static func internalAdminCommand(_ command: String) -> Bool {
        #if COLLIE_INTERNAL
        command.hasPrefix("debug.")
        #else
        false
        #endif
    }
}
