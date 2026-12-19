import Foundation
import CollieCore

// collie-art <file.art>...: parses each file with ArtScript (docs/release.md, "Arte dos destaques"); prints
// "<file>:<line>: <message>" for each one that does not parse and exits 1. scripts/release-notes.sh runs it.
let files = CommandLine.arguments.dropFirst()
guard !files.isEmpty else { FileHandle.standardError.write(Data("usage: collie-art <file.art>...\n".utf8)); exit(2) }
var failed = false
for f in files {
    do {
        let d = try ArtScript.parse(String(contentsOfFile: f, encoding: .utf8))
        print("ok: \(f) (\(d.ops.count) ops)")
    } catch let e as ArtError {
        FileHandle.standardError.write(Data("\(f):\(e.line): \(e.message)\n".utf8)); failed = true
    } catch {
        FileHandle.standardError.write(Data("\(f): \(error.localizedDescription)\n".utf8)); failed = true
    }
}
exit(failed ? 1 : 0)
