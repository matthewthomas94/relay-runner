import AppKit
import Foundation
import Observation
import Sparkle

extension Notification.Name {
    static let relayRunnerWillRelaunchForUpdate = Notification.Name("relayRunnerWillRelaunchForUpdate")
}

@MainActor
@Observable
final class RelayUpdaterController: NSObject, SPUUpdaterDelegate {
    private(set) var availableVersion: String?
    @ObservationIgnored var dismissWorkspaceForUpdate: @MainActor () -> Void = {}
    private var standardUpdaterController: SPUStandardUpdaterController?
    private let prepareForRelaunch: () -> Void
    private let focusUpdateUI: @MainActor () -> Void
    private let scheduleUpdateUIFocus: @MainActor (@escaping @MainActor () -> Void) -> Void
    private let checkForUpdatesOverride: (@MainActor () -> Void)?
    private let checkForUpdateInformationOverride: (@MainActor () -> Void)?
    private let scheduleRelaunchContinuation: @MainActor (@escaping @MainActor () -> Void) -> Void
    private var didPrepareForRelaunch = false
    /// RR-609: why the latest update cycle failed, if it did.
    private(set) var lastCheckError: String?
    @ObservationIgnored private var updateInformationWaiters: [CheckedContinuation<Void, Never>] = []
    @ObservationIgnored private var updateInformationGeneration = 0
    nonisolated static let updateInformationTimeout: TimeInterval = 30

    init(
        installerContext: RelayInstallerContext?,
        bundleURL: URL = Bundle.main.bundleURL,
        prepareForRelaunch: @escaping () -> Void = {},
        focusUpdateUI: @escaping @MainActor () -> Void = RelayUpdaterController.focusUpdateUI,
        scheduleUpdateUIFocus: @escaping @MainActor (@escaping @MainActor () -> Void) -> Void =
            RelayUpdaterController.scheduleUpdateUIFocus,
        checkForUpdatesOverride: (@MainActor () -> Void)? = nil,
        checkForUpdateInformationOverride: (@MainActor () -> Void)? = nil,
        scheduleRelaunchContinuation: @escaping @MainActor (@escaping @MainActor () -> Void) -> Void =
            RelayUpdaterController.scheduleRelaunchContinuation
    ) {
        self.prepareForRelaunch = prepareForRelaunch
        self.focusUpdateUI = focusUpdateUI
        self.scheduleUpdateUIFocus = scheduleUpdateUIFocus
        self.checkForUpdatesOverride = checkForUpdatesOverride
        self.checkForUpdateInformationOverride = checkForUpdateInformationOverride
        self.scheduleRelaunchContinuation = scheduleRelaunchContinuation
        super.init()

        guard Self.shouldStartAutomatically(
            installerContext: installerContext,
            bundleURL: bundleURL
        ) else {
            return
        }

        standardUpdaterController = SPUStandardUpdaterController(
            startingUpdater: true,
            updaterDelegate: self,
            userDriverDelegate: nil
        )
        if let updater = standardUpdaterController?.updater, updater.automaticallyChecksForUpdates {
            updater.checkForUpdatesInBackground()
        }
    }

    func checkForUpdates() {
        guard checkForUpdatesOverride != nil || standardUpdaterController != nil else {
            NSLog("[RelayRunner] Sparkle updater is unavailable outside the installed app.")
            return
        }

        dismissWorkspaceForUpdate()
        focusUpdateUI()
        if let checkForUpdatesOverride {
            checkForUpdatesOverride()
        } else {
            standardUpdaterController?.checkForUpdates(nil)
        }
        scheduleUpdateUIFocus(focusUpdateUI)
    }

    /// Quietly refreshes `availableVersion` without showing Sparkle UI.
    func checkForUpdateInformation() {
        if let checkForUpdateInformationOverride {
            checkForUpdateInformationOverride()
        } else if let updater = standardUpdaterController?.updater, updater.automaticallyChecksForUpdates {
            updater.checkForUpdateInformation()
        }
    }

    /// RR-609: Sparkle runs only in the installed copy, so only it can check or install.
    var canUpdate: Bool {
        standardUpdaterController != nil || checkForUpdateInformationOverride != nil
    }

    /// RR-609: a quiet check that Relay App asked for, whether or not
    /// automatic checks are on. Returns once Sparkle finishes the cycle and
    /// `availableVersion` holds its answer, or after
    /// `updateInformationTimeout`. Concurrent callers share one check.
    func refreshUpdateInformation(timeout: TimeInterval = RelayUpdaterController.updateInformationTimeout) async {
        guard canUpdate else { return }
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            updateInformationWaiters.append(continuation)
            guard updateInformationWaiters.count == 1 else { return }
            lastCheckError = nil
            updateInformationGeneration += 1
            let generation = updateInformationGeneration
            DispatchQueue.main.asyncAfter(deadline: .now() + timeout) { [weak self] in
                Task { @MainActor in
                    guard let self, self.updateInformationGeneration == generation,
                          !self.updateInformationWaiters.isEmpty else { return }
                    self.finishUpdateInformation(error: "Sparkle did not answer within \(Int(timeout)) seconds.")
                }
            }
            if let checkForUpdateInformationOverride {
                checkForUpdateInformationOverride()
            } else {
                // A cycle already running answers the waiters when it ends.
                standardUpdaterController?.updater.checkForUpdateInformation()
            }
        }
    }

    func finishUpdateInformation(error: String?) {
        lastCheckError = error
        let waiters = updateInformationWaiters
        updateInformationWaiters = []
        waiters.forEach { $0.resume() }
    }

    func prepareForSparkleRelaunch() {
        guard !didPrepareForRelaunch else { return }
        didPrepareForRelaunch = true

        NSLog("[RelayRunner] Sparkle will relaunch Relay Runner; stopping bundled services first.")
        NotificationCenter.default.post(name: .relayRunnerWillRelaunchForUpdate, object: nil)
        prepareForRelaunch()
    }

    func postponeRelaunchUntilPrepared(continueRelaunch: @escaping @MainActor () -> Void) -> Bool {
        prepareForSparkleRelaunch()
        scheduleRelaunchContinuation(continueRelaunch)
        return true
    }

    func updater(
        _ updater: SPUUpdater,
        shouldPostponeRelaunchForUpdate item: SUAppcastItem,
        untilInvokingBlock installHandler: @escaping () -> Void
    ) -> Bool {
        postponeRelaunchUntilPrepared(continueRelaunch: installHandler)
    }

    func updaterWillRelaunchApplication(_ updater: SPUUpdater) {
        prepareForSparkleRelaunch()
    }

    func updater(_ updater: SPUUpdater, didAbortWithError error: Error) {
        NSLog("[RelayRunner] Sparkle update failed: \(error.localizedDescription)")
    }

    func updater(_ updater: SPUUpdater, didFinishUpdateCycleFor updateCheck: SPUUpdateCheck, error: Error?) {
        guard let error = error as NSError?,
              !(error.domain == SUSparkleErrorDomain && error.code == 1001) // SUNoUpdateError
        else {
            finishUpdateInformation(error: nil)
            return
        }
        finishUpdateInformation(error: error.localizedDescription)
    }

    func updater(_ updater: SPUUpdater, didFindValidUpdate item: SUAppcastItem) {
        availableVersion = item.isInformationOnlyUpdate ? nil : item.displayVersionString
    }

    func updaterDidNotFindUpdate(_ updater: SPUUpdater) {
        availableVersion = nil
    }

    func updater(
        _ updater: SPUUpdater,
        userDidMake choice: SPUUserUpdateChoice,
        forUpdate updateItem: SUAppcastItem,
        state: SPUUserUpdateState
    ) {
        if choice == .skip { availableVersion = nil }
    }

    nonisolated static func shouldStartAutomatically(
        installerContext: RelayInstallerContext?,
        bundleURL: URL,
        applicationsURLs: [URL] = RelayInstallerContext.installDirectories
    ) -> Bool {
        // A standard account's copy in ~/Applications updates like /Applications.
        installerContext == nil
            && RelayInstallerContext.isInstalledCopy(bundleURL, directories: applicationsURLs)
    }

    private static func focusUpdateUI() {
        NSApp.activate(ignoringOtherApps: true)
        for window in NSApp.windows where window.isVisible && !window.ignoresMouseEvents {
            window.orderFrontRegardless()
        }
    }

    private static func scheduleUpdateUIFocus(_ focus: @escaping @MainActor () -> Void) {
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.2) {
            Task { @MainActor in
                focus()
            }
        }
    }

    private static func scheduleRelaunchContinuation(_ continueRelaunch: @escaping @MainActor () -> Void) {
        DispatchQueue.main.async {
            Task { @MainActor in
                continueRelaunch()
            }
        }
    }
}
