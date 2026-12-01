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
    }

    func checkForUpdates() {
        guard canCheckForUpdates else { return }
        isInstalling = true
        updaterController.checkForUpdates(nil)
    }
}

extension UpdaterService: SPUUpdaterDelegate {
    nonisolated func updater(_ updater: SPUUpdater, didFindValidUpdate item: SUAppcastItem) {
        Task { @MainActor in
            self.updateAvailable = true
        }
    }

    nonisolated func updaterDidNotFindUpdate(_ updater: SPUUpdater, error: any Error) {
        Task { @MainActor in
            self.updateAvailable = false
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
        }
        // Keep the alert off scheduled checks; the sidebar Update button starts install.
        return false
    }

    nonisolated func standardUserDriverWillFinishUpdateSession() {
        Task { @MainActor in
            self.isInstalling = false
        }
    }
}
