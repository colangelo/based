import Combine
import Foundation
import Sparkle

/// Updates through Sparkle from Based's own feed on the tailnet Gitea (`UpdatePolicy`). The feed and every archive
/// are EdDSA-signed with the key whose public half is SUPublicEDKey, and `just publish-update` is the only thing that
/// signs one. Off, with the reason in `refusal`, unless every condition in `UpdatePolicy` holds.
final class AppUpdater: NSObject, ObservableObject {
    static let shared = AppUpdater()

    /// False while a check or an update is already under way, and while updates are off.
    @Published private(set) var canCheckForUpdates = false
    /// Why updates are off; nil when they're on.
    let refusal: String?

    private var controller: SPUStandardUpdaterController?
    private let feed: String?

    /// Sparkle's own defaults key for `automaticallyDownloadsUpdates`.
    private static let sparkleDownloadsKey = "SUAutomaticallyUpdate"
    /// The user's download setting while `installUpdateNow` has it on: written before the switch, so a crash or a kill
    /// in between leaves it to be put back at the next launch (security, review of 6e242e1, P3).
    private static let savedDownloadsKey = "basedSavedAutomaticDownloads"

    /// Puts back a download setting a crashed or killed `installUpdateNow` left switched on, before Sparkle reads it.
    private static func restoreInterruptedDownloadsSetting() {
        let defaults = UserDefaults.standard
        guard let saved = defaults.object(forKey: savedDownloadsKey) as? Bool else { return }
        defaults.set(saved, forKey: sparkleDownloadsKey)
        defaults.removeObject(forKey: savedDownloadsKey)
    }

    private override init() {
        Self.restoreInterruptedDownloadsSetting()
        let bundle = Bundle.main
        let info = bundle.infoDictionary ?? [:]
        refusal = UpdatePolicy.refusal(info: info, bundleID: bundle.bundleIdentifier, inBundle: bundle.bundleURL.pathExtension == "app")
        feed = info["SUFeedURL"] as? String
        super.init()
        guard refusal == nil else { return }
        let controller = SPUStandardUpdaterController(startingUpdater: false, updaterDelegate: self, userDriverDelegate: nil)
        self.controller = controller
        controller.updater.publisher(for: \.canCheckForUpdates)
            .assign(to: &$canCheckForUpdates)
        controller.startUpdater()
        // The Info.plist feed only: never one left in the user defaults.
        _ = controller.updater.clearFeedURLFromUserDefaults()
    }

    var isAvailable: Bool { controller != nil }

    /// Whether Sparkle checks the feed once a day in the background.
    var automaticallyChecksForUpdates: Bool {
        get { controller?.updater.automaticallyChecksForUpdates ?? false }
        set {
            objectWillChange.send()
            controller?.updater.automaticallyChecksForUpdates = newValue
        }
    }

    /// Whether the bundle lets updates install without asking (SUAllowsAutomaticUpdates).
    var allowsAutomaticUpdates: Bool { controller?.updater.allowsAutomaticUpdates ?? false }

    /// Whether a found update downloads and installs without asking.
    var automaticallyDownloadsUpdates: Bool {
        get { controller?.updater.automaticallyDownloadsUpdates ?? false }
        set {
            objectWillChange.send()
            controller?.updater.automaticallyDownloadsUpdates = newValue
        }
    }

    func checkForUpdates() {
        controller?.checkForUpdates(nil)
    }

    /// The user's own download setting, held while `installUpdateNow` checks, then put back.
    private var savedAutomaticDownloads: Bool?
    /// Set by `installUpdateNow` until its update installs, or until the check finds none or fails.
    private var installsNow = false

    /// `based update --yes`: checks now, and a found update downloads, installs and relaunches Based without a click
    /// (unsaved files still ask, as at any quit). Sparkle verifies the feed and the archive as for every update. Only
    /// where the bundle lets updates install without asking (SUAllowsAutomaticUpdates); otherwise the usual check.
    func installUpdateNow() {
        guard let updater = controller?.updater, updater.allowsAutomaticUpdates, updater.canCheckForUpdates else {
            checkForUpdates()
            return
        }
        if savedAutomaticDownloads == nil {
            savedAutomaticDownloads = updater.automaticallyDownloadsUpdates
            UserDefaults.standard.set(updater.automaticallyDownloadsUpdates, forKey: Self.savedDownloadsKey)
        }
        installsNow = true
        updater.automaticallyDownloadsUpdates = true
        updater.checkForUpdatesInBackground()
    }

    private func restoreAutomaticDownloads(_ updater: SPUUpdater) {
        guard let saved = savedAutomaticDownloads else { return }
        savedAutomaticDownloads = nil
        updater.automaticallyDownloadsUpdates = saved
        UserDefaults.standard.removeObject(forKey: Self.savedDownloadsKey)
    }
}

extension AppUpdater: @MainActor SPUUpdaterDelegate {
    func feedURLString(for updater: SPUUpdater) -> String? { feed }

    /// After `installUpdateNow`, a downloaded update installs and relaunches at once instead of at the next quit.
    func updater(_ updater: SPUUpdater, willInstallUpdateOnQuit item: SUAppcastItem,
                 immediateInstallationBlock immediateInstallHandler: @escaping () -> Void) -> Bool {
        guard installsNow else { return false }
        installsNow = false
        restoreAutomaticDownloads(updater)
        immediateInstallHandler()
        return true
    }

    /// The check is over: the user's download setting goes back as it was (a found update stays downloaded).
    func updater(_ updater: SPUUpdater, didFinishUpdateCycleFor updateCheck: SPUUpdateCheck, error: (any Error)?) {
        restoreAutomaticDownloads(updater)
    }

    /// Nothing to install: a later scheduled update must not install at once.
    func updaterDidNotFindUpdate(_ updater: SPUUpdater) {
        installsNow = false
    }

    func updater(_ updater: SPUUpdater, didAbortWithError error: any Error) {
        installsNow = false
    }

    /// An appcast item whose archive is anywhere but the updates repo is refused before it downloads.
    func updater(_ updater: SPUUpdater, shouldProceedWithUpdate updateItem: SUAppcastItem, updateCheck: SPUUpdateCheck) throws {
        // Deltas aren't published; one in the feed must point at the updates repo too.
        let deltas = (updateItem.deltaUpdates ?? [:]).values.map(\.fileURL)
        guard let url = updateItem.fileURL, UpdatePolicy.isAllowed(url),
              deltas.allSatisfy({ $0.map { UpdatePolicy.isAllowed($0) } == true }) else {
            throw NSError(domain: "ac.based.update", code: 1,
                          userInfo: [NSLocalizedDescriptionKey: "The update’s archive isn’t on the Based updates repository."])
        }
    }
}
