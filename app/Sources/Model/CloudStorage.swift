import Foundation

/// The app's folder in iCloud Drive (its ubiquity container, shown in the
/// Files app as "iCloud Drive › <app name>"), used instead of Documents when
/// "iCloud Drive に保存" is on.
///
/// Programs read their files from disk (the Go core opens them by path), so
/// every item of the container is kept downloaded: `CloudSync` asks for the
/// download of whatever iCloud has not brought to the device yet.
/// Downloaded packages (Documents/Modules) stay on the device.
enum CloudStorage {
    static let enabledKey = "useICloud"
    /// The container's Documents path, remembered so that the next launch
    /// can open it without waiting for iCloud.
    private static let cachedPathKey = "iCloudDocumentsPath"

    static var isEnabled: Bool { UserDefaults.standard.bool(forKey: enabledKey) }

    /// Signed in to iCloud (with iCloud Drive on for the app).
    static var isSignedIn: Bool { FileManager.default.ubiquityIdentityToken != nil }

    static let localDocuments = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0].standardizedFileURL

    /// The remembered Documents folder of the container, if it still exists.
    static var cachedDocuments: URL? {
        guard let path = UserDefaults.standard.string(forKey: cachedPathKey),
              FileManager.default.fileExists(atPath: path) else { return nil }
        return URL(fileURLWithPath: path, isDirectory: true).standardizedFileURL
    }

    /// Looks up (and creates) the container's Documents folder. Blocks, so it
    /// runs off the main thread; nil when iCloud is not available (signed
    /// out, or the app has no iCloud entitlement).
    static func resolveDocuments() async -> URL? {
        await Task.detached(priority: .userInitiated) { () -> URL? in
            guard let container = FileManager.default.url(forUbiquityContainerIdentifier: nil) else { return nil }
            let docs = container.appendingPathComponent("Documents", isDirectory: true).standardizedFileURL
            try? FileManager.default.createDirectory(at: docs, withIntermediateDirectories: true)
            UserDefaults.standard.set(docs.path, forKey: cachedPathKey)
            return docs
        }.value
    }

    /// The folder the workspace opens at launch.
    static var launchDirectory: URL {
        isEnabled ? (cachedDocuments ?? localDocuments) : localDocuments
    }

    /// Items of a workspace folder that move with it: everything except the
    /// downloaded packages of single-file programs and hidden files.
    static func movableItems(in dir: URL) -> [URL] {
        let urls = (try? FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil,
                                                                  options: [.skipsHiddenFiles])) ?? []
        return urls.filter { !(dir == localDocuments && $0.lastPathComponent == "Modules") }
    }

    /// Moves the items of `from` into `to` (into or out of iCloud), renaming
    /// on a name clash. Blocks; run it off the main thread. Returns the
    /// new URL of each moved item and the errors.
    static func moveItems(from: URL, to: URL, toCloud: Bool) -> (moved: [URL: URL], errors: [String]) {
        var moved: [URL: URL] = [:]
        var errors: [String] = []
        let fm = FileManager.default
        for item in movableItems(in: from) {
            var dest = to.appendingPathComponent(item.lastPathComponent)
            var n = 2
            while fm.fileExists(atPath: dest.path) {
                let base = item.deletingPathExtension().lastPathComponent
                let ext = item.pathExtension
                dest = to.appendingPathComponent(ext.isEmpty ? "\(base) \(n)" : "\(base) \(n).\(ext)")
                n += 1
            }
            do {
                if toCloud {
                    try fm.setUbiquitous(true, itemAt: item, destinationURL: dest)
                } else {
                    try fm.setUbiquitous(false, itemAt: item, destinationURL: dest)
                }
                moved[item.standardizedFileURL] = dest.standardizedFileURL
            } catch {
                errors.append("\(item.lastPathComponent): \(error.localizedDescription)")
            }
        }
        return (moved, errors)
    }
}

/// Watches the iCloud folder: downloads every item that is not on the device
/// yet, keeps the local version of a conflict, and reports changes.
@MainActor
final class CloudSync: NSObject {
    private let query = NSMetadataQuery()
    private let onChange: () -> Void
    private var refreshTask: Task<Void, Never>?

    init(onChange: @escaping () -> Void) {
        self.onChange = onChange
        super.init()
        query.searchScopes = [NSMetadataQueryUbiquitousDocumentsScope]
        query.predicate = NSPredicate(format: "%K LIKE '*'", NSMetadataItemFSNameKey)
        query.notificationBatchingInterval = 0.5
        NotificationCenter.default.addObserver(self, selector: #selector(update),
                                               name: .NSMetadataQueryDidFinishGathering, object: query)
        NotificationCenter.default.addObserver(self, selector: #selector(update),
                                               name: .NSMetadataQueryDidUpdate, object: query)
    }

    func start() { if !query.isStarted { query.start() } }

    func stop() { query.stop() }

    @objc private func update() {
        query.disableUpdates()
        defer { query.enableUpdates() }
        for case let item as NSMetadataItem in query.results {
            guard let url = item.value(forAttribute: NSMetadataItemURLKey) as? URL else { continue }
            let status = item.value(forAttribute: NSMetadataUbiquitousItemDownloadingStatusKey) as? String
            if status == NSMetadataUbiquitousItemDownloadingStatusNotDownloaded {
                try? FileManager.default.startDownloadingUbiquitousItem(at: url)
            }
            if item.value(forAttribute: NSMetadataUbiquitousItemHasUnresolvedConflictsKey) as? Bool == true {
                Self.keepCurrentVersion(of: url)
            }
        }
        scheduleRefresh() // items added, removed, changed or downloaded
    }

    /// The version on the device wins; the others are removed (they stay in
    /// the iCloud history only as long as the system keeps it).
    private static func keepCurrentVersion(of url: URL) {
        let coordinator = NSFileCoordinator(filePresenter: nil)
        coordinator.coordinate(writingItemAt: url, options: .forDeleting, error: nil) { url in
            for v in NSFileVersion.unresolvedConflictVersionsOfItem(at: url) ?? [] {
                v.isResolved = true
            }
            try? NSFileVersion.removeOtherVersionsOfItem(at: url)
        }
    }

    private func scheduleRefresh() {
        refreshTask?.cancel()
        refreshTask = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(300))
            guard !Task.isCancelled else { return }
            self?.onChange()
        }
    }
}
