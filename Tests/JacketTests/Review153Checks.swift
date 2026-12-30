import Foundation
import JacketCore

func checkReview153() throws {
    func decode(_ json: String) throws -> SpatialSettings {
        var s = try JSONDecoder().decode(SpatialSettings.self,from:Data(json.utf8))
        s.normalize()
        return s
    }
    let defaultRoom = SpatialSettings()
    let restoredDefault = try decode(String(decoding: try JSONEncoder().encode(defaultRoom), as: UTF8.self))
    try expect(restoredDefault.roomEnabledAcrossLayouts == defaultRoom.roomEnabledAcrossLayouts, "room preference round trip")
    for json in [
        #"{"sideHighGainDb":-8,"hfSoftenDb":-5}"#,
        #"{"sideHighGainDb":-8}"#,
        #"{"sideHighGainDb":-8,"sideUpperMidGainDb":-1,"hfSoftenDb":-5}"#
    ] {
        let s = try decode(json)
        try expect(s.sideHighGainDb == -8,"explicit high gain must not receive duplicate HF attenuation")
        let again = try JSONDecoder().decode(SpatialSettings.self,from:JSONEncoder().encode(s))
        try expect(again.sideHighGainDb == -8,"high gain migration is idempotent")
    }

    var s = SpatialSettings.firstLaunchDefaults
    try expect(s.enabled && s.layout == .adaptive && !s.effectiveRoomEnabled,"first launch stays adaptive/dry")
    for layout in [SpatialLayout.directStereo,.msThree,.adaptive,.crossfeed] {
        s.selectLayout(layout)
        s.roomEnabledAcrossLayouts = true
        let reset = s.restoringModeDefaults()
        try expect(reset.enabled == s.enabled && reset.layout == layout && !reset.effectiveRoomEnabled,"reset defaults are dry and preserve mode")
    }
    s.selectLayout(.directStereo); s.next.backend = .hrtfHQ; s.next.room = .apple
    s.roomEnabledAcrossLayouts = true; s.sideReverbBlend = 0.4; s.next.lateEnabled = false
    try expect(s.hasConfiguredRoomSend && !s.hasRoomSend && !s.hasArtificialRoomWetSignal && s.roomLabel == "无湿声",
        "disabled Apple Reverb must not report wet signal")
    s.next.lateEnabled = true
    try expect(s.hasRoomSend && s.hasArtificialRoomWetSignal && s.roomLabel == "Apple Reverb","Apple Reverb enabled")
    s.next.room = .calibrated; s.next.lateEnabled = false
    try expect(s.hasRoomSend && s.usesEarlyRoomStage && !s.usesLateRoomStage && s.roomLabel == "仅早反射","calibrated mirror ER independent of late stage")

    // Preserve local isolation but portable presets contain full active parameters, no hidden overrides.
    s.selectLayout(.crossfeed); s.activeCrossfeedGain = -6; s.activeCrossfeedDelay = 0.45
    s.roomEnabledAcrossLayouts = true
    let preset = ListeningPreset(name:"Review",spatial:s,upsampling:false,factor:2,converter:.jacket,
        filter:.standard,normalization:false,targetLUFS:-16,peakProtection:false,ceilingDB:-3)
    let data = try preset.exported()
    let obj = try require(try JSONSerialization.jsonObject(with:data) as? [String:Any],"portable JSON")
    let sp = try require(obj["spatial"] as? [String:Any],"portable spatial")
    try expect(sp["roomPreference"] == nil && sp["legacyNaturalCrossfeed"] == nil,"portable private overrides removed")
    let restored = try ListeningPreset.imported(data,existing:[]).spatial
    try expect(restored.layout == .crossfeed && restored.activeCrossfeedGain == -6 &&
        restored.activeCrossfeedDelay == 0.45,"portable active settings round trip")
    print("PASS 0.15.3 partial migration, dry defaults, Apple wet stages and canonical portable preferences")
}
