extension Client {
    /// Debug Mode (#27) is internal: only a `COLLIE_INTERNAL` build has `collie debug …` (the user's admin token, never
    /// a terminal's); a distributed build has no such command at all.
    static func internalAdminCommand(_ command: String) -> Bool {
        #if COLLIE_INTERNAL
        command.hasPrefix("debug.")
        #else
        false
        #endif
    }
}
