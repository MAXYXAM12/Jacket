import AppKit
import Foundation

@MainActor
enum FilePicker {
    static func chooseSources() -> [URL] {
        let panel = NSOpenPanel()
        panel.title = "添加音乐"
        panel.message = "可同时选择多个文件和文件夹。文件夹自动更新，单曲仅单独索引。"
        panel.canChooseFiles = true
        panel.prompt = "添加到曲库"
        panel.canChooseDirectories = true
        panel.allowsMultipleSelection = true
        panel.canCreateDirectories = false
        return panel.runModal() == .OK ? panel.urls : []
    }

    /// Purchased / downloaded files already in the macOS Music library are
    /// ordinary audio files; importing them is a plain folder-index operation.
    static func chooseMusicLibraryFiles() -> [URL] {
        let panel = NSOpenPanel()
        panel.title = "从「音乐」资料库导入"
        panel.message = "选择已下载到本机的曲目（已购或离线文件）。Jacket 只建立索引，不复制文件。"
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = true
        panel.allowedContentTypes = [.audio]
        if let music = FileManager.default
            .urls(for: .musicDirectory, in: .userDomainMask).first {
            let media = music.appendingPathComponent("Music/Media", isDirectory: true)
            if FileManager.default.fileExists(atPath: media.path) {
                panel.directoryURL = media
            }
        }
        return panel.runModal() == .OK ? panel.urls : []
    }

    static func chooseFiles() -> [URL] {
        let panel = NSOpenPanel()
        panel.title = "添加音频文件"
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = true
        panel.allowedContentTypes = [.audio]
        return panel.runModal() == .OK ? panel.urls : []
    }
}
