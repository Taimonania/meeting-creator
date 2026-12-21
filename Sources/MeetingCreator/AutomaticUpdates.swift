import Foundation
import Sparkle

@MainActor
final class AutomaticUpdates: NSObject, SPUUpdaterDelegate {
    private let idleDelay: Duration
    private let retryInterval: Duration
    private let isAppIdle: () -> Bool
    private var idleSince = ContinuousClock.now
    private var pendingInstall: Task<Void, Never>?
    private(set) var isInstalling = false

    init(idleDelay: Duration = .seconds(180), retryInterval: Duration = .seconds(5), isAppIdle: @escaping () -> Bool) {
        self.idleDelay = idleDelay
        self.retryInterval = retryInterval
        self.isAppIdle = isAppIdle
    }

    func noteActivity() { idleSince = .now }

    func updater(_ updater: SPUUpdater, willInstallUpdateOnQuit item: SUAppcastItem,
                 immediateInstallationBlock install: @escaping () -> Void) -> Bool {
        let allowed = { [weak updater] in
            guard let updater else { return false }
            return updater.automaticallyChecksForUpdates && updater.automaticallyDownloadsUpdates
        }
        guard allowed() else { return false }
        installWhenIdle(allowed: allowed, install: install)
        return true
    }

    func updater(_ updater: SPUUpdater, didFinishUpdateCycleFor updateCheck: SPUUpdateCheck, error: (any Error)?) {
        pendingInstall?.cancel()
        pendingInstall = nil
        isInstalling = false
    }

    func installWhenIdle(allowed: @escaping () -> Bool, install: @escaping () -> Void) {
        pendingInstall?.cancel()
        noteActivity()
        pendingInstall = Task { [weak self, retryInterval] in
            while !Task.isCancelled, self?.installIfReady(allowed: allowed, install: install) == false {
                try? await Task.sleep(for: retryInterval)
            }
        }
    }

    private func installIfReady(allowed: () -> Bool, install: () -> Void) -> Bool {
        guard allowed(), isAppIdle() else {
            noteActivity()
            return false
        }
        guard idleSince.duration(to: .now) >= idleDelay else { return false }
        isInstalling = true
        install()
        return true
    }
}
