import Foundation

/// Politique initiale prudente, mesurable et indépendante des frameworks UI.
/// Les chiffres sont des plafonds, pas une mesure de l'empreinte du processus.
struct RenderEnergyProfile: Equatable, Sendable {
    enum Thermal: Int, Sendable { case nominal, fair, serious, critical }
    let surfaceBytes: Int
    let drawableBytes: Int
    let idlePoolBytes: Int
    let inkRasterBytes: Int
    let maxDrawableLayers: Int
    let tileBatch: Int
    let allowed: Bool

    static func make(memoryBytes: UInt64, lowPower: Bool, thermal: Thermal,
                     active: Bool, pressure: Bool, availableBytes: UInt64? = nil) -> Self {
        let mib = 1024 * 1024
        let criticalHeadroom = availableBytes.map { $0 < UInt64(128 * mib) } ?? false
        guard active, thermal.rawValue < Thermal.serious.rawValue else {
            return .init(surfaceBytes: 0, drawableBytes: 0, idlePoolBytes: 0, inkRasterBytes: 0,
                         maxDrawableLayers: 0, tileBatch: 1, allowed: false)
        }
        // Low headroom refuses new Metal surfaces without disabling the
        // profile globally (the next demand may see recovered headroom).
        let constrained = availableBytes.map { $0 < UInt64(256 * mib) } ?? false
        let compact = memoryBytes < 6 * 1024 * 1024 * 1024 || lowPower || pressure || constrained
        let warm = thermal == .fair
        let surfaces = compact ? 24 : warm ? 40 : 64
        let drawables = compact ? 24 : warm ? 40 : 64
        let pool = pressure ? 0 : compact || warm ? 2 : 8
        return .init(surfaceBytes: criticalHeadroom ? 0 : surfaces * mib,
                     drawableBytes: criticalHeadroom ? 0 : drawables * mib,
                     idlePoolBytes: criticalHeadroom ? 0 : pool * mib,
                     inkRasterBytes: criticalHeadroom ? 0 : (compact ? 16 : warm ? 32 : 48) * mib,
                     maxDrawableLayers: criticalHeadroom ? 0 : compact ? 12 : warm ? 20 : 32,
                     tileBatch: compact || warm ? 1 : 2, allowed: true)
    }
}
