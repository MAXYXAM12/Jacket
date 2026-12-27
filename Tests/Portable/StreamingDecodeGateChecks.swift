import Foundation

@main enum StreamingDecodeGateChecks {
    static func main() {
        let gate = StreamingDecodeGate(leadSeconds:24)
        precondition(gate.permitsPreparation(at:24) && !gate.permitsPreparation(at:24.01))
        let started = DispatchSemaphore(value:0), finished = DispatchSemaphore(value:0)
        DispatchQueue.global().async {
            started.signal()
            precondition(gate.awaitPermission(at:70,cancelled:{ false }))
            finished.signal()
        }
        precondition(started.wait(timeout:.now()+1) == .success)
        precondition(finished.wait(timeout:.now()+0.025) == .timedOut)
        gate.orient(to:65)
        precondition(finished.wait(timeout:.now()+1) == .success)
        gate.orient(to:10)
        precondition(!gate.permitsPreparation(at:70))
        precondition(!gate.awaitPermission(at:70,cancelled:{ true }))
        precondition(!gate.permitsPreparation(at:.infinity))
        print("Streaming DSP lead: wait, seek wake, backwards cursor and cancellation passed")
    }
}
