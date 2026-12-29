import Foundation
import AVFAudio
import JacketCore
import PHASE

@main
enum Analyzer {
    @MainActor static func main() async throws {
        let args = CommandLine.arguments
        guard let mode = args.dropFirst().first else { exit(64) }
        let file = URL(fileURLWithPath:args.last!)
        if mode == "export", args.count == 4 {
            try await SpatialWAVExport.worker(source:URL(fileURLWithPath:args[2]),partial:file)
        } else if mode == "music", args.count == 4 {
            let music = await MusicGuidance.analyze(URL(fileURLWithPath:args[2]))
            try JSONEncoder().encode(music).write(to:file,options:.atomic)
        } else if mode == "room", args.count == 5,
                  let side = Int(args[2]), let bytes = Data(base64Encoded:args[3]) {
            let settings = try JSONDecoder().decode(SpatialSettings.self,from:bytes)
            let result = try RoomProbe.report(settings,side:side)
            try Data(result.utf8).write(to:file,options:.atomic)
        } else if mode == "signal-probe", args.count == 4 {
            let bytes = try Data(contentsOf: URL(fileURLWithPath: args[2]))
            var settings: SpatialSettings
            if let preset = try? ListeningPreset.imported(bytes, existing: []) { settings = preset.spatial }
            else { settings = try JSONDecoder().decode(SpatialSettings.self, from: bytes) }
            settings.normalize()
            let result = try signalProbe(settings)
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
            try encoder.encode(result).write(to: file, options: .atomic)
        } else if mode == "sofa-reference", args.count == 4 {
            let input = try Data(contentsOf: URL(fileURLWithPath: args[2]), options: .mappedIfSafe)
            let reference = try DecodedSOFAHRIR.read(input)
            let report = "HRIR reference: \(reference.measurementCount) directions, \(reference.sampleRate) Hz, \(reference.distanceMetres) m. Not connected to playback.\n"
            try Data(report.utf8).write(to: file, options: .atomic)
        } else if mode == "spatial-basis", args.count == 4 {
            guard let bytes = Data(base64Encoded: args[2]) else { exit(64) }
            let job = try JSONDecoder().decode(SpatialBasisScanJob.self, from: bytes)
            let report = SpatialBasisProbe.scan(job.requests, baseSettings: job.baseSettings ?? SpatialSettings())
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
            try encoder.encode(report).write(to: file, options: .atomic)
        } else if mode == "spatial-calibration", args.count == 4 {
            guard let bytes = Data(base64Encoded: args[2]) else { exit(64) }
            let job = try JSONDecoder().decode(SpatialCalibrationJob.self, from: bytes)
            let report = SpatialCalibration.run(job.request)
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
            try encoder.encode(report).write(to: file, options: .atomic)
        } else if mode == "spatial-params", args.count == 4 {
            let audioURL = URL(fileURLWithPath: args[2])
            let af = try AVAudioFile(forReading: audioURL)
            let proc = af.processingFormat
            guard proc.channelCount >= 1, proc.sampleRate > 0 else { throw Fault.render }
            guard let buf = AVAudioPCMBuffer(pcmFormat: proc, frameCapacity: AVAudioFrameCount(max(1, Int(af.length)))) else { throw Fault.render }
            try af.read(into: buf)
            let n = Int(buf.frameLength)
            guard n > 0, let data = buf.floatChannelData else { throw Fault.render }
            let chCount = Int(proc.channelCount)
            let l = Array(UnsafeBufferPointer(start: data[0], count: n))
            let r = chCount >= 2 ? Array(UnsafeBufferPointer(start: data[1], count: n)) : l
            let timeline = SpatialParameterPredictor.infer(left: l, right: r, sampleRate: proc.sampleRate, weights: nil)
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.sortedKeys]
            try encoder.encode(timeline).write(to: file, options: .atomic)
        } else if mode == "measure", args.count == 3 {
            try Data(measure().utf8).write(to:file,options:.atomic)
        } else if mode == "probe-lab", args.count == 4 {
            // Become process-group leader first so worker children inherit our PGID and
            // AppleWorker kill(-pid, SIGKILL) cancels the whole tree at once.
            _ = setpgid(0, 0)
            let jobURL = URL(fileURLWithPath: args[2])
            let progressURL = URL(fileURLWithPath: file.path + ".progress.json")
            let job = try JSONDecoder().decode(SpatialLabJob.self, from: Data(contentsOf: jobURL))
            let progressEnc = JSONEncoder()
            progressEnc.outputFormatting = [.sortedKeys]
            func writeProgress(_ p: SpatialLabProgress) {
                if let data = try? progressEnc.encode(p) {
                    try? data.write(to: progressURL, options: .atomic)
                }
            }
            writeProgress(SpatialLabProgress(stage: "init", stageTitle: "初始化评测", completed: 0, total: max(1, job.candidates.count), message: "probe-lab 启动"))
            do {
                let report = try await SpatialLabCoordinator.runCoordinated(job: job, reportURL: file, progressURL: progressURL)
                let enc = JSONEncoder()
                enc.outputFormatting = [.prettyPrinted, .sortedKeys]
                try enc.encode(report).write(to: file, options: .atomic)
                writeProgress(SpatialLabProgress(stage: "done", stageTitle: "完成", completed: 1, total: 1, message: "probe-lab 完成"))
            } catch {
                writeProgress(SpatialLabProgress(stage: "error", stageTitle: "评测出错", completed: 0, total: 1, message: (error as? LocalizedError)?.errorDescription ?? String(describing: error)))
                throw error
            }
        } else if mode == "probe-lab-worker", args.count == 4 {
            // Never call setpgid here: worker must stay in coordinator's process group.
            let sliceURL = URL(fileURLWithPath: args[2])
            let sliceJob = try JSONDecoder().decode(SpatialWorkerSliceJob.self, from: Data(contentsOf: sliceURL))
            _ = try await SpatialLabCoordinator.runWorkerSlice(job: sliceJob, outputURL: file)
        } else if mode == "probe-lab-selftest", args.count == 3 {
            do {
                try await SpatialBenchSelfTest.run(outputURL: file)
                exit(0)
            } catch {
                FileHandle.standardError.write(Data("probe-lab-selftest failed: \(String(describing: error))\n".utf8))
                exit(1)
            }
        } else if mode == "corpus-prepare", args.count == 4 {
            let request = try JSONDecoder().decode(SpatialCorpusPrepareRequest.self, from: Data(contentsOf: URL(fileURLWithPath: args[2])))
            _ = try await SpatialCorpusLibrarySampler.prepare(request: request, manifestOut: file)
        } else if mode == "corpus-catalog", args.count == 4 {
            let catalog = SpatialStageCatalog.allCatalog(presetDir: args[2])
            let enc = JSONEncoder()
            enc.outputFormatting = [.sortedKeys]
            try enc.encode(catalog).write(to: file, options: .atomic)
            print("CATALOG_WRITTEN stages=\(catalog.count) out=\(file.path)")
        } else if mode == "corpus-bench", args.count == 6 {
            var job = try JSONDecoder().decode(SpatialCorpusJob.self, from: Data(contentsOf: URL(fileURLWithPath: args[2])))
            job.shardIndex = Int(args[4]) ?? 0
            job.shardCount = max(1, Int(args[5]) ?? 1)
            for c in job.candidates {
                let s = c.settings
                let cfg = SpatialPrepConfig(settings: s)
                print("CAND_CFG \(c.id) lay=\(s.layout.rawValue) model=\(s.effectiveModelVersion)/\(s.primaryAmbientAlgorithm.rawValue) ref=\(s.next.refinement.rawValue) sus=\(s.next.sustainProtectionEnabled) lcr=\(s.usesIndependentCenter)(\(s.next.centerAllocation)) five=\(s.usesFiveDirections) amb=\(s.effectiveAmbient.rawValue) room=\(s.effectiveRoomEnabled ? s.effectiveRoomEngine.rawValue : "off") fdn=\(cfg.fdnEnabled) midS=\(s.effectiveAmbientMidSend) sideS=\(s.effectiveAmbientSideSend) pp=\(c.peakProtection) lim=\(c.outputLimiter)")
            }
            let records = try await SpatialCorpusBenchmark.runShard(job: job) { done, total, label in
                print(String(format: "PROGRESS shard %d/%d %d/%d %@", job.shardIndex, job.shardCount, done, total, label))
            }
            let outURL = URL(fileURLWithPath: args[3])
            let enc = JSONEncoder()
            enc.outputFormatting = [.sortedKeys]
            try enc.encode(records).write(to: outURL, options: .atomic)
            print("CORPUS_BENCH_DONE shard \(job.shardIndex)/\(job.shardCount) records=\(records.count) out=\(outURL.path)")
        } else if mode == "fulltrack-check", args.count == 4 {
            let job = try JSONDecoder().decode(FullTrackAuditJob.self, from: Data(contentsOf: URL(fileURLWithPath: args[2])))
            let records = try await SpatialFullTrackAudit.run(job: job) { done, total, label in
                print("FULLTRACK_PROGRESS \(done)/\(total) \(label)")
            }
            let enc = JSONEncoder()
            enc.outputFormatting = [.sortedKeys]
            try enc.encode(records).write(to: file, options: .atomic)
            print("FULLTRACK_DONE records=\(records.count) out=\(file.path)")
        } else { exit(64) }
    }

    /// Deterministic synthetic stereo at the spatial preprocessor boundary.
    /// The existing "room" and "measure" commands own the IR/HRTF planes.
    private static func signalProbe(_ settings: SpatialSettings) throws -> [SignalProbe.Summary] {
        let rate = 48_000.0
        let n: AVAudioFrameCount = 96_000
        let format = AudioPipeline.makeOutputFormat(targetSampleRate: rate)
        guard let audio = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: n),
              let data = audio.floatChannelData else { throw Fault.render }
        audio.frameLength = n
        for i in 0..<Int(n) {
            let t = Double(i) / rate
            let center = 0.12 * sin(2 * Double.pi * 220 * t)
            data[0][i] = Float(center + 0.04 * sin(2 * Double.pi * 461 * t))
            data[1][i] = Float(center + 0.04 * sin(2 * Double.pi * 733 * t))
        }
        var probe = SignalProbe()
        guard SpatialPreprocessor.process(stereo: audio, config: SpatialPrepConfig(settings: settings),
              probe: { plane, rate, span, channels in
                  probe.append(plane, rate: rate, frames: span, channels: channels)
              }) != nil else { throw Fault.render }
        return probe.summaries
    }

    @MainActor private static func measure() -> String {
        var report = ["Apple 双耳脉冲响应   ·   左输入 −12 dBFS",
                      "相对声级差为左减右，时差为右耳相对左耳延迟。"]
        if let p = PHASESpatialPipeline(flags:[.directPathTransmission,.earlyReflections,.lateReverb]) {
            let mixer = PHASESpatialMixerDefinition(spatialPipeline:p,identifier:"probe")
            let fmt = AVAudioFormat(standardFormatWithSampleRate:96000,channels:1)!
            _ = PHASEPushStreamNodeDefinition(mixerDefinition:mixer,format:fmt,identifier:"left")
            report.append("PHASE 管线 \(p.entries.count) 层，PCM \(Int(fmt.sampleRate)) Hz。此项只检查定义。")
        }
        guard AppleCapabilities.spatialMixer else {
            return (report+["系统未提供 Spatial Mixer，未生成双耳测量数据。","有效测量：0/72"]).joined(separator:"\n")
        }
        report.append("Hz / 引擎 / 路径 / 偏航 / dBTP / ILD(dB) / ITD(μs) / IACC")
        var valid = 0
        for rate in [44100.0,48000,88200,96000] {
            for backend in [SpatialBackend.hrtfHQ,.automatic] {
                for route in ["前方","侧后","环境床"] {
                    for yaw in [-30.0,0,30] {
                        do {
                            let row = try autoreleasepool { try impulse(rate,backend,route,yaw) }
                            report.append(row)
                            valid += 1
                        } catch { report.append("\(Int(rate)) \(backend.rawValue) \(route) \(yaw)° · 无数据 \(error)") }
                    }
                }
            }
        }
        report.append("有效测量：\(valid)/72")
        return report.joined(separator:"\n")
    }

    enum Fault: Error { case silence, render }
    @MainActor private static func impulse(_ rate: Double,_ backend: SpatialBackend,_ path: String,_ yaw: Double) throws -> String {
        let engine = AVAudioEngine()
        let format = AudioPipeline.makeOutputFormat(targetSampleRate:rate)
        let mono = AVAudioFormat(standardFormatWithSampleRate:rate,channels:1)!
        let n = AVAudioFrameCount(16384)
        func buffer(_ f: AVAudioFormat) -> AVAudioPCMBuffer {
            let b = AVAudioPCMBuffer(pcmFormat:f,frameCapacity:n)!
            b.frameLength = n
            for c in 0..<Int(f.channelCount) { b.floatChannelData![c].update(repeating:0,count:Int(n)) }
            return b
        }
        var s = SpatialSettings.adaptiveReference
        s.next.backend = backend
        if path == "环境床" { s.next.ambient = .bed }
        let original = buffer(format), left = buffer(mono), right = buffer(mono)
        let bed = buffer(format), sides = s.effectiveAmbient == .bed ? [] : [buffer(mono),buffer(mono)]
        let signal = path == "前方" ? left : (sides.first ?? bed)
        signal.floatChannelData![0][8192] = Float(pow(10.0,-12.0/20))
        let channels = SpatialChannels(layout:.adaptive,buffers:[left,right],monoFormat:mono,stereoBuffer:bed,routed:sides)
        try engine.enableManualRenderingMode(.offline,format:format,maximumFrameCount:2048)
        let renderer = SpatialRenderer(engine:engine)
        renderer.apply(s)
        try renderer.connect(layout:.adaptive,outputFormat:format)
        engine.prepare()
        try engine.start()
        defer { renderer.stop(); engine.stop(); renderer.disconnect() }
        try renderer.schedule(channels:channels,stereoBuffer:original,layout:.adaptive,offset:0,completion:{})
        renderer.setManualListener(yawDegrees:yaw)
        renderer.play()
        let out = AVAudioPCMBuffer(pcmFormat:format,frameCapacity:2048)!
        var l = [Double](), r = [Double]()
        for _ in 0..<8 {
            guard try engine.renderOffline(2048,to:out) == .success else { throw Fault.render }
            for i in 0..<Int(out.frameLength) {
                l.append(Double(out.floatChannelData![0][i])); r.append(Double(out.floatChannelData![1][i]))
            }
        }
        guard let m = BinauralMetrics.measure(left:l,right:r,sampleRate:rate) else { throw Fault.silence }
        var a = TruePeakMeter(), b = TruePeakMeter()
        a.append(l); b.append(r)
        let db = 20*log10(max(a.finishedPeak(),b.finishedPeak()))
        let lag = m.itdSeconds.map { String(format:"%.1f",$0*1e6) } ?? "—"
        return "\(Int(rate)) / \(backend.rawValue) / \(path) / \(Int(yaw))° / " +
            String(format:"%.2f / %.2f / %@ / %.3f",db,m.ildDb,lag,m.iacc)
    }
}
