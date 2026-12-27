import Foundation
#if canImport(Darwin)
import Darwin
#elseif canImport(Glibc)
import Glibc
#endif

/// An unlinked, preallocated private temporary file. The producer and
/// scheduled slices share it without copying the entire track into heap PCM.
/// This does not make the OS page cache strictly bounded or real-time safe.
final class PrivatePCMStorage: @unchecked Sendable {
    let base: UnsafeMutableRawPointer
    let bytes: Int

    init?(bytes: Int, temporaryDirectory: URL = FileManager.default.temporaryDirectory) {
        guard bytes > 0, let volume = try? FileManager.default.attributesOfFileSystem(forPath:temporaryDirectory.path),
              let free = (volume[.systemFreeSize] as? NSNumber)?.uint64Value,
              free > UInt64(bytes) + 512 * 1024 * 1024 else { return nil }
        let template = temporaryDirectory.appendingPathComponent("jacket-pcm.XXXXXX").path
        var name = template.utf8CString
        let fd = name.withUnsafeMutableBufferPointer { mkstemp($0.baseAddress!) }
        guard fd >= 0 else { return nil }
        defer { close(fd) }
        // Remove the directory entry before writing any samples, retaining only
        // the open descriptor and its mapping. mkstemp creates user-only access.
        guard name.withUnsafeBufferPointer({ unlink($0.baseAddress!) }) == 0 else { return nil }
        #if canImport(Darwin)
        var request = fstore_t(fst_flags: UInt32(F_ALLOCATEALL), fst_posmode: Int32(F_PEOFPOSMODE),
                               fst_offset: 0, fst_length: off_t(bytes), fst_bytesalloc: 0)
        // A sparse file without physical backing could SIGBUS under disk pressure.
        guard fcntl(fd, F_PREALLOCATE, &request) == 0, request.fst_bytesalloc >= off_t(bytes) else { return nil }
        #else
        guard posix_fallocate(fd, 0, off_t(bytes)) == 0 else { return nil }
        #endif
        guard ftruncate(fd, off_t(bytes)) == 0,
              let mapping = mmap(nil, bytes, PROT_READ | PROT_WRITE, MAP_SHARED, fd, 0),
              mapping != MAP_FAILED else { return nil }
        self.base = mapping
        self.bytes = bytes
    }

    deinit { munmap(base, bytes) }
}
