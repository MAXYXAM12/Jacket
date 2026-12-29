import Foundation

/// The source lab must coexist with the installed production player.
public enum JacketAppVariant {
    public static let isLocalExperiment =
        (Bundle.main.object(forInfoDictionaryKey:"JacketLocalExperiment") as? Bool) == true

    private static let isProbeLab = Bundle.main.bundleIdentifier == "app.jacket.audio.probelab"
    static let applicationSupportName = isProbeLab ? "Jacket Probe Lab" : isLocalExperiment ? "Jacket 0.14.1 Lab" : "Jacket"
    static let credentialService = isProbeLab ? "app.jacket.audio.probelab.appleMusic" : isLocalExperiment
        ? "app.jacket.audio.lab.appleMusic" : "app.jacket.audio.appleMusic"
}
