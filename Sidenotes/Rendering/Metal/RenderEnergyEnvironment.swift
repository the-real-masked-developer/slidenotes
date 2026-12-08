#if !targetEnvironment(simulator)
import UIKit
import Combine
import Observation

/// Un seul observateur des événements système pour tout le moteur
/// expérimental. Aucune surveillance périodique ni capteur supplémentaire.
@available(iOS 26.0, macCatalyst 26.0, *)
@MainActor @Observable
final class RenderEnergyEnvironment {
    static let shared = RenderEnergyEnvironment()
    private(set) var profile: RenderEnergyProfile
    private(set) var pressureEpoch: UInt64 = 0
    @ObservationIgnored private var pressure = false
    @ObservationIgnored private var active: Bool
    @ObservationIgnored private var observers: [AnyCancellable] = []

    private init() {
        active = UIApplication.shared.applicationState == .active
        profile = Self.makeProfile(active: active, pressure: false)
        apply()
        observe(UIApplication.didReceiveMemoryWarningNotification) { owner in
            owner.pressure = true
            owner.pressureEpoch &+= 1
            owner.apply()
        }
        observe(UIApplication.willResignActiveNotification) { owner in
            owner.active = false
            owner.apply()
        }
        observe(UIApplication.didBecomeActiveNotification) { owner in
            owner.active = true
            owner.pressure = false
            owner.apply()
        }
        observe(ProcessInfo.thermalStateDidChangeNotification) { $0.apply() }
        observe(Notification.Name.NSProcessInfoPowerStateDidChange) { $0.apply() }
    }

    private func observe(_ name: Notification.Name, action: @escaping @MainActor (RenderEnergyEnvironment) -> Void) {
        let observer = NotificationCenter.default.publisher(for: name)
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in
                MainActor.assumeIsolated {
                    if let self { action(self) }
                }
            }
        observers.append(observer)
    }

    private static func makeProfile(active: Bool, pressure: Bool) -> RenderEnergyProfile {
        let process = ProcessInfo.processInfo
        let thermal = RenderEnergyProfile.Thermal(rawValue: process.thermalState.rawValue) ?? .serious
        return .make(memoryBytes: process.physicalMemory, lowPower: process.isLowPowerModeEnabled,
                     thermal: thermal, active: active, pressure: pressure)
    }

    private func apply() {
        let next = Self.makeProfile(active: active, pressure: pressure)
        MarkerSurfaceBudget.shared.setLimit(next.surfaceBytes)
        MarkerSurfaceBudget.drawables.setLimit(next.drawableBytes)
        MetalBufferPool.shared.setIdleLimit(next.idlePoolBytes)
        RenderEnergyScheduler.shared.setEnvironmentAllowed(next.allowed)
        RenderEnergyScheduler.drawableAdmission.setEnvironmentAllowed(next.allowed)
        if profile != next {
            if MarkerSurfaceBudget.shared.bytes > next.surfaceBytes ||
                MarkerSurfaceBudget.drawables.bytes > next.drawableBytes {
                pressureEpoch &+= 1
            }
            profile = next
        }
    }
}
#endif
