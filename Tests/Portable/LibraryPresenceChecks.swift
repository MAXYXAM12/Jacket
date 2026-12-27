import Foundation
@main enum LibraryPresenceChecks {
    static func main() throws {
        let files = FileManager.default
        let root = files.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try files.createDirectory(at: root, withIntermediateDirectories: false)
        defer { try? files.removeItem(at: root) }
        let old = root.appendingPathComponent("original.wav")
        try Data([1]).write(to: old)
        precondition(!LibraryPresence.confirmedMissingStandalone(old))
        try files.moveItem(at: old, to: root.appendingPathComponent("renamed.wav"))
        precondition(LibraryPresence.confirmedMissingStandalone(old))
        precondition(!LibraryPresence.confirmedMissingStandalone(root.appendingPathComponent("offline/original.wav")))
        try Data([2]).write(to: old)
        precondition(!LibraryPresence.confirmedMissingStandalone(old))
        print("Standalone presence: existing, missing, offline parent and return passed")
    }
}
