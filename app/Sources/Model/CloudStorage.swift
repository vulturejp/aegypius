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
    static func moveItems(from: URL, to: URL, toCloud: Bool,
                          progress: (_ done: Int, _ total: Int) -> Void = { _, _ in }) -> (moved: [URL: URL], errors: [String]) {
        var moved: [URL: URL] = [:]
        var errors: [String] = []
        let fm = FileManager.default
        let items = movableItems(in: from)
        progress(0, items.count)
        for (i, item) in items.enumerated() {
            defer { progress(i + 1, items.count) }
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
///
/// Everything runs on a private queue: while iCloud uploads or downloads,
/// the query reports progress for every item (thousands with a project's
/// vendor folder) every half second, which kept the main thread busy and
/// froze the app. Only the items in each update are looked at, and the main
/// thread hears only of what it shows: items added or removed (or brought to
/// the device), and how many are still uploading.
final class CloudSync: NSObject, @unchecked Sendable {
    private let query = NSMetadataQuery()
    private let queue: OperationQueue = {
        let q = OperationQueue()
        q.maxConcurrentOperationCount = 1
        q.qualityOfService = .utility
        q.name = "CloudSync"
        return q
    }()
    private let onChange: @MainActor () -> Void
    private let onStatus: @MainActor (_ uploads: Int, _ downloads: Set<String>) -> Void
    private var observers: [NSObjectProtocol] = []

    // Accessed on `queue` only.
    private var notUploaded: Set<URL> = []
    private var notDownloaded: Set<URL> = []
    private var lastReportedUploads = -1
    private var lastReportedDownloads: Set<URL>?

    /// `onChange`: the folder's listing may have changed. `onStatus`: the
    /// number of items not uploaded yet and the paths of those not on the
    /// device yet, when they change (after the first gathering).
    init(onChange: @escaping @MainActor () -> Void,
         onStatus: @escaping @MainActor (_ uploads: Int, _ downloads: Set<String>) -> Void = { _, _ in }) {
        self.onChange = onChange
        self.onStatus = onStatus
        super.init()
        query.searchScopes = [NSMetadataQueryUbiquitousDocumentsScope]
        query.predicate = NSPredicate(format: "%K LIKE '*'", NSMetadataItemFSNameKey)
        query.notificationBatchingInterval = 0.5
        query.operationQueue = queue
        let center = NotificationCenter.default
        observers = [
            center.addObserver(forName: .NSMetadataQueryDidFinishGathering, object: query, queue: nil) { [weak self] _ in
                self?.gathered()
            },
            center.addObserver(forName: .NSMetadataQueryDidUpdate, object: query, queue: nil) { [weak self] note in
                self?.updated(note)
            },
        ]
    }

    deinit {
        observers.forEach(NotificationCenter.default.removeObserver)
    }

    /// The query is started and stopped on its operation queue.
    func start() {
        queue.addOperation { [query] in if !query.isStarted { query.start() } }
    }

    func stop() {
        queue.addOperation { [query] in query.stop() }
    }

    private func gathered() {
        query.disableUpdates()
        defer { query.enableUpdates() }
        notUploaded = []
        notDownloaded = []
        for case let item as NSMetadataItem in query.results {
            handle(item)
        }
        report(listingChanged: true)
    }

    private func updated(_ note: Notification) {
        let info = note.userInfo ?? [:]
        let added = info[NSMetadataQueryUpdateAddedItemsKey] as? [NSMetadataItem] ?? []
        let changed = info[NSMetadataQueryUpdateChangedItemsKey] as? [NSMetadataItem] ?? []
        let removed = info[NSMetadataQueryUpdateRemovedItemsKey] as? [NSMetadataItem] ?? []
        var listingChanged = !added.isEmpty || !removed.isEmpty
        for item in removed {
            guard let url = Self.url(of: item) else { continue }
            notUploaded.remove(url)
            notDownloaded.remove(url)
        }
        for item in added + changed {
            if handle(item) { listingChanged = true }
        }
        report(listingChanged: listingChanged)
    }

    /// Records the item's state and asks for its download or resolves its
    /// conflict. Returns true when it has just been brought to the device.
    @discardableResult
    private func handle(_ item: NSMetadataItem) -> Bool {
        guard let url = Self.url(of: item) else { return false }
        if item.value(forAttribute: NSMetadataItemContentTypeKey) as? String == "public.folder" {
            return false // folders: only their files are uploaded and downloaded
        }
        if item.value(forAttribute: NSMetadataUbiquitousItemIsUploadedKey) as? Bool == false {
            notUploaded.insert(url)
        } else {
            notUploaded.remove(url)
        }
        var arrived = false
        let status = item.value(forAttribute: NSMetadataUbiquitousItemDownloadingStatusKey) as? String
        if status == NSMetadataUbiquitousItemDownloadingStatusNotDownloaded {
            if notDownloaded.insert(url).inserted {
                try? FileManager.default.startDownloadingUbiquitousItem(at: url)
            }
        } else if notDownloaded.remove(url) != nil {
            arrived = true
        }
        if item.value(forAttribute: NSMetadataUbiquitousItemHasUnresolvedConflictsKey) as? Bool == true {
            Self.keepCurrentVersion(of: url)
        }
        return arrived
    }

    private func report(listingChanged: Bool) {
        let pending = notUploaded.count
        let downloadsChanged = notDownloaded != lastReportedDownloads
        let pendingChanged = pending != lastReportedUploads || downloadsChanged
        lastReportedUploads = pending
        lastReportedDownloads = notDownloaded
        // Real paths: the query may report /private/var for /var.
        let downloads = Set(notDownloaded.map { $0.resolvingSymlinksInPath().path })
        guard listingChanged || pendingChanged else { return }
        Task { @MainActor [onChange, onStatus] in
            if listingChanged { onChange() }
            if pendingChanged { onStatus(pending, downloads) }
        }
    }

    private static func url(of item: NSMetadataItem) -> URL? {
        (item.value(forAttribute: NSMetadataItemURLKey) as? URL)?.standardizedFileURL
    }

    /// The version on the device wins; the others are removed (they stay in
    /// the iCloud history only as long as the system keeps it).
    private static func keepCurrentVersion(of url: URL) {
        let coordinator = NSFileCoordinator(filePresenter: nil)
        coordinator.coordinate(writingItemAt: url, options: [], error: nil) { url in
            for v in NSFileVersion.unresolvedConflictVersionsOfItem(at: url) ?? [] {
                v.isResolved = true
            }
            try? NSFileVersion.removeOtherVersionsOfItem(at: url)
        }
    }
}
