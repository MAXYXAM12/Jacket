import Foundation

enum LibraryPresence {
    /// An unreachable parent (unmounted volume, moved directory, permission
    /// failure) cannot tell us that an individual file has gone away.
    static func confirmedMissingStandalone(_ url: URL, manager: FileManager = .default) -> Bool {
        let parent = url.deletingLastPathComponent()
        guard (try? parent.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true,
              manager.isReadableFile(atPath: parent.path) else { return false }
        do {
            _ = try manager.attributesOfItem(atPath: url.path)
            return false
        } catch let e as NSError {
            if e.domain == NSCocoaErrorDomain {
                return e.code == NSFileNoSuchFileError || e.code == NSFileReadNoSuchFileError
            }
            return e.domain == NSPOSIXErrorDomain && e.code == Int(POSIXErrorCode.ENOENT.rawValue)
        }
    }
}
