import Foundation
import JacketCore

func checkRoomPreferenceMigration() throws {
    // Decode the old pair using a complete next payload, not a partial fixture.
    var prior = SpatialSettings()
    prior.layout = .adaptive
    prior.erEnabled = true
    prior.next.adaptiveRoom = false
    var restored = try JSONDecoder().decode(SpatialSettings.self, from: JSONEncoder().encode(prior))
    try expect(!restored.effectiveRoomEnabled, "legacy adaptive dry path should retain its sound")
    restored.selectLayout(.msThree)
    try expect(!restored.effectiveRoomEnabled, "the remembered dry preference should survive layout switching")
    restored.roomEnabledAcrossLayouts = true
    restored.selectLayout(.crossfeed)
    try expect(!restored.effectiveRoomEnabled && restored.roomEnabledAcrossLayouts,
               "unsupported layout may bypass, but not erase, the saved room")
    restored.selectLayout(.directStereo)
    restored.sideReverbBlend = 0.25
    let synced = try JSONDecoder().decode(SpatialSettings.self, from: JSONEncoder().encode(restored))
    try expect(synced.effectiveRoomEnabled, "unified preference must round trip")
    restored.next.lateEnabled = false
    restored.next.room = .jacket
    try expect(restored.usesEarlyRoomStage && !restored.usesLateRoomStage &&
               !SpatialPrepConfig(settings:restored).roomLateEnabled, "Jacket early-only route")
    restored.next.room = .apple
    try expect(!restored.hasArtificialRoomWetSignal, "Apple Reverb bypasses when late is off and has no separate early path")
    restored.next.room = .rays
    try expect(restored.usesEarlyRoomStage && !restored.usesLateRoomStage, "mirror early room is independent of Apple tail")
    restored.next.room = .calibrated
    restored.sideReverbBlend = 0
    restored.next.lateEnabled = true
    try expect(!restored.usesEarlyRoomStage && restored.usesLateRoomStage, "calibrated tail is independent of mirror send")
}
