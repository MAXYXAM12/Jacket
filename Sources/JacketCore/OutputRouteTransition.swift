/// A prefix belongs to a particular preparation, even if another endpoint
/// accepts its format. A settled, same-rate buffer is safe to reuse.
public enum OutputRouteTransition {
    public enum Action: Equatable { case idle, reload, reuse }

    public static func action(hasPrepared: Bool, wasLoading: Bool, hadPrefix: Bool,
                              preparedRate: Double?, targetRate: Double) -> Action {
        if wasLoading || hadPrefix { return .reload }
        guard hasPrepared else { return .idle }
        guard let preparedRate, preparedRate.isFinite, targetRate.isFinite,
              preparedRate > 0, targetRate > 0, abs(preparedRate - targetRate) < 0.5 else { return .reload }
        return .reuse
    }
}
