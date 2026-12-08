import Foundation

/// Politique initiale prudente, mesurable et indépendante des frameworks UI.
/// Les chiffres sont des plafonds, pas une mesure de l'empreinte du processus.
struct RenderEnergyProfile: Equatable, Sendable {
    enum Thermal: Int, Sendable { case nominal, fair, serious, critical }
    let surfaceBytes: Int
    let drawableBytes: Int
    let idlePoolBytes: Int
    let tileBatch: Int
    let allowed: Bool

    static func make(memoryBytes: UInt64, lowPower: Bool, thermal: Thermal,
                     active: Bool, pressure: Bool) -> Self {
        let mib = 1024 * 1024
        guard active, thermal.rawValue < Thermal.serious.rawValue else {
            return .init(surfaceBytes: 0, drawableBytes: 0, idlePoolBytes: 0, tileBatch: 1, allowed: false)
        }
        let compact = memoryBytes < 6 * 1024 * 1024 * 1024 || lowPower || pressure
        let warm = thermal == .fair
        let surfaces = compact ? 24 : warm ? 40 : 64
        let drawables = compact ? 24 : warm ? 40 : 64
        let pool = pressure ? 0 : compact || warm ? 2 : 8
        return .init(surfaceBytes: surfaces * mib, drawableBytes: drawables * mib,
                     idlePoolBytes: pool * mib, tileBatch: compact || warm ? 1 : 2, allowed: true)
    }
}
