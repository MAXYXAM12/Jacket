import AVFoundation

extension PreparedAudio {
    func effectivePath(settings s: SpatialSettings, converter: SRCMode) -> String {
        let converted = abs(buffer.format.sampleRate-sourceSampleRate) > 0.5
        let src = trace?.src ?? (!converted ? "同率" : filterInfo == nil ? converter.title :
            (converter == .jacket ? "Jacket SRC" : "Apple SRC → Jacket 回退"))
        var parts = [String(format:"%.4g kHz",buffer.format.sampleRate/1000),src]
        if usesPreparedBinauralBuffer && s.usesObjectScene {
            parts.append(trace?.spatialParameters.last ?? "R9 动态对象 · Apple HRTF HQ")
        } else if usesPreparedBinauralBuffer { parts.append("自定义 HRIR / BRIR") }
        else if s.enabled && s.layout == .crossfeed { parts.append("Crossfeed") }
        else if s.enabled {
            parts.append(s.sceneTitle)
            if s.layout.hasPointSources {
                parts.append(String(format:"±%.0f°",s.sideAzimuthDeg))
            }
            parts.append(s.effectiveBackend.rawValue)
            if s.layout == .adaptive && s.hasPA { parts.append(s.effectiveAmbient.rawValue) }
            if s.effectiveRoomEnabled {
                let wet = s.hasArtificialRoomWetSignal
                parts.append(wet ? s.effectiveRoomEngine.rawValue : "房间已开启 · 无湿声发送")
            }
            if s.usesNextScene { parts.append(String(format:"Next R10 · %.0f%%",s.experiments.nextMix * 100)) }
            else if s.layout == .msThree { parts.append(String(format:"S ×%.2f",s.sideGain)) }
        }
        if truncatedFrames > 0 { parts.append("解码不完整") }
        return parts.joined(separator:" · ")
    }
}
