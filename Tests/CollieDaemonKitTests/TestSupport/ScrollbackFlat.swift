/// c9-3: a shell screen compared without whitespace. A typed line longer than the PTY's width wraps with a space
/// (the CI runner's prompt has a ~75-column hostname: "ASK- OUT", "crie o sl ugify"), so `scrollbackText` can't be
/// matched as is; the one helper for every scrollback comparison that can wrap (CIWrapGuardTests pins it).
func flat(_ s: String) -> String { s.filter { !$0.isWhitespace } }
