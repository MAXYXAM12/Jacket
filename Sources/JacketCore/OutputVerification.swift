import Foundation

public struct OutputVerificationItem: Identifiable, Sendable {
    public let id: String
    public let label: String
    public let detail: String
    public let passed: Bool

    public init(id: String, label: String, detail: String, passed: Bool) {
        self.id = id
        self.label = label
        self.detail = detail
        self.passed = passed
    }
}

public struct OutputVerificationReport: Sendable {
    public let timestamp: Date
    public let deviceName: String
    public let items: [OutputVerificationItem]

    public var passed: Bool {
        items
            .filter { $0.id != "filter" }
            .allSatisfy(\.passed)
    }

    public init(timestamp: Date = Date(), deviceName: String, items: [OutputVerificationItem]) {
        self.timestamp = timestamp
        self.deviceName = deviceName
        self.items = items
    }
}
