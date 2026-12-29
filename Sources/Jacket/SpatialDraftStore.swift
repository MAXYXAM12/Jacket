import Foundation
import JacketCore

@MainActor
final class SpatialDraftStore: ObservableObject {
    @Published var draft: SpatialSettings
    @Published private(set) var isSynced = false

    private var initialized = false
    private var lastAppliedSeen: SpatialSettings
    private var pendingInitialDraft: SpatialSettings?

    init(initialDraft: SpatialSettings? = nil) {
        self.draft = initialDraft ?? SpatialSettings()
        self.lastAppliedSeen = SpatialSettings()
        self.pendingInitialDraft = initialDraft
    }

    func sync(from player: AudioPlayer) {
        let applied = player.spatialSettings
        if !initialized {
            initialized = true
            lastAppliedSeen = applied
            if let initial = pendingInitialDraft {
                var s = initial
                s.normalize()
                draft = s
                pendingInitialDraft = nil
            } else {
                draft = applied
            }
            isSynced = true
            return
        }
        syncExternal(applied)
    }

    func syncExternal(_ applied: SpatialSettings) {
        guard initialized else { return }
        if draft == lastAppliedSeen || draft == applied {
            draft = applied
        }
        lastAppliedSeen = applied
    }

    func edit(_ mutate: (inout SpatialSettings) -> Void) {
        var next = draft
        mutate(&next)
        next.normalize()
        draft = next
    }

    func setDraft(_ settings: SpatialSettings, preservingYawCalibration: Bool = true) {
        var next = preservingYawCalibration ? settings.preservingYawCalibration(from: draft) : settings
        next.normalize()
        draft = next
    }

    func loadFromPreset(_ preset: ListeningPreset, player: AudioPlayer) {
        var next = preset.spatial.preservingYawCalibration(from: draft)
        next.normalize()
        draft = next
    }

    func revert(from player: AudioPlayer) {
        draft = player.spatialSettings
        lastAppliedSeen = player.spatialSettings
    }

    func apply(to player: AudioPlayer) {
        player.updateSpatialSettings { $0 = draft }
        draft = player.spatialSettings
        lastAppliedSeen = draft
    }

    func syncYawCalibration(from applied: SpatialSettings) {
        draft.next.copyYawCalibration(from: applied.next)
    }
}

struct NavAnchorRequest: Equatable, Identifiable {
    let id: UUID
    let anchor: String?
    let tier: SpatialSettingsTier?

    init(anchor: String?, tier: SpatialSettingsTier? = nil, id: UUID = UUID()) {
        self.id = id
        self.anchor = anchor
        self.tier = tier
    }
}

struct SettingsNavigator {
    let go: (String, String?, SpatialSettingsTier?) -> Void

    func open(_ pageID: String, anchor: String? = nil, tier: SpatialSettingsTier? = nil) {
        go(pageID, anchor, tier)
    }
}
