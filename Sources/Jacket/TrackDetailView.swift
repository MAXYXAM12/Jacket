import JacketCore
import SwiftUI

struct TrackDetailView: View {
    @EnvironmentObject private var library: LibraryStore
    @EnvironmentObject private var player: AudioPlayer
    @Environment(\.dismiss) private var dismiss
    let track: Track

    @ViewState private var onDemandAnalysis: AudioAnalysis?
    @ViewState private var isAnalyzing = false
    @ViewState private var analysisError: String?

    private var liveTrack: Track {
        library.tracks.first(where: { $0.id == track.id }) ?? track
    }

    /// Live playback analysis wins; otherwise the file is analysed on demand
    /// so the panel always has numbers, without requiring playback first.
    private var analysis: AudioAnalysis? {
        if player.currentTrack?.id == track.id, let live = player.analysis {
            return live
        }
        return onDemandAnalysis
    }

    private var analysisSource: String? {
        if player.currentTrack?.id == track.id, player.analysis != nil {
            return "播放链路实测（Float64 → Float32 输出）"
        }
        return onDemandAnalysis == nil ? nil : "文件直读分析（无需播放）"
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 24) {
                ArtworkView(data: track.artworkData, title: track.album, cornerRadius: 20)
                    .frame(width: 160, height: 160)
                    .shadow(radius: 24, y: 10)
                VStack(alignment: .leading, spacing: 9) {
                    Text(track.title)
                        .font(.system(size: 26, weight: .bold, design: .rounded))
                        .lineLimit(2)
                    Text(track.artist)
                        .font(.system(size: 15))
                        .foregroundStyle(JacketTheme.secondaryText)
                    Text(track.album)
                        .font(.system(size: 12))
                        .foregroundStyle(JacketTheme.tertiaryText)
                    Text(track.sourceQuality)
                        .font(.system(size: 10, design: .monospaced))
                        .foregroundStyle(JacketTheme.accent)
                    HStack {
                        Button {
                            player.play(track, queue: library.tracks)
                        } label: {
                            Label("播放", systemImage: "play.fill")
                        }
                        .buttonStyle(.borderedProminent)
                        .handCursor()
                        Button {
                            library.toggleFavorite(track)
                        } label: {
                            Label(
                                liveTrack.isFavorite ? "已收藏" : "收藏",
                                systemImage: liveTrack.isFavorite ? "heart.fill" : "heart"
                            )
                        }
                    }
                    .padding(.top, 5)
                }
                Spacer()
                VStack(alignment: .trailing) {
                    Button {
                        dismiss()
                    } label: {
                        Image(systemName: "xmark.circle.fill")
                            .font(.system(size: 22, weight: .medium))
                            .foregroundStyle(.white.opacity(0.58))
                    }
                    .buttonStyle(.plain)
                    .handCursor()
                    .accessibilityLabel("关闭")
                    Spacer()
                }
                .frame(height: 160)
            }
            .padding(28)
            .background(.regularMaterial)

            ScrollView {
                VStack(alignment: .leading, spacing: 18) {
                    VStack(alignment: .leading, spacing: 12) {
                        HStack {
                            Text("音频分析")
                                .font(.system(size: 16, weight: .bold))
                            Spacer()
                            if let analysisSource {
                                Text(analysisSource)
                                    .font(.system(size: 9, design: .monospaced))
                                    .foregroundStyle(JacketTheme.tertiaryText)
                            }
                        }
                        if let analysis {
                            LazyVGrid(columns: [GridItem(.adaptive(minimum: 130))], spacing: 12) {
                                AnalysisCard(label: "样本峰值", value: "\(formatDecibels(analysis.samplePeakDb)) dBFS")
                                AnalysisCard(label: "过采样峰值 ≈", value: "\(formatDecibels(analysis.truePeakDb)) dBTP")
                                AnalysisCard(label: "积分响度", value: "\(formatDecibels(analysis.loudnessLufs)) LUFS")
                                AnalysisCard(label: "RMS", value: "\(formatDecibels(analysis.rmsDb)) dBFS")
                                AnalysisCard(label: "峰值因数", value: "\(formatDecibels(analysis.crestDb)) dB")
                                AnalysisCard(label: "建议衰减", value: "\(formatDecibels(analysis.preGainDb)) dB")
                                AnalysisCard(label: "已应用衰减", value: "\(formatDecibels(analysis.gainAppliedDb)) dB")
                            }
                        } else if isAnalyzing {
                            HStack(spacing: 8) {
                                ProgressView()
                                    .controlSize(.small)
                                Text("正在解码并分析此曲目…")
                                    .font(.system(size: 11))
                                    .foregroundStyle(JacketTheme.secondaryText)
                            }
                        } else {
                            Text(analysisError ?? "正在准备分析…")
                                .font(.system(size: 11))
                                .foregroundStyle(JacketTheme.secondaryText)
                        }
                    }
                    .padding(18)
                    .glassCard()
                    .task(id: track.id) {
                        guard player.currentTrack?.id != track.id || player.analysis == nil else { return }
                        isAnalyzing = true
                        let url = track.url
                        let ceiling = player.ceilingDb
                        let outcome = await Task.detached(priority: .utility) { () -> (AudioAnalysis?, String?) in
                            do {
                                return (try AudioPipeline.analyze(url: url, ceilingDb: ceiling), nil)
                            } catch {
                                return (nil, error.localizedDescription)
                            }
                        }.value
                        onDemandAnalysis = outcome.0
                        analysisError = outcome.1
                        isAnalyzing = false
                    }

                    VStack(alignment: .leading, spacing: 10) {
                        Text("文件信息")
                            .font(.system(size: 16, weight: .bold))
                        InfoRow(label: "格式", value: track.format.uppercased())
                        InfoRow(label: "声道", value: "\(track.channels)")
                        InfoRow(label: "时长", value: formatTime(track.duration))
                        InfoRow(label: "位置", value: track.path)
                    }
                    .padding(18)
                    .glassCard()

                    VStack(alignment: .leading, spacing: 10) {
                        Text("歌词")
                            .font(.system(size: 16, weight: .bold))
                        Text("原型版尚未解析内嵌歌词或同名 .lrc 文件。")
                            .font(.system(size: 11))
                            .foregroundStyle(JacketTheme.secondaryText)
                    }
                    .padding(18)
                    .glassCard()
                }
                .padding(22)
            }
            .background(JacketTheme.background)
        }
        .frame(minWidth: 720, minHeight: 650)
        .tint(JacketTheme.accent)
    }
}

/// Shown when the info button is pressed with no track loaded.
struct AudioAnalysisEmptyView: View {
    @Environment(\.dismiss) private var dismiss
    let analysis: AudioAnalysis?

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack {
                Text("音频分析")
                    .font(.system(size: 20, weight: .bold, design: .rounded))
                Spacer()
                Button { dismiss() } label: {
                    Image(systemName: "xmark.circle.fill")
                        .font(.system(size: 20))
                        .foregroundStyle(.white.opacity(0.58))
                }
                .buttonStyle(.plain)
                .handCursor()
            }
            if let analysis {
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 130))], spacing: 12) {
                    AnalysisCard(label: "积分响度", value: "\(formatDecibels(analysis.loudnessLufs)) LUFS")
                    AnalysisCard(label: "样本峰值", value: "\(formatDecibels(analysis.samplePeakDb)) dBFS")
                    AnalysisCard(label: "过采样峰值 ≈", value: "\(formatDecibels(analysis.truePeakDb)) dBTP")
                }
                Text("最近一次分析结果")
                    .font(.system(size: 10))
                    .foregroundStyle(JacketTheme.tertiaryText)
            } else {
                Text("还没有播放中的曲目。点击任意曲目右侧的 ⓘ，即可直接对该文件解码并查看完整音频分析，无需先播放。")
                    .font(.system(size: 12))
                    .foregroundStyle(JacketTheme.secondaryText)
                    .lineSpacing(4)
            }
        }
        .padding(28)
        .frame(minWidth: 420, minHeight: 220)
        .background(JacketTheme.background)
    }
}

private struct AnalysisCard: View {
    let label: String
    let value: String

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(label)
                .font(.system(size: 10))
                .foregroundStyle(JacketTheme.secondaryText)
            Text(value)
                .font(.system(size: 14, weight: .medium, design: .monospaced))
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(12)
        .background(.white.opacity(0.045), in: RoundedRectangle(cornerRadius: 10))
    }
}

private struct InfoRow: View {
    let label: String
    let value: String

    var body: some View {
        HStack(alignment: .top) {
            Text(label)
                .foregroundStyle(JacketTheme.secondaryText)
                .frame(width: 70, alignment: .leading)
            Text(value)
                .textSelection(.enabled)
                .lineLimit(2)
                .truncationMode(.middle)
            Spacer()
        }
        .font(.system(size: 11))
    }
}
