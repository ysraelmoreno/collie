import Foundation

/// Revision 1, item 7: the one reader of the context layer's switches, per project (D2). Every module is on for every
/// project (owner decision, #26): a missing key, a missing `context` and a `nil` project (no file, or one that cannot be
/// read) are all on. Only an explicit `false` in `collie-work.json` `context` turns that one module off.
public enum ContextSwitches {
    public static func state(project: ProjectWorkConfig?) -> Bool { project?.context?.state ?? true }
    public static func budget(project: ProjectWorkConfig?) -> Bool { project?.context?.budget ?? true }
    public static func packet(project: ProjectWorkConfig?) -> Bool { project?.context?.packet ?? true }
}
