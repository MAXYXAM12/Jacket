// Standalone macOS diagnostic front end. Compile with the same core used by Jacket.
// Output directory must be new. Stem WAVs are only written with --scene.
import Foundation
import AVFAudio

@main struct R9Lab {
    enum Usage: Error { case arguments, existingDirectory, unsupportedStereo, output }
    struct Record: Codable {
        let start48:Int, ids:[Int], solver:String, method:String
        let motionCenter:[Double]?, motionSupport:[Double]?
        let uncertain:Bool, turn:Double?, driftScores:[Double], paths:[[Double]], observed:[[Bool]], objective:[Double]
    }
    struct Lane: Codable {
        let id:Int, group:Int, part:String, pan:[Double]
    }
    struct Report: Codable {
        let options:R9.Options, inputRate:Int, frameCount:Int, startFrame:Int
        let analysisRate:Int, trajectoryHop:Int, controls:[Int], lanes:[Lane]
        let blocks:[Record], remixPeak:Double, hqRendered:Bool, outputGain:Float
    }
    static func write(_ data:R9.PCM,_ rate:Int,_ file:URL)throws {
        guard let format = AVAudioFormat(standardFormatWithSampleRate:Double(rate),channels:2),
              let b = AVAudioPCMBuffer(pcmFormat:format,frameCapacity:AVAudioFrameCount(data.count)),
              let p = b.floatChannelData else { throw Usage.output }
        b.frameLength = b.frameCapacity
        for i in data.indices { p[0][i] = data[i].x; p[1][i] = data[i].y }
        guard let disk = AVAudioFormat(commonFormat:.pcmFormatFloat32,sampleRate:Double(rate),channels:2,interleaved:true) else { throw Usage.output }
        let out = try AVAudioFile(forWriting:file,settings:disk.settings,commonFormat:.pcmFormatFloat32,interleaved:false)
        try out.write(from:b)
    }
    static func testHQ(_ rate:Int)throws {
        var seed:UInt32 = 451
        var wave = [Float](repeating:0,count:rate)
        for i in rate/10..<(9*rate/10) {
            seed = seed &* 1664525 &+ 1013904223
            wave[i] = (Float(seed)/2147483648-1)*0.035
        }
        let lane = R9.Lane(id:1,group:1,part:"C",pan:[0],audio:wave)
        let scene = R9.Scene(rate:rate,bed:.init(repeating:.zero,count:rate),lanes:[lane],peak:0,blocks:[])
        func render(_ angle:Double,_ elevation:Double)throws->R9.PCM {
            var o = R9.Options()
            o.placements[1] = .init(azimuth:angle,elevation:elevation)
            return try R9.render(scene,o)
        }
        let center = try render(0,0), above = try render(0,30)
        var ild = [Double]()
        for y in [try render(-45,0),center,try render(45,0)] {
            var power = R9.V.zero
            for i in rate/5..<(4*rate/5) { let v = R9.V(y[i]); power += v*v }
            guard min(power.x,power.y)>1e-12 else { throw R9.Failure.hq }
            ild.append(10*log10(power.y/power.x))
        }
        var e = 0.0, d = 0.0
        for i in center.indices { e += R9.norm(R9.V(center[i])); d += R9.norm(R9.V(center[i]-above[i])) }
        print("R9CHECK Apple HQ",rate,"ILD",ild,"elevation delta",sqrt(d/e))
        guard ild[0] < -0.1, abs(ild[1])<1, ild[2]>0.1, sqrt(d/e)>1e-5 else { throw R9.Failure.hq }
    }
    static func page(_ report:Report,_ directory:URL,_ levels:[String:Double])throws {
        var html = """
        <!doctype html><html lang="zh"><meta charset="utf-8"><title>Jacket Next · R9</title>
        <style>body{background:#101820;color:#e9f1f4;font:16px system-ui;max-width:920px;margin:5% auto;padding:0 4%}
        section{background:#192934;padding:18px;margin:15px 0;border-radius:14px}svg{width:100%}a{color:#89dbcc}
        button{padding:10px;margin:5px;border:0;border-radius:8px}button.on{background:#81dfcf}audio{width:100%}</style>
        <h1>Jacket Next · R9</h1><p>\(report.inputRate) Hz · \(report.frameCount) 帧 · 可移动组 \(report.controls) · \(report.lanes.count) 路对象</p>
        <p>轨迹图上方为右，下方为左。每段独立显示，衔接部分有重叠。合组的对象只能整体移动。</p>
        """
        if report.hqRendered {
            html += "<section><audio controls preload=metadata src=binaural.wav></audio>"
            if !levels.isEmpty {
                html += """
                <p>按全段双声道均方根值匹配，切换时保留播放位置。文件本身保留原电平。</p>
                <script>
                const audio=document.querySelector('audio')
                function choose(btn,level){
                  const t=audio.currentTime, play=!audio.paused
                  document.querySelectorAll('button').forEach(b=>b.classList.toggle('on',b===btn))
                  audio.src=btn.value+'.wav'
                  audio.volume=level
                  audio.currentTime=t
                  if(play)audio.play()
                }
                </script>
                """
                let names = ["binaural","point-HQ","stereo-HQ","original"]
                let labels = ["R9","单点","双音箱","原始"]
                for i in names.indices {
                    guard let level = levels[names[i]],let lowest = levels.values.min() else { throw Usage.output }
                    let scale = lowest/level
                    html += "<button value='\(names[i])' onclick='choose(this,\(scale))'>\(labels[i])</button>"
                }
                html += "<script>document.querySelector('button').click()</script>"
            }
            html += "</section>"
        }
        for b in report.blocks {
            let start = String(format:"%.3f",Double(b.start48)/48000)
            html += "<section><b>\(start) s · \(b.solver) · \(b.method) · 编号 \(b.ids)</b>"
            if let turn = b.turn { html += "<p>折返得分 \(String(format:"%.4f",turn))</p>" }
            if b.driftScores.count==2 {
                let scores = b.driftScores.map{String(format:"%.4f",$0)}.joined(separator:" / ")
                html += "<p>左右平移复核 \(scores)</p>"
            }
            if let c = b.motionCenter,let support = b.motionSupport {
                let span = ((c.max() ?? 0)-(c.min() ?? 0))*report.options.width
                let mean = support.reduce(0,+)/Double(max(1,support.count))
                html += "<p>共同移动范围 \(String(format:"%.1f",span))° · 平均观测权重 \(String(format:"%.2f",mean))</p>"
            }
            if b.uncertain { html += "<p>身份不确定，禁止单独移动。匿名渲染的通道在报告中标为组 0。</p>" }
            if !b.paths.isEmpty {
                html += "<svg viewBox='0 0 800 200'><path d='M0 100H800' stroke='#617884'/>"
                for (j,path) in b.paths.enumerated() {
                    let color = ["#85dfcf","#ffa661","#bc9bf2","#f88c9d","#89baff"][j%5]
                    var points = ""
                    for (i,p) in path.enumerated() { points += "\(Double(i)*800/Double(max(1,path.count-1))),\(100-96*p) " }
                    html += "<polyline stroke='\(color)' fill='none' stroke-width='2.5' points='\(points)'/>"
                }
                html += "</svg>"
            }
            html += "</section>"
        }
        html += "<a href='report.json'>查看完整参数与分组</a></html>"
        try html.write(to:directory.appendingPathComponent("tracks.html"),atomically:true,encoding:.utf8)
    }
    static func run()throws {
        if CommandLine.arguments.dropFirst().elementsEqual(["--check-hq"]) {
            try testHQ(48000); try testHQ(96000); return
        }
        var args = CommandLine.arguments.dropFirst()
        func token()throws->String { guard let v = args.popFirst() else {throw Usage.arguments}; return v }
        func number()throws->Double {
            guard let x = Double(try token()),x.isFinite else { throw Usage.arguments }
            return x
        }
        let input = URL(fileURLWithPath:try token()), dst = URL(fileURLWithPath:try token(),isDirectory:true)
        let fm = FileManager.default
        guard !fm.fileExists(atPath:dst.path) else { throw Usage.existingDirectory }
        var start = 0.0, seconds = 12.0, options = R9.Options()
        var analyzeOnly = false, export = false, compare = false
        while !args.isEmpty {
            switch try token() {
            case "--start": start = try number()
            case "--seconds": seconds = try number()
            case "--yaw": options.yaw = try number()
            case "--width": options.width = try number()
            case "--spread": options.spread = try number()
            case "--send": options.send = try number()
            case "--motion": options.followMotion = true; options.anonymous = true
            case "--anonymous": options.anonymous = true
            case "--online": options.online = true
            case "--solver":
                let mode = try token()
                guard ["R9","R9-online"].contains(mode) else { throw Usage.arguments }
                options.online = mode=="R9-online"
            case "--scene": export = true
            case "--compare": compare = true
            case "--analyze": analyzeOnly = true
            case "--place":
                guard let id = Int(try token()),id>0,options.placements[id]==nil else { throw Usage.arguments }
                options.placements[id] = .init(azimuth:try number(),elevation:try number())
            default: throw Usage.arguments
            }
        }
        let file = try AVAudioFile(forReading:input,commonFormat:.pcmFormatFloat32,interleaved:false)
        let format = file.processingFormat, rate = Int(format.sampleRate)
        guard format.channelCount==2,[44100,48000,88200,96000,176400,192000].contains(rate) else { throw Usage.unsupportedStereo }
        guard seconds>0,seconds<=24,start>=0,start<Double(file.length)/format.sampleRate,
              options.width>0,options.width<=90,abs(options.yaw)<=180 else { throw Usage.arguments }
        let first = Int((start*format.sampleRate).rounded())
        let n = min(Int(file.length)-first,Int((seconds*format.sampleRate).rounded()))
        guard n>0,let buf = AVAudioPCMBuffer(pcmFormat:format,frameCapacity:AVAudioFrameCount(n)),
              let p = buf.floatChannelData else { throw Usage.arguments }
        file.framePosition = AVAudioFramePosition(first)
        try file.read(into:buf)
        guard Int(buf.frameLength)==n else { throw Usage.unsupportedStereo }
        let x = (0..<n).map{SIMD2<Float>(p[0][$0],p[1][$0])}
        var records = [Record](), stems = [(String,R9.PCM)]()
        let scene = try R9.analyze(x,rate:rate,options:options,inspect:{ start,b,ids in
            let tr = b.tracks
            records.append(Record(start48:start,ids:ids,solver:b.solver,method:tr.method,
                motionCenter:tr.motion?.center,motionSupport:tr.motion?.confidence,
                uncertain:tr.uncertain,turn:tr.probability,driftScores:tr.driftScores,paths:tr.paths,observed:tr.seen,objective:b.loss))
            if export {
                let direct = b.aggregate ?? b.images.reduce(R9.PCM(repeating:.zero,count:b.images.first?.count ?? 0)) { v,image in
                    zip(v,image).map{$0+$1}
                }
                if !direct.isEmpty { stems.append(("block-\(start)-direct",direct)) }
                for (j,id) in ids.enumerated() { stems.append(("block-\(start)-image-\(id)",b.images[j])) }
            }
        })
        for (id,move) in options.placements {
            guard scene.controls.contains(id),abs(move.azimuth)<=180,abs(move.elevation)<=90 else { throw R9.Failure.placement }
        }
        let stage = dst.absoluteURL.deletingLastPathComponent().appendingPathComponent(UUID().uuidString,isDirectory:true)
        try fm.createDirectory(at:stage,withIntermediateDirectories:false,attributes:[.posixPermissions:0o700])
        defer { try? fm.removeItem(at:stage) }
        var levels = [String:Double]()
        func save(_ name:String,_ pcm:R9.PCM,_ hz:Int)throws {
            // All comparison clips have equal duration. Measure directly on the
            // floating-point buffers to avoid an extra read through AVAudioFile.
            if compare && ["original","binaural","point-HQ","stereo-HQ"].contains(name) {
                let energy = pcm.reduce(0.0){$0+R9.norm(R9.V($1))}
                levels[name] = sqrt(max(energy,1e-30))
            }
            try write(pcm,hz,stage.appendingPathComponent(name+".wav"))
        }
        if export {
            try save("bed",scene.bed,rate)
            for (name,stem) in stems { try save(name,stem,48000) }
            for l in scene.lanes {
                // Raw little-endian Float32 mono, one full-length plane per rendered point.
                let name = "lane-\(l.id)-\(l.part).f32"
                try l.audio.withUnsafeBytes{try Data($0).write(to:stage.appendingPathComponent(name))}
            }
        }
        var gain:Float = 1
        if !analyzeOnly {
            var pcm = try R9.render(scene,options)
            let peak = pcm.reduce(Float(0)){max($0,abs($1.x),abs($1.y))}
            gain = min(1,Float(pow(10.0,-1.0/20))/max(1e-12,peak))
            for i in pcm.indices { pcm[i] *= gain }
            try save("binaural",pcm,rate)
            if compare {
                try save("original",x,rate)
                var base = options; base.placements = [:]; base.send = 0
                let stereo = R9.Scene(rate:rate,bed:x,lanes:[],peak:0,blocks:[])
                try save("stereo-HQ",R9.render(stereo,base),rate)
                var point = options; point.spread = 0
                try save("point-HQ",R9.render(R9.analyze(x,rate:rate,options:point),point),rate)
            }
        }
        let lanes = scene.lanes.map{Lane(id:$0.id,group:$0.group,part:$0.part,pan:$0.pan)}
        let report = Report(options:options,inputRate:rate,frameCount:n,startFrame:first,
            analysisRate:48000,trajectoryHop:R9.step,controls:scene.controls,lanes:lanes,
            blocks:records,remixPeak:scene.peak,hqRendered:!analyzeOnly,outputGain:gain)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted,.sortedKeys]
        try encoder.encode(report).write(to:stage.appendingPathComponent("report.json"))
        try page(report,stage,levels)
        try fm.moveItem(at:stage,to:dst.absoluteURL)
        print("R9",records.map{$0.solver},"groups",scene.controls,"lanes",lanes.count,"closure",scene.peak)
    }
    static func main() {
        do { try run() }
        catch {
            print("R9Lab --check-hq")
            print("R9Lab input.wav new-directory [--seconds 12] [--start 0] [--send 0.85] [--spread 1] [--width 45] [--yaw 0] [--place id az el] [--online] [--anonymous] [--motion] [--analyze] [--scene] [--compare]")
            print(error); exit(1)
        }
    }
}
