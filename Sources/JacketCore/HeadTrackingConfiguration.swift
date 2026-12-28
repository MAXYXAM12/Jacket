import Foundation

/// Only capture-side parameters belong here: renderer follow, geometry and
/// manual yaw changes must not reconfigure or restart Vision/CoreMotion.
public struct HeadTrackingConfiguration: Equatable, Sendable {
    public let source: SpatialTrackerSource?
    public let sensitivity: Double
    public let maxYaw: Double
    public let minCutoff: Double
    public let beta: Double
    public let derivativeCutoff: Double

    public init(settings s: SpatialSettings, previewing: Bool = false) {
        let active = !previewing && s.enabled && s.layout.usesHeadTracking &&
            s.trackingEnabled && !s.manualYawEnabled && s.trackerSource != .system
        source = active ? s.trackerSource : nil
        sensitivity = active ? s.sensitivity : 0
        maxYaw = active ? s.maxYawDeg : 0
        minCutoff = active ? s.oneEuroMinCutoff : 0
        beta = active ? s.oneEuroBeta : 0
        derivativeCutoff = active ? s.oneEuroDerivativeCutoff : 0
    }
}
