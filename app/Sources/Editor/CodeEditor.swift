import SwiftUI
import GameController
import Runestone
import TreeSitterGo
import TreeSitterGoQueries

/// Imperative handle on the editor for actions triggered from SwiftUI
/// (format, jump to line, undo). Owned by the screen, attached by `CodeEditor`.
@MainActor
final class EditorController: ObservableObject {
    fileprivate weak var textView: TextView?
    /// Whether the editor has keyboard focus.
    @Published fileprivate(set) var isEditing = false
    /// Counts the user's edits (typing, pasting, symbol bar).
    @Published fileprivate(set) var editCount = 0
    /// Height of the bar above the keyboard (grows with completions),
    /// published shortly after it changes.
    @Published fileprivate(set) var accessoryHeight: CGFloat = KeyboardAccessoryView.baseHeight
    /// For the Undo / Redo buttons in the toolbar.
    @Published fileprivate(set) var canUndo = false
    @Published fileprivate(set) var canRedo = false
    /// The line (1-based) being typed on: its errors are held back until
    /// the caret leaves it, since a half-written line is rarely valid.
    @Published fileprivate(set) var editingLine: Int?

    /// Shows the errors of the line being typed too (before a run or format).
    func revealAllDiagnostics() {
        DispatchQueue.main.async { self.editingLine = nil }
    }

    fileprivate func setEditingLine(_ line: Int?) {
        DispatchQueue.main.async {
            if self.editingLine != line { self.editingLine = line }
        }
    }

    func undo() {
        textView?.undoManager?.undo()
        updateUndoState()
    }

    func redo() {
        textView?.undoManager?.redo()
        updateUndoState()
    }

    fileprivate func updateUndoState() {
        let um = textView?.undoManager
        let (u, r) = (um?.canUndo ?? false, um?.canRedo ?? false)
        if canUndo != u { canUndo = u }
        if canRedo != r { canRedo = r }
    }

    /// The bar's height right now (for reading together with a keyboard frame).
    var liveAccessoryHeight: CGFloat {
        (textView?.inputAccessoryView as? KeyboardAccessoryView)?.intrinsicContentSize.height ?? accessoryHeight
    }

    /// Hides the keyboard of the editor.
    func endEditing() {
        textView?.resignFirstResponder()
    }

    /// Moves the caret to a 1-based line and scrolls it into view.
    func goTo(line: Int, column: Int = 1) {
        guard let tv = textView, line > 0 else { return }
        let ns = tv.text as NSString
        guard let range = ns.rangeOfLine(line) else { return }
        let loc = min(range.location + max(column - 1, 0), range.location + range.length)
        tv.becomeFirstResponder()
        tv.selectedRange = NSRange(location: loc, length: 0)
        tv.scrollRangeToVisible(range)
    }

    /// Replaces the whole document as a single undoable edit, keeping the
    /// caret on the same line.
    func replaceAll(with newText: String) {
        guard let tv = textView, tv.text != newText else { return }
        let ns = tv.text as NSString
        let caretLine = ns.lineNumber(at: tv.selectedRange.location)
        tv.replace(NSRange(location: 0, length: ns.length), withText: newText)
        if let r = (newText as NSString).rangeOfLine(caretLine) {
            tv.selectedRange = NSRange(location: r.location + r.length, length: 0)
        }
    }

    var currentText: String? { textView?.text }

    /// Comments out the lines of the selection with //, or uncomments them
    /// when they all are comments already (⌘/).
    func toggleComment() {
        textView?.toggleLineComments()
        updateUndoState()
    }

    func dismissKeyboard() { textView?.resignFirstResponder() }

    #if DEBUG
    /// Types text at the end of a line as if from the keyboard (UI-test hook).
    func debugType(_ s: String, line: Int = 6) {
        guard let tv = textView, let r = (tv.text as NSString).rangeOfLine(line) else { return }
        tv.becomeFirstResponder()
        tv.selectedRange = NSRange(location: r.location + r.length, length: 0)
        for ch in s { tv.insertText(String(ch)) }
    }

    func debugDismissKeyboard() { textView?.resignFirstResponder() }
    #endif
}

/// SwiftUI wrapper around Runestone's TextView with Go highlighting,
/// auto-indent, error markers, completions and the keyboard symbol bar.
struct CodeEditor: UIViewRepresentable {
    /// Identity of the open document; when it changes the editor reloads `text`.
    var documentID: URL
    @Binding var text: String
    var diagnostics: [Diagnostic]
    var controller: EditorController
    /// Go source (highlighting, indentation, completion) or plain text.
    var isGo: Bool = true
    /// The project of the file, for completion of its other files and packages.
    var project: ProjectRef? = nil
    /// Space at the bottom covered by floating panels: the text can scroll above them.
    var bottomInset: CGFloat = 0
    /// Text size (1 = 100%), wrapping at the right edge, line numbers.
    var fontScale: Double = 1
    var wrapsLines = false
    var showsLineNumbers = true
    var keyBarKeys: [KeyBarKey] = KeyBarKey.keys(from: "")
    var hidesKeyBar = false
    /// Off while the file is being moved (into or out of iCloud).
    var isEditable = true

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    /// Without the gutter, the text needs its own margin from the edge.
    private static func leftInset(_ lineNumbers: Bool) -> CGFloat { lineNumbers ? 4 : 20 }

    func makeUIView(context: Context) -> TextView {
        let view = EditorTextView()
        let c = context.coordinator
        view.completionKeys = c
        view.backgroundColor = .systemBackground
        view.editorDelegate = c
        view.theme = c.theme
        view.showLineNumbers = showsLineNumbers
        view.lineSelectionDisplayType = .line
        view.indentStrategy = .tab(length: 4)
        view.characterPairs = [Pair("(", ")"), Pair("[", "]"), Pair("{", "}"), Pair("\"", "\""), Pair("`", "`")]
        view.characterPairTrailingComponentDeletionMode = .immediatelyFollowingLeadingComponent
        view.autocorrectionType = .no
        view.autocapitalizationType = .none
        view.smartQuotesType = .no
        view.smartDashesType = .no
        view.smartInsertDeleteType = .no
        view.spellCheckingType = .no
        view.keyboardType = .asciiCapable
        view.isLineWrappingEnabled = wrapsLines
        view.isFindInteractionEnabled = true
        view.gutterLeadingPadding = 12
        view.gutterTrailingPadding = 8
        view.lineHeightMultiplier = 1.2
        view.verticalOverscrollFactor = 0.3
        view.textContainerInset = UIEdgeInsets(top: 12, left: Self.leftInset(showsLineNumbers), bottom: 12, right: 16)
        c.accessory.setKeys(keyBarKeys)
        c.accessory.keysHidden = hidesKeyBar
        view.inputAccessoryView = c.accessory
        c.textView = view
        controller.textView = view
        if c.theme.fontSize != (EditorTheme.baseFontSize * fontScale).rounded() {
            c.theme = EditorTheme(scale: fontScale)
            view.theme = c.theme
        }
        c.load(text, id: documentID)
        return view
    }

    func updateUIView(_ view: TextView, context: Context) {
        let c = context.coordinator
        c.parent = self
        c.accessory.keysHidden = hidesKeyBar
        c.accessory.setKeys(keyBarKeys)
        if view.isEditable != isEditable {
            if !isEditable { view.resignFirstResponder() }
            view.isEditable = isEditable
        }
        if view.showLineNumbers != showsLineNumbers {
            view.showLineNumbers = showsLineNumbers
            view.textContainerInset.left = Self.leftInset(showsLineNumbers)
        }
        if view.isLineWrappingEnabled != wrapsLines { view.isLineWrappingEnabled = wrapsLines }
        let size = (EditorTheme.baseFontSize * fontScale).rounded()
        if c.theme.fontSize != size {
            c.theme = EditorTheme(scale: fontScale)
            view.theme = c.theme
        }
        controller.textView = view
        if c.loadedID != documentID {
            c.load(text, id: documentID)
        } else if c.lastText != text {
            // Text changed from outside (e.g. reloaded from disk).
            c.load(text, id: documentID)
        }
        c.applyDiagnostics(diagnostics)
        // Never leave less than a few lines visible: with a zero or negative
        // viewport, Runestone's scroll-to-caret jumps far down the text.
        let inset = max(0, min(bottomInset, view.bounds.height - view.adjustedContentInset.top - 72))
        if view.contentInset.bottom != inset {
            view.contentInset.bottom = inset
            view.verticalScrollIndicatorInsets.bottom = inset
            // Less covered now: don't stay scrolled into the space below the
            // text (contentSize includes Runestone's overscroll).
            let textHeight = view.contentSize.height - view.bounds.height * view.verticalOverscrollFactor
            let maxY = max(-view.adjustedContentInset.top,
                           textHeight + view.adjustedContentInset.bottom - view.bounds.height)
            if view.contentOffset.y > maxY {
                view.setContentOffset(CGPoint(x: view.contentOffset.x, y: maxY), animated: true)
            }
            // Panels appeared or went away: keep the caret in sight.
            if view.isFirstResponder {
                let range = view.selectedRange
                DispatchQueue.main.async { view.scrollRangeToVisible(range) }
            }
        }
    }

    final class Coordinator: NSObject, TextViewDelegate {
        var parent: CodeEditor
        var theme = EditorTheme()
        let accessory = KeyboardAccessoryView()
        weak var textView: TextView?
        /// Completions on show, the one Tab inserts on a hardware keyboard,
        /// and whether Esc closed them (until the next edit).
        private var completions: [Completion] = []
        private var selectedCompletion = 0
        private var completionsDismissed = false
        var loadedID: URL?
        var lastText = ""
        private var shownDiagnostics: [Diagnostic] = []

        init(_ parent: CodeEditor) {
            self.parent = parent
            super.init()
            accessory.onInsert = { [weak self] s in self?.textView?.insertText(s) }
            accessory.onCompletion = { [weak self] c in self?.apply(c) }
            accessory.onToggleComment = { [weak self] in self?.textView?.toggleLineComments(); self?.refreshAccessory() }
            accessory.onUndo = { [weak self] in self?.textView?.undoManager?.undo(); self?.refreshAccessory() }
            accessory.onRedo = { [weak self] in self?.textView?.undoManager?.redo(); self?.refreshAccessory() }
            accessory.onDismiss = { [weak self] in self?.textView?.resignFirstResponder() }
            // The system does not report the keyboard frame again when the
            // bar grows; the screen moves its panels by the difference.
            accessory.onHeightChange = { [weak self] height in
                guard let controller = self?.parent.controller else { return }
                DispatchQueue.main.async { controller.accessoryHeight = height }
            }
        }

        func load(_ text: String, id: URL) {
            guard let tv = textView else { return }
            loadedID = id
            lastText = text
            shownDiagnostics = []
            if parent.isGo {
                tv.setState(TextViewState(text: text, theme: theme, language: .goWithIndentation))
            } else {
                tv.setState(TextViewState(text: text, theme: theme))
            }
            tv.highlightedRanges = []
            refreshAccessory()
        }

        // MARK: TextViewDelegate

        func textViewDidChange(_ textView: TextView) {
            completionsDismissed = false
            lastText = textView.text
            parent.text = lastText
            let line = caretLine(textView)
            MainActor.assumeIsolated { parent.controller.setEditingLine(line) }
            refreshAccessory()
            let controller = parent.controller
            DispatchQueue.main.async { controller.editCount &+= 1 }
        }

        func textViewDidChangeSelection(_ textView: TextView) {
            // Moved to another line: show the errors of the one left.
            let line = caretLine(textView)
            let controller = parent.controller
            MainActor.assumeIsolated {
                if let held = controller.editingLine, line != held { controller.setEditingLine(nil) }
            }
            refreshAccessory()
        }

        private func caretLine(_ tv: TextView) -> Int? {
            tv.textLocation(at: tv.selectedRange.location).map { $0.lineNumber + 1 }
        }

        func textViewDidBeginEditing(_ textView: TextView) {
            setEditing(true)
        }

        func textViewDidEndEditing(_ textView: TextView) {
            setEditing(false)
            let controller = parent.controller
            MainActor.assumeIsolated { controller.setEditingLine(nil) }
        }

        private func setEditing(_ editing: Bool) {
            let controller = parent.controller
            DispatchQueue.main.async {
                if controller.isEditing != editing { controller.isEditing = editing }
            }
        }

        // MARK: Diagnostics

        func applyDiagnostics(_ diagnostics: [Diagnostic]) {
            guard diagnostics != shownDiagnostics, let tv = textView else { return }
            shownDiagnostics = diagnostics
            let ns = tv.text as NSString
            var seen = Set<NSRange>()
            tv.highlightedRanges = diagnostics.compactMap { d in
                guard d.file == nil, let line = ns.rangeOfLine(d.line) else { return nil }
                // Compile errors: just the token at the reported column.
                // Runtime errors (and those without a column): the whole line.
                var r = d.severity == .error && d.col > 0
                    ? Self.tokenRange(in: ns, line: line, byteColumn: d.col) : line
                if r.length == 0 { r.length = min(1, ns.length - r.location) }
                guard seen.insert(r).inserted else { return nil }
                let color: UIColor = d.severity == .runtime ? .systemOrange : .systemRed
                return HighlightedRange(id: "diag-\(r.location)-\(r.length)", range: r,
                                        color: color.withAlphaComponent(0.25), cornerRadius: 3)
            }
        }

        /// The token starting at a Go column (1-based, in UTF-8 bytes) of
        /// a line: an identifier or number, a string or rune literal, a run
        /// of operator characters, or else one character. At the end of the
        /// line (e.g. "expected ';'"), the last character before it.
        static func tokenRange(in ns: NSString, line: NSRange, byteColumn: Int) -> NSRange {
            let text = ns.substring(with: line)
            let utf8 = text.utf8
            let byteIndex = utf8.index(utf8.startIndex, offsetBy: byteColumn - 1, limitedBy: utf8.endIndex) ?? utf8.endIndex
            let index = byteIndex.samePosition(in: text.utf16) ?? text.utf16.endIndex
            var start = text.utf16.distance(from: text.utf16.startIndex, to: index)
            let chars = Array(text.utf16)
            let n = chars.count
            func isBlank(_ c: UInt16) -> Bool { c == 32 || c == 9 || c == 13 }
            // Past the code on the line: mark its last character.
            if start >= n || chars[start...].allSatisfy(isBlank) {
                var i = min(start, n) - 1
                while i >= 0, isBlank(chars[i]) { i -= 1 }
                return NSRange(location: line.location + max(i, 0), length: i >= 0 ? 1 : 0)
            }
            func isWord(_ c: UInt16) -> Bool {
                c == 95 || (c >= 48 && c <= 57) || (c >= 65 && c <= 90) || (c >= 97 && c <= 122) || c >= 0x80
            }
            let operators = Set("+-*/%&|^<>=!:.~".utf16)
            let c = chars[start]
            var end = start + 1
            if isWord(c) {
                while end < n, isWord(chars[end]) { end += 1 }
            } else if c == 34 || c == 39 || c == 96 { // " ' `
                var escaped = false
                while end < n {
                    let ch = chars[end]
                    end += 1
                    if ch == c && !(escaped && c != 96) { break }
                    escaped = !escaped && ch == 92 && c != 96
                }
            } else if operators.contains(c) {
                while end < n, operators.contains(chars[end]) { end += 1 }
            } else if isBlank(c) {
                while start < n, isBlank(chars[start]) { start += 1 }
                end = start + 1
            }
            return NSRange(location: line.location + start, length: end - start)
        }

        // MARK: Completion

        fileprivate func refreshAccessory() {
            guard let tv = textView else { return }
            accessory.setUndoState(canUndo: tv.undoManager?.canUndo ?? false, canRedo: tv.undoManager?.canRedo ?? false)
            let controller = parent.controller
            DispatchQueue.main.async { controller.updateUndoState() }
            let items = completionsDismissed ? [] : currentCompletions(tv)
            if items != completions { selectedCompletion = 0 }
            completions = items
            accessory.setCompletions(items, selected: !items.isEmpty && highlightsCompletion ? selectedCompletion : nil)
        }

        /// Set once a completion key was used (key commands only come from
        /// a hardware keyboard).
        fileprivate var usedCompletionKeys = false

        /// The highlight (what Tab inserts) only matters with a hardware keyboard.
        private var highlightsCompletion: Bool { usedCompletionKeys || GCKeyboard.coalesced != nil }

        private func currentCompletions(_ tv: TextView) -> [Completion] {
            let sel = tv.selectedRange
            guard parent.isGo, sel.length == 0, sel.location > 0,
                  UserDefaults.standard.object(forKey: AppSettings.showCompletionsKey) as? Bool ?? true else { return [] }
            let ns = tv.text as NSString
            let last = ns.character(at: sel.location - 1)
            guard Self.isIdentifier(last) || last == UInt16(UInt8(ascii: ".")) else { return [] }
            if let node = tv.syntaxNode(at: sel.location - 1),
               node.type.contains("string") || node.type.contains("comment") || node.type.contains("rune") {
                return []
            }
            let lineStart = ns.lineRange(for: NSRange(location: sel.location, length: 0)).location
            let prefix = ns.substring(with: NSRange(location: lineStart, length: sel.location - lineStart))
            return Core.complete(code: tv.text, prefix: prefix, project: parent.project)
        }

        fileprivate func apply(_ c: Completion) {
            guard let tv = textView else { return }
            let ns = tv.text as NSString
            let cursor = tv.selectedRange.location
            var start = cursor
            while start > 0, Self.isIdentifier(ns.character(at: start - 1)) { start -= 1 }

            let lineStart = ns.lineRange(for: NSRange(location: cursor, length: 0)).location
            let line = ns.substring(with: NSRange(location: lineStart, length: cursor - lineStart))
            let indent = String(line.prefix { $0 == "\t" || $0 == " " })

            var insert = c.insert.replacingOccurrences(of: "\n", with: "\n" + indent)
            let nextIsParen = cursor < ns.length && ns.character(at: cursor) == UInt16(UInt8(ascii: "("))
            if insert.hasSuffix("()") && nextIsParen { insert.removeLast(2) }

            tv.replace(NSRange(location: start, length: cursor - start), withText: insert)

            let ins = insert as NSString
            var caret = start + ins.length
            let blank = ins.range(of: "\n" + indent + "\t\n")
            if blank.location != NSNotFound {
                caret = start + blank.location + 1 + (indent as NSString).length + 1
            } else if insert.hasSuffix("()") {
                caret -= 1
            }
            tv.selectedRange = NSRange(location: caret, length: 0)
            refreshAccessory()
        }

        private static func isIdentifier(_ ch: unichar) -> Bool {
            ch == 95 || (ch >= 48 && ch <= 57) || (ch >= 65 && ch <= 90) || (ch >= 97 && ch <= 122) || ch >= 0x80
        }
    }
}

extension CodeEditor.Coordinator: CompletionKeyHandler {
    var completionsShown: Bool { !completions.isEmpty }

    func acceptCompletion() {
        usedCompletionKeys = true
        guard completions.indices.contains(selectedCompletion) else { return }
        apply(completions[selectedCompletion])
    }

    func moveCompletion(_ step: Int) {
        usedCompletionKeys = true
        guard !completions.isEmpty else { return }
        selectedCompletion = (selectedCompletion + step + completions.count) % completions.count
        accessory.setCompletions(completions, selected: selectedCompletion)
    }

    func editedByCommand() { refreshAccessory() }

    func dismissCompletions() {
        usedCompletionKeys = true
        completionsDismissed = true
        completions = []
        accessory.setCompletions([], selected: nil)
    }
}

/// Keys of a hardware keyboard while completions are shown.
@MainActor
protocol CompletionKeyHandler: AnyObject {
    var completionsShown: Bool { get }
    func acceptCompletion()
    func moveCompletion(_ step: Int)
    func dismissCompletions()
    func editedByCommand()
}

/// The editor's text view: on a hardware keyboard (key commands do not
/// come from the on-screen keyboard), Tab inserts the
/// highlighted completion, ↓/↑ choose another, Esc closes them.
final class EditorTextView: TextView {
    weak var completionKeys: CompletionKeyHandler?

    #if DEBUG
    /// `-hwkeyboard`: no on-screen keyboard, only the bar at the bottom of
    /// the screen, as with a hardware keyboard (layout check in the simulator).
    private static let debugNoKeyboard = ProcessInfo.processInfo.arguments.contains("-hwkeyboard")
    private lazy var debugEmptyInput = UIView(frame: .zero)
    override var inputView: UIView? {
        Self.debugNoKeyboard ? debugEmptyInput : super.inputView
    }
    #endif

    override var keyCommands: [UIKeyCommand]? {
        let toggle = UIKeyCommand(title: String(localized: "コメントにする / 戻す"), action: #selector(toggleComment),
                                  input: "/", modifierFlags: .command)
        let base = (super.keyCommands ?? []) + [toggle]
        guard completionKeys?.completionsShown == true else { return base }
        func command(_ input: String, _ title: String.LocalizationValue, _ action: Selector) -> UIKeyCommand {
            let c = UIKeyCommand(title: String(localized: title), action: action, input: input)
            c.wantsPriorityOverSystemBehavior = true
            return c
        }
        return base + [
            command("\t", "候補を入力", #selector(acceptCompletion)),
            command(UIKeyCommand.inputDownArrow, "次の候補", #selector(nextCompletion)),
            command(UIKeyCommand.inputUpArrow, "前の候補", #selector(previousCompletion)),
            command(UIKeyCommand.inputEscape, "候補を閉じる", #selector(dismissCompletions)),
        ]
    }

    @objc private func toggleComment() {
        toggleLineComments()
        completionKeys?.editedByCommand()
    }
    // Runestone's text input view offers Select All but not Select; the
    // edit menu asks the next responder (this view), so it is added here.
    override func canPerformAction(_ action: Selector, withSender sender: Any?) -> Bool {
        if action == #selector(selectWord(_:)) {
            return isEditing && selectedRange.length == 0 && !text.isEmpty
        }
        return super.canPerformAction(action, withSender: sender)
    }

    /// Selects the word at the caret (or the nearest one on its line, as
    /// UITextView does) and shows the edit menu for it.
    @objc(select:) func selectWord(_ sender: Any?) {
        let ns = text as NSString
        guard let range = Self.wordRange(in: ns, at: selectedRange.location) else { return }
        selectedRange = range
        DispatchQueue.main.async { [weak self] in self?.presentEditMenu(for: range) }
    }

    private static func wordRange(in ns: NSString, at caret: Int) -> NSRange? {
        let n = ns.length
        guard n > 0 else { return nil }
        func isWord(_ i: Int) -> Bool {
            let ch = ns.character(at: i)
            return ch == 95 || (ch >= 48 && ch <= 57) || (ch >= 65 && ch <= 90) || (ch >= 97 && ch <= 122) || ch >= 0x80
        }
        func isBlank(_ i: Int) -> Bool {
            let ch = ns.character(at: i)
            return ch == 32 || ch == 9 || ch == 10 || ch == 13
        }
        func isLineBreak(_ i: Int) -> Bool { ns.character(at: i) == 10 }
        var loc = min(max(caret, 0), n)
        // On blanks: take the word before on the same line, else the one after.
        let onSomething = (loc < n && !isBlank(loc)) || (loc > 0 && !isBlank(loc - 1))
        if !onSomething {
            var i = loc - 1
            while i >= 0, isBlank(i), !isLineBreak(i) { i -= 1 }
            if i >= 0, !isBlank(i) {
                loc = i + 1
            } else {
                var j = loc
                while j < n, isBlank(j), !isLineBreak(j) { j += 1 }
                guard j < n, !isBlank(j) else { return nil }
                loc = j
            }
        }
        // Prefer the character after the caret, then the one before.
        let anchor = (loc < n && !isBlank(loc)) ? loc : loc - 1
        guard anchor >= 0, anchor < n, !isBlank(anchor) else { return nil }
        let same: (Int) -> Bool = isWord(anchor) ? isWord : { !isWord($0) && !isBlank($0) }
        var start = anchor, end = anchor + 1
        while start > 0, same(start - 1) { start -= 1 }
        while end < n, same(end) { end += 1 }
        return NSRange(location: start, length: end - start)
    }

    private func presentEditMenu(for range: NSRange) {
        guard let start = position(from: beginningOfDocument, offset: range.location),
              let end = position(from: start, offset: range.length),
              let textRange = textRange(from: start, to: end),
              let interaction = Self.editMenuInteraction(in: self) else { return }
        // In the coordinates of Runestone's text input view, which holds the interaction.
        let rect = firstRect(for: textRange)
        let config = UIEditMenuConfiguration(identifier: nil, sourcePoint: CGPoint(x: rect.midX, y: rect.minY))
        config.preferredArrowDirection = .down
        interaction.presentEditMenu(with: config)
    }

    private static func editMenuInteraction(in view: UIView) -> UIEditMenuInteraction? {
        if let i = view.interactions.lazy.compactMap({ $0 as? UIEditMenuInteraction }).first { return i }
        for sub in view.subviews {
            if let i = editMenuInteraction(in: sub) { return i }
        }
        return nil
    }

    @objc private func acceptCompletion() { completionKeys?.acceptCompletion() }
    @objc private func nextCompletion() { completionKeys?.moveCompletion(1) }
    @objc private func previousCompletion() { completionKeys?.moveCompletion(-1) }
    @objc private func dismissCompletions() { completionKeys?.dismissCompletions() }
}

extension TextView {
    /// Comments out the lines of the selection (the caret's line when
    /// nothing is selected) with "// " at their smallest indentation, as
    /// Xcode does, or removes the comment markers when every non-blank line
    /// is a comment already. One undoable edit; the lines stay selected.
    func toggleLineComments() {
        let ns = text as NSString
        let sel = selectedRange
        // A selection that ends at the start of a line leaves that line out.
        var end = sel.location + sel.length
        if sel.length > 0, end > sel.location, ns.character(at: end - 1) == 10 { end -= 1 }
        let lines = ns.lineRange(for: NSRange(location: sel.location, length: end - sel.location))
        var block = ns.substring(with: lines)
        let trailingNewline = block.hasSuffix("\n")
        if trailingNewline { block.removeLast() }
        var rows = block.components(separatedBy: "\n")
        let filled = rows.indices.filter { !rows[$0].trimmingCharacters(in: .whitespaces).isEmpty }
        guard !filled.isEmpty else { return }
        let indent = { (s: String) in s.prefix { $0 == "\t" || $0 == " " }.count }
        let commented = filled.allSatisfy { rows[$0].dropFirst(indent(rows[$0])).hasPrefix("//") }
        if commented {
            for i in filled {
                let n = indent(rows[i])
                var rest = rows[i].dropFirst(n).dropFirst(2)
                if rest.first == " " { rest = rest.dropFirst() }
                rows[i] = String(rows[i].prefix(n)) + rest
            }
        } else {
            let col = filled.map { indent(rows[$0]) }.min() ?? 0
            for i in filled {
                rows[i] = String(rows[i].prefix(col)) + "// " + rows[i].dropFirst(col)
            }
        }
        var replacement = rows.joined(separator: "\n")
        let newLength = (replacement as NSString).length
        if trailingNewline { replacement += "\n" }
        replace(lines, withText: replacement)
        if sel.length == 0 {
            // Keep the caret on its text, shifted by the marker.
            let delta = newLength - (lines.length - (trailingNewline ? 1 : 0))
            let loc = max(lines.location, min(sel.location + delta, lines.location + newLength))
            selectedRange = NSRange(location: loc, length: 0)
        } else {
            selectedRange = NSRange(location: lines.location, length: newLength)
        }
    }
}

private struct Pair: CharacterPair {
    let leading: String
    let trailing: String
    init(_ l: String, _ t: String) { leading = l; trailing = t }
}

extension TreeSitterLanguage {
    /// Go highlighting plus indentation rules so Return indents inside blocks.
    static let goWithIndentation: TreeSitterLanguage = {
        let highlights = TreeSitterLanguage.Query(contentsOf: TreeSitterGoQueries.Query.highlightsFileURL)
        let scopes = TreeSitterIndentationScopes(
            indent: [
                "block", "literal_value", "field_declaration_list", "interface_type",
                "import_spec_list", "const_declaration", "var_declaration",
                "expression_switch_statement", "type_switch_statement", "select_statement",
                "expression_case", "default_case", "type_case", "communication_case",
                "argument_list", "parameter_list",
            ],
            outdent: ["}", ")", "]", "case", "default"]
        )
        return TreeSitterLanguage(tree_sitter_go(), highlightsQuery: highlights, indentationScopes: scopes)
    }()
}

extension NSString {
    /// Range of a 1-based line, excluding its line break.
    func rangeOfLine(_ line: Int) -> NSRange? {
        guard line >= 1 else { return nil }
        var current = 1
        var loc = 0
        while current < line {
            let r = self.range(of: "\n", options: [], range: NSRange(location: loc, length: length - loc))
            if r.location == NSNotFound { return nil }
            loc = r.location + 1
            current += 1
        }
        let rest = NSRange(location: loc, length: length - loc)
        let nl = self.range(of: "\n", options: [], range: rest)
        return NSRange(location: loc, length: (nl.location == NSNotFound ? length : nl.location) - loc)
    }

    /// 1-based line number containing a UTF-16 location.
    func lineNumber(at location: Int) -> Int {
        var n = 1
        var loc = 0
        let end = min(location, length)
        while loc < end {
            let r = self.range(of: "\n", options: [], range: NSRange(location: loc, length: end - loc))
            if r.location == NSNotFound { break }
            n += 1
            loc = r.location + 1
        }
        return n
    }
}
