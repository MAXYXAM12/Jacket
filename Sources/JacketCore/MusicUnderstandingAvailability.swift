import Darwin
import Foundation

/// Runtime availability of Music Understanding (macOS 27+).
///
/// Never derived from `#if canImport(MusicUnderstanding)`: the macOS 26.5 SDK does
/// not ship the module stub even though Jacket builds and runs fine on macOS 27,
/// where the framework lives in the dyld shared cache. Both SDK 26.5 and SDK 27.3
/// builds therefore share this runtime check and load the framework at runtime.
public enum MusicUnderstandingAvailability {
    public static var isSupported: Bool {
        if #available(macOS 27, *) { return runtimeReady }
        return false
    }

    static let runtimeReady: Bool = {
        let path = "/System/Library/Frameworks/MusicUnderstanding.framework/Versions/A/MusicUnderstanding"
        guard let handle = dlopen(path, RTLD_LAZY | RTLD_LOCAL) else { return false }
        let initSymbol = "$s18MusicUnderstanding0aB7SessionC5assetACs8Sendable_So7AVAssetCXc_tYaKcfC"
        let analyzeSymbol = "$s18MusicUnderstanding0aB7SessionC7analyze3forAC0C6ResultVShyAA12AnalysisTypeVG_tYaKFTj"
        return dlsym(handle, initSymbol) != nil && dlsym(handle, analyzeSymbol) != nil
    }()
}
