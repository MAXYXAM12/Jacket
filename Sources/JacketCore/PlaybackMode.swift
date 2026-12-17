import Foundation

public enum PlaybackMode: String, CaseIterable, Codable, Identifiable, Sendable {
    case sequential
    case shuffle
    case loopList
    case repeatOne

    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .sequential: return "顺序播放"
        case .shuffle: return "随机播放"
        case .loopList: return "循环列表"
        case .repeatOne: return "单曲循环"
        }
    }

    public var systemImage: String {
        switch self {
        case .sequential: return "list.number"
        case .shuffle: return "shuffle"
        case .loopList: return "repeat"
        case .repeatOne: return "repeat.1"
        }
    }

    public var detail: String {
        switch self {
        case .sequential: return "按列表顺序播放，到末尾停止"
        case .shuffle: return "随机选择列表中的下一首"
        case .loopList: return "到达列表末尾后回到第一首"
        case .repeatOne: return "当前曲目结束后重新播放"
        }
    }
}

public struct DSPProcessingStats: Sendable {
    public let durationMs: Double
    public let blockCount: Int
    public let averageBlockMs: Double
    public let cumulativeMs: Double
    public let blockSizeFrames: Int

    public init(
        durationMs: Double,
        blockCount: Int,
        blockSizeFrames: Int = 8192
    ) {
        self.durationMs = max(0, durationMs)
        let blocks = max(1, blockCount)
        self.blockCount = blocks
        self.blockSizeFrames = max(1, blockSizeFrames)
        self.averageBlockMs = self.durationMs / Double(blocks)
        self.cumulativeMs = self.durationMs
    }

    public var summary: String {
        String(format: "DSP %.2f ms/块 · 累计 %.0f ms", averageBlockMs, durationMs)
    }
}
