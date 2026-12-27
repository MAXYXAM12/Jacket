@main enum PoseFreshnessChecks {
    static func main() {
        var state = PoseFreshness()
        precondition(!state.expireIfNeeded(at:100))
        state.receive(at:1)
        precondition(!state.expireIfNeeded(at:1.5))
        state.receive(at:0.1)
        state.receive(at:.infinity)
        precondition(state.expireIfNeeded(at:1.7) && state.expired)
        precondition(!state.expireIfNeeded(at:1.9))
        state.receive(at:2)
        precondition(!state.expired && !state.expireIfNeeded(at:2.5))
        precondition(state.expireIfNeeded(at:3))
        print("Head-pose expiry: pause, stale latch, reacquisition and invalid clocks passed")
    }
}
