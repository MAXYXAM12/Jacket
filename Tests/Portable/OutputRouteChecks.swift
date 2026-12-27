@main enum OutputRouteChecks {
    static func main() {
        typealias Route = OutputRouteTransition
        precondition(Route.action(hasPrepared: false, wasLoading: false, hadPrefix: false,
                                  preparedRate: nil, targetRate: 48000) == .idle)
        precondition(Route.action(hasPrepared: false, wasLoading: true, hadPrefix: false,
                                  preparedRate: nil, targetRate: 44100) == .reload)
        precondition(Route.action(hasPrepared: true, wasLoading: false, hadPrefix: true,
                                  preparedRate: 88200, targetRate: 88200) == .reload)
        precondition(Route.action(hasPrepared: true, wasLoading: true, hadPrefix: true,
                                  preparedRate: 88200, targetRate: 96000) == .reload)
        precondition(Route.action(hasPrepared: true, wasLoading: false, hadPrefix: false,
                                  preparedRate: 88200, targetRate: 44100) == .reload)
        precondition(Route.action(hasPrepared: true, wasLoading: false, hadPrefix: false,
                                  preparedRate: 96000, targetRate: 96000) == .reuse)
        print("Route transition decisions: 6 passed")
    }
}
