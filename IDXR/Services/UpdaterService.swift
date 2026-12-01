import Combine
import Foundation
import Sparkle

@MainActor
final class UpdaterService: NSObject, ObservableObject {
    static let shared = UpdaterService()

    @Published private(set) var updateAvailable = false
    @Published private(set) var canCheckForUpdates = false
    @Published private(set) var isInstalling = false

    private var updaterController: SPUStandardUpdaterController!
    private var canCheckCancellable: AnyCancellable?
    private var checkingOnLaunch = false

    private override init() {
        super.init()
        updaterController = SPUStandardUpdaterController(
            startingUpdater: true,
            updaterDelegate: self,
            userDriverDelegate: self
        )
        canCheckCancellable = updaterController.updater.publisher(for: \.canCheckForUpdates)
            .receive(on: RunLoop.main)
            .sink { [weak self] value in
                self?.canCheckForUpdates = value
            }
        // Sparkle's timer alone is not enough — probe as soon as the updater is ready.
        DispatchQueue.main.async { [weak self] in
            self?.checkInBackground()
        }
    }

    /// Silent feed check used on launch / when the window becomes active.
    func checkInBackground() {
        guard !isInstalling else { return }
        let updater = updaterController.updater
        guard !updater.sessionInProgress else { return }
        checkingOnLaunch = true
        updater.checkForUpdatesInBackground()
    }

    func checkForUpdates() {
        guard canCheckForUpdates || updateAvailable else { return }
        isInstalling = true
        updaterController.checkForUpdates(nil)
    }
}

extension UpdaterService: SPUUpdaterDelegate {
    nonisolated func updater(_ updater: SPUUpdater, didFindValidUpdate item: SUAppcastItem) {
        Task { @MainActor in
            self.updateAvailable = true
            self.checkingOnLaunch = false
        }
    }

    nonisolated func updaterDidNotFindUpdate(_ updater: SPUUpdater, error: any Error) {
        Task { @MainActor in
            self.updateAvailable = false
            self.checkingOnLaunch = false
        }
    }

    nonisolated func updaterDidNotFindUpdate(_ updater: SPUUpdater) {
        Task { @MainActor in
            self.updateAvailable = false
            self.checkingOnLaunch = false
        }
    }
}

extension UpdaterService: SPUStandardUserDriverDelegate {
    nonisolated func standardUserDriverShouldHandleShowingScheduledUpdate(
        _ update: SUAppcastItem,
        andInImmediateFocus immediateFocus: Bool
    ) -> Bool {
        Task { @MainActor in
            self.updateAvailable = true
            self.checkingOnLaunch = false
        }
        // Sidebar Update button owns the install UI.
        return false
    }

    nonisolated func standardUserDriverWillHandleShowingUpdate(
        _ handleShowingUpdate: Bool,
        forUpdate update: SUAppcastItem,
        state: SPUUserUpdateState
    ) {
        Task { @MainActor in
            self.updateAvailable = true
            self.checkingOnLaunch = false
        }
    }

    nonisolated func standardUserDriverWillFinishUpdateSession() {
        Task { @MainActor in
            self.isInstalling = false
        }
    }
}
