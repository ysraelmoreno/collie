import Foundation

/// Revision 1, item 7: the one reader of the context layer's switches, per project (D2). `nil` project (no file): all off.
public enum ContextSwitches {
    public static func state(project: ProjectWorkConfig?) -> Bool { project?.context?.state ?? false }
    public static func budget(project: ProjectWorkConfig?) -> Bool { project?.context?.budget ?? false }
    public static func packet(project: ProjectWorkConfig?) -> Bool { project?.context?.packet ?? false }
}
