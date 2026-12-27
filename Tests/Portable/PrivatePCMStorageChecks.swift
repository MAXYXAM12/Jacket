import Foundation
@main enum PrivatePCMStorageChecks {
    static func main() throws {
        let fs = FileManager.default
        let dir = fs.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try fs.createDirectory(at: dir, withIntermediateDirectories: false)
        defer { try? fs.removeItem(at: dir) }
        precondition(PrivatePCMStorage(bytes: 0, temporaryDirectory: dir) == nil)
        precondition(PrivatePCMStorage(bytes: 4096, temporaryDirectory: dir.appendingPathComponent("missing")) == nil)
        let length = 12 * 1024 * 1024
        let buffer = PrivatePCMStorage(bytes: length, temporaryDirectory: dir)!
        precondition((try! fs.contentsOfDirectory(atPath: dir.path)).isEmpty)
        for offset in stride(from: 0, to: length, by: 4096) {
            precondition(buffer.base.load(fromByteOffset: offset, as: UInt32.self) == 0)
            buffer.base.storeBytes(of: UInt32(offset), toByteOffset: offset, as: UInt32.self)
        }
        #if canImport(Darwin)
        precondition(msync(buffer.base,length,MS_SYNC | MS_INVALIDATE) == 0)
        #endif
        for offset in stride(from: 0, to: length, by: 4096) {
            precondition(buffer.base.load(fromByteOffset: offset, as: UInt32.self) == UInt32(offset))
        }
        precondition((try! fs.contentsOfDirectory(atPath: dir.path)).isEmpty)
        print("Private PCM storage: preallocation, zero-backed planes, mapped writes and unlink passed")
    }
}
