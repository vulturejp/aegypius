import Foundation

/// One open source file: its text, autosave, and the latest diagnostics.
@MainActor
final class SourceDocument: ObservableObject {
    let url: URL
    /// The project folder this file belongs to (nil for a single-file program).
    let projectRoot: URL?
    /// Path relative to the project folder (for a project file).
    var projectRef: ProjectRef? {
        projectRoot.map { ProjectRef(root: $0, file: String(url.path.dropFirst($0.path.count + 1))) }
    }
    /// Go source (checked, completed, formatted); other files are plain text.
    var isGo: Bool { url.pathExtension == "go" }
    @Published var text: String {
        didSet {
            guard text != oldValue else { return }
            scheduleSave()
            scheduleCheck()
        }
    }
    /// Compile errors from the background check, or the runtime error of the last run.
    @Published var diagnostics: [Diagnostic] = []

    private var saveTask: Task<Void, Never>?
    private var checkTask: Task<Void, Never>?
    private var savedModificationDate: Date?

    var name: String { url.lastPathComponent }

    /// Posted after a file is written (object: its URL), e.g. for the git badges.
    static let didSave = Notification.Name("SourceDocument.didSave")

    init(url: URL, projectRoot: URL? = nil) {
        self.url = url
        self.projectRoot = projectRoot
        self.text = (try? String(contentsOf: url, encoding: .utf8)) ?? ""
        savedModificationDate = Self.modificationDate(url)
        scheduleCheck(delay: 0)
    }

    // MARK: Saving

    private func scheduleSave() {
        saveTask?.cancel()
        saveTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(0.8))
            guard !Task.isCancelled else { return }
            self?.save()
        }
    }

    func save() {
        saveTask?.cancel()
        saveTask = nil
        // Moved (into or out of iCloud) or deleted elsewhere: writing would
        // bring the file back at its old place.
        guard FileManager.default.fileExists(atPath: url.path) else { return }
        do {
            try text.write(to: url, atomically: true, encoding: .utf8)
            savedModificationDate = Self.modificationDate(url)
            NotificationCenter.default.post(name: Self.didSave, object: url)
        } catch {
            // The file may have been deleted from the Files app; ignore.
        }
    }

    /// Reloads the file if it was changed by another app and there are no
    /// unsaved local edits.
    func reloadIfChangedOnDisk() {
        guard saveTask == nil, let date = Self.modificationDate(url), date != savedModificationDate,
              let disk = try? String(contentsOf: url, encoding: .utf8) else { return }
        savedModificationDate = date
        if disk != text { text = disk }
    }

    private static func modificationDate(_ url: URL) -> Date? {
        (try? FileManager.default.attributesOfItem(atPath: url.path))?[.modificationDate] as? Date
    }

    // MARK: Checking

    /// Re-checks the code shortly after typing stops.
    private func scheduleCheck(delay: Double = 1.0) {
        checkTask?.cancel()
        guard isGo else { return }
        let snapshot = text
        let project = projectRef
        checkTask = Task { [weak self] in
            if delay > 0 { try? await Task.sleep(for: .seconds(delay)) }
            guard !Task.isCancelled else { return }
            let result = await Task.detached(priority: .utility) { Core.check(snapshot, project: project) }.value
            guard !Task.isCancelled, let self, self.text == snapshot else { return }
            self.diagnostics = result
        }
    }

    /// Synchronous check used right before running.
    func checkNow() -> [Diagnostic] {
        checkTask?.cancel()
        guard isGo else { return [] }
        let result = Core.check(text, project: projectRef)
        diagnostics = result
        return result
    }
}
