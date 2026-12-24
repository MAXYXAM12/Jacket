import Foundation

public struct JacketRelease: Decodable, Sendable {
    public let tag_name: String
    public let draft: Bool
    public let prerelease: Bool

    public func isNewer(than installed: String) -> Bool? {
        func components(_ value: String) -> [Int]? {
            let text = value.hasPrefix("v") ? String(value.dropFirst()) : value
            let fields = text.split(separator: ".", omittingEmptySubsequences: false)
            guard fields.count == 3, fields.allSatisfy({ !$0.isEmpty && $0.allSatisfy({ $0.isASCII && $0.isNumber }) }) else { return nil }
            let parts = fields.compactMap { Int($0) }
            return parts.count == 3 ? parts : nil
        }
        guard !draft, !prerelease, let local = components(installed), let remote = components(tag_name) else { return nil }
        return local.lexicographicallyPrecedes(remote)
    }
}
