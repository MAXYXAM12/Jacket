import AVFoundation

extension PreparedAudio {
    func effectivePath(settings s: SpatialSettings, converter: SRCMode, phaseActive: Bool? = nil) -> String {
        let converted = abs(buffer.format.sampleRate-sourceSampleRate) > 0.5
        let src = trace?.src ?? (!converted ? "同率" : filterInfo == nil ? converter.title :
            (converter == .jacket ? "Jacket SRC" : "Apple SRC → Jacket 回退"))
        var parts = [String(format:"%.4g kHz",buffer.format.sampleRate/1000),src]
        if usesPreparedBinauralBuffer { parts.append("自定义 HRIR / BRIR") }
        else if s.enabled && s.layout == .crossfeed { parts.append("Crossfeed") }
        else if s.enabled {
            let fallback = s.usesPhase && phaseActive == false
            parts.append(s.layout.title)
            if s.usesFiveDirections { parts.append("五方向主声") }
            if s.layout.hasPointSources {
                parts.append(String(format:"±%.0f°",s.layout == .speakerNatural ? 32 : s.sideAzimuthDeg))
            }
            parts.append(fallback ? "PHASE → HRTF HQ 回退" : s.effectiveBackend.rawValue)
            if s.layout == .adaptive && s.hasPA { parts.append(s.effectiveAmbient.rawValue) }
            if s.effectiveRoomEnabled {
                let wet = s.hasArtificialRoomWetSignal
                parts.append(wet ? (s.usesPhase ? (fallback ? "Apple Reverb" : "PHASE 房间") :
                    s.effectiveRoomEngine.rawValue) : "房间已开启 · 无湿声发送")
            }
            if s.layout == .msThree { parts.append(String(format:"S ×%.2f",s.sideGain)) }
        }
        if truncatedFrames > 0 { parts.append("解码不完整") }
        return parts.joined(separator:" · ")
    }
}
