import AppKit
import Foundation

@MainActor
enum FilePicker {
    static func chooseFolder() -> URL? {
        let panel = NSOpenPanel()
        panel.title = "选择音乐文件夹"
        panel.message = "Jacket 只会读取你选择的文件夹中的音频文件。"
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.allowsMultipleSelection = false
        panel.canCreateDirectories = false
        return panel.runModal() == .OK ? panel.url : nil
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
