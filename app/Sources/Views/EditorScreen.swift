import SwiftUI

/// Editor, issue bar and console for one document.
struct EditorScreen: View {
    @ObservedObject var document: SourceDocument
    @ObservedObject var runner: Runner
    @ObservedObject var modules: ModuleManager
    /// Read when running; not observed (see RootView).
    let settings: RunSettings
    /// Working directory for single-file programs (the Documents folder);
    /// a project runs in its own folder.
    var workDir: URL
    var onRunFinished: () -> Void = {}
    /// Opens another file of the project at a line (errors in other files).
    var onOpenFile: (URL, Int) -> Void = { _, _ in }
    /// Line to show when the file opens.
    var initialLine: Int? = nil
    /// Files are kept in iCloud Drive; the menu item moves them.
    var isICloud = false
    var onSetICloud: (Bool) -> Void = { _ in }
    /// Files moving into or out of iCloud, or uploading (a progress ring
    /// in the toolbar). While they move, the file can be neither edited nor run.
    var transfer: FileTransfer? = nil
    @State private var showTransfer = false
    /// Opens Source Control (git) of the file's project; nil for a
    /// single-file program, which has none.
    var onShowSourceControl: (() -> Void)? = nil
    /// Files are moving into or out of iCloud, or git is working on them.
    private var isMoving: Bool { transfer?.locksFiles ?? false }
    @State private var missingImports: [String] = []
    @State private var showRunSettings = false
    @StateObject private var controller = EditorController()
    @AppStorage("consoleHeight") private var consoleHeight: Double = 240
    @AppStorage("consoleVisible") private var consoleVisible = true
    /// "入力中はコンソールを隠す" (kept): the console hides when the editor
    /// gets focus and comes out when a program runs.
    @AppStorage("hideConsole") private var hideConsole = false
    /// Horizontal offset while the console is swiped away.
    @State private var consoleSwipe: CGFloat = 0
    @AppStorage(AppSettings.showCompletionsKey) private var showCompletions = true
    @AppStorage(AppSettings.fontScaleKey) private var fontScale = 1.0
    @AppStorage(AppSettings.wrapLinesKey) private var wrapLines = false
    @AppStorage(AppSettings.hideLineNumbersKey) private var hideLineNumbers = false
    @AppStorage(AppSettings.keyBarKeysKey) private var keyBarKeys = ""
    @AppStorage(AppSettings.hideKeyBarKey) private var hideKeyBar = false
    @State private var showAbout = false
    @State private var showSettings = false
    /// Where Settings opens (UI-test hooks open a page directly).
    @State private var settingsPath: [SettingsView.Page] = []
    @Environment(\.horizontalSizeClass) private var sizeClass
    @State private var showHelp = false
    @State private var showModules = false
    /// Height of this screen covered by the keyboard and its bar (0 when
    /// hidden). Measured per window, so it holds in Stage Manager and Split
    /// View, where the window is not the whole screen.
    @State private var keyboardHeight: CGFloat = 0
    @State private var dragStart: Double?

    /// Height of the floating glass panels over the editor.
    @State private var overlayHeight: CGFloat = 0
    @Namespace private var glassNamespace

    var body: some View {
        GeometryReader { geo in
            // SwiftUI's keyboard avoidance misses the completion row, so the
            // layout places everything from the measured keyboard frame.
            let covered = keyboardHeight
            ZStack(alignment: .bottom) {
                KeyboardOverlapReader { overlap in
                    guard overlap != keyboardHeight else { return }
                    keyboardHeight = overlap
                }
                .allowsHitTesting(false)
                CodeEditor(documentID: document.url,
                           text: $document.text,
                           diagnostics: shownDiagnostics,
                           controller: controller,
                           isGo: document.isGo,
                           project: document.projectRef,
                           bottomInset: overlayHeight + 24 + covered,
                           fontScale: fontScale,
                           wrapsLines: wrapLines,
                           showsLineNumbers: !hideLineNumbers,
                           keyBarKeys: KeyBarKey.keys(from: keyBarKeys),
                           hidesKeyBar: hideKeyBar,
                           isEditable: !isMoving)
                    .ignoresSafeArea(.container, edges: .bottom)
                floatingPanels(maxConsoleHeight: consoleMaxHeight(geo.size.height - covered))
                    .padding(.horizontal, Self.panelMargin)
                    .padding(.bottom, bottomMargin(covered: covered))
                    .animation(.snappy(duration: 0.25), value: covered)
                    .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { overlayHeight = $0 }
            }
        }
        // Down to the screen edge, like the floating sidebar, so their
        // bottom edges line up (same margin).
        .ignoresSafeArea(.keyboard)
        .ignoresSafeArea(.container, edges: .bottom)
        .background(Color(.systemBackground))
        .navigationTitle(screenTitle)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar { toolbar }
        .onChange(of: controller.isEditing) { _, editing in
            // Focus in the editor (software or hardware keyboard) hides it.
            if editing { hideConsoleForTyping() }
        }
        .onChange(of: controller.editCount) {
            // Typing while the editor already had focus (e.g. after a run).
            hideConsoleForTyping()
        }
        .sheet(isPresented: $showAbout) { AboutView() }
        .sheet(isPresented: $showSettings) {
            SettingsView(isICloud: isICloud, onSetICloud: { on in
                document.save()
                onSetICloud(on)
            }, path: settingsPath)
            .presentationSizing(.page)
        }
        .sheet(isPresented: $showHelp) { HelpView() }
        .sheet(isPresented: $showModules) { ModulesView(modules: modules) }
        // Narrow screens: Run Settings comes from the ⋯ menu, as a sheet.
        .sheet(isPresented: Binding(get: { compact && showRunSettings }, set: { showRunSettings = $0 })) {
            RunSettingsView(settings: settings, fileURL: argsKey, isProject: document.projectRoot != nil)
        }
        #if DEBUG
        .onAppear {
            let args = ProcessInfo.processInfo.arguments
            if args.contains("-about") { showAbout = true }
            if args.contains("-settings") { showSettings = true }
            if args.contains("-accounts") { showSettings = true }
            if args.contains("-help") { showHelp = true }
            if args.contains("-modules") { showModules = true }
            if args.contains("-keybar") { settingsPath = [.keyBar]; showSettings = true }
            if args.contains("-transfer") { showTransfer = true }
        }
        #endif
        .onChange(of: runner.state) { _, state in
            guard case .finished = state, runner.sourceURL == document.url else { return }
            if var d = runner.errorDiagnostic {
                if d.file == document.projectRef?.file { d.file = nil } // this file
                document.diagnostics = [d]
            }
        }
        .background { textSizeShortcuts }
        .onDisappear { document.save() }
        .onAppear {
            // On iPhone the console hides while typing unless the user chose otherwise.
            if UIDevice.current.userInterfaceIdiom == .phone,
               UserDefaults.standard.object(forKey: "hideConsole") == nil {
                hideConsole = true
            }
            modules.project = document.projectRoot
            updateMissingImports()
            if let line = initialLine {
                Task {
                    try? await Task.sleep(for: .milliseconds(300))
                    controller.goTo(line: line)
                }
            }
        }
        .onChange(of: document.diagnostics) { _, _ in updateMissingImports() }
        #if DEBUG
        .task {
            // UI-test hooks: `-autorun` runs the file, `-autoformat` formats it.
            let args = ProcessInfo.processInfo.arguments
            try? await Task.sleep(for: .seconds(0.5))
            if args.contains("-autoformat") { format() }
            if args.contains("-runsettings") { showRunSettings = true }
            if args.contains("-autofetch") {
                _ = await modules.fetchImports(of: document.text)
                updateMissingImports()
                _ = document.checkNow()
            }
            if args.contains("-autorun") { run() }
            if args.contains("-autotest") { runTests() }
            if args.contains("-togglecomment") { controller.goTo(line: 6); controller.toggleComment() }
            // `-runThenType x`: focus the editor, run, then type while it keeps focus.
            if let i = args.firstIndex(of: "-runThenType"), i + 1 < args.count {
                controller.debugType("")
                try? await Task.sleep(for: .seconds(2))
                run()
                try? await Task.sleep(for: .seconds(4))
                controller.debugType(args[i + 1])
            }
            if let i = args.firstIndex(of: "-type"), i + 1 < args.count { controller.debugType(args[i + 1]) }
            // `-dismiss`: close the keyboard after typing (layout check).
            if args.contains("-dismiss") {
                try? await Task.sleep(for: .seconds(2))
                controller.debugDismissKeyboard()
            }
            // `-stdin "a|b|EOF"`: answer each input request with the next item.
            if let i = args.firstIndex(of: "-stdin"), i + 1 < args.count {
                for item in args[i + 1].split(separator: "|").map(String.init) {
                    while !runner.isWaitingForInput && runner.isRunning { try? await Task.sleep(for: .milliseconds(50)) }
                    try? await Task.sleep(for: .milliseconds(400))
                    if item == "EOF" { runner.closeInput() } else { runner.sendInput(item) }
                    try? await Task.sleep(for: .milliseconds(200))
                }
            }
        }
        #endif
    }

    /// Icon only on iPhone, where the bar is narrow; title and icon otherwise.
    @ViewBuilder
    private func runLabel(_ title: LocalizedStringKey, _ icon: String) -> some View {
        if compact {
            Label(title, systemImage: icon).labelStyle(.iconOnly)
        } else {
            Label(title, systemImage: icon).labelStyle(.titleAndIcon)
        }
    }

    private var compact: Bool { sizeClass == .compact }

    private var screenTitle: String {
        document.projectRef.map { "\($0.root.lastPathComponent) › \($0.file)" } ?? document.name
    }

    @ToolbarContentBuilder
    private var toolbar: some ToolbarContent {
        ToolbarItemGroup(placement: .secondaryAction) {
            if compact {
                // iPhone: the bar has no room for these; keep Run visible.
                Button("取り消す", systemImage: "arrow.uturn.backward", action: controller.undo)
                    .disabled(!controller.canUndo)
                Button("やり直す", systemImage: "arrow.uturn.forward", action: controller.redo)
                    .disabled(!controller.canRedo)
                Divider()
                // The bar has no room for these either.
                Button("パッケージ…", systemImage: "shippingbox") { showModules = true }
                    .disabled(isMoving)
                Button("実行設定…", systemImage: "slider.horizontal.3") { showRunSettings = true }
                Divider()
            }
            Button("整形", systemImage: "text.alignleft", action: format)
                .disabled(!document.isGo)
                .keyboardShortcut("f", modifiers: [.command, .shift])
            Button("コメントにする / 戻す", systemImage: "text.badge.minus") { controller.toggleComment() }
            Toggle(isOn: hideConsoleSetting) {
                Label("入力中はコンソールを隠す", systemImage: "terminal")
            }
            .keyboardShortcut("c", modifiers: [.command, .shift])
            Divider()
            Button("設定…", systemImage: "gearshape") {
                settingsPath = []
                showSettings = true
            }
            .keyboardShortcut(",", modifiers: .command)
            Button("ヘルプ", systemImage: "questionmark.circle") { showHelp = true }
            Button("このアプリについて", systemImage: "info.circle") { showAbout = true }
        }
        if !compact {
            ToolbarItemGroup(placement: .primaryAction) {
                Button("取り消す", systemImage: "arrow.uturn.backward", action: controller.undo)
                    .disabled(!controller.canUndo)
                Button("やり直す", systemImage: "arrow.uturn.forward", action: controller.redo)
                    .disabled(!controller.canRedo)
            }
            ToolbarSpacer(.fixed, placement: .primaryAction)
        }
        if let transfer {
            ToolbarItem(placement: .primaryAction) {
                Button { showTransfer = true } label: {
                    TransferRing(transfer: transfer)
                }
                .accessibilityLabel(transfer.title)
                .accessibilityValue(transfer.detail)
                .popover(isPresented: $showTransfer) {
                    TransferPopover(transfer: transfer)
                        .presentationCompactAdaptation(.popover)
                }
            }
            ToolbarSpacer(.fixed, placement: .primaryAction)
        }
        if let onShowSourceControl {
            ToolbarItem(placement: .primaryAction) {
                Button("ソース管理", systemImage: "arrow.triangle.branch", action: onShowSourceControl)
                    .disabled(isMoving)
                    .keyboardShortcut("c", modifiers: [.command, .option])
            }
        }
        if !compact {
            ToolbarItem(placement: .primaryAction) {
                Button("パッケージ", systemImage: "shippingbox") { showModules = true }
                    .disabled(isMoving)
            }
            ToolbarItem(placement: .primaryAction) {
                Button("実行設定", systemImage: "slider.horizontal.3") { showRunSettings = true }
                    .popover(isPresented: $showRunSettings) {
                        RunSettingsView(settings: settings, fileURL: argsKey, isProject: document.projectRoot != nil)
                            .frame(minWidth: 400, idealWidth: 440, minHeight: 560, idealHeight: 580)
                    }
            }
        }
        ToolbarSpacer(.fixed, placement: .primaryAction)
        ToolbarItem(placement: .primaryAction) {
            if runner.isRunning {
                Button(action: runner.stop) {
                    runLabel("停止", "stop.fill")
                }
                .buttonStyle(.glassProminent)
                .tint(.red)
                .keyboardShortcut(".", modifiers: .command)
            } else {
                Button(action: run) {
                    runLabel("実行", "play.fill")
                }
                .buttonStyle(.glassProminent)
                .disabled(isMoving)
                .keyboardShortcut("r", modifiers: .command)
            }
        }
        if hasTests && !runner.isRunning {
            ToolbarItem(placement: .primaryAction) {
                Button("テスト", systemImage: "checkmark.diamond", action: runTests)
                    .disabled(isMoving)
                    .keyboardShortcut("u", modifiers: .command)
            }
        }
    }

    /// The file (single-file program) or its package (project) has tests.
    private var hasTests: Bool {
        guard document.isGo else { return false }
        if let ref = document.projectRef { return Core.projectHasTests(ref) }
        return Core.hasTests(document.text)
    }

    /// go test -v for the file, or for the package of the file in a project.
    /// Build errors come from the test run itself (the test files included).
    private func runTests() {
        document.save()
        consoleVisible = true
        runner.run(document.text, from: document.url,
                   project: document.projectRoot,
                   test: true,
                   testPackage: document.projectRef?.packageDir ?? ".",
                   args: "",
                   timeLimitSeconds: settings.timeLimitSeconds,
                   workDir: document.projectRoot ?? workDir,
                   onFinish: onRunFinished)
    }

    /// ⌘− ⌘0 ⌘+ change the text size (also set in Settings). The buttons
    /// are invisible: only their shortcuts are used.
    private var textSizeShortcuts: some View {
        ZStack {
            Button("文字を小さく") { stepFontScale(-1) }
                .keyboardShortcut("-", modifiers: .command)
            Button("文字の大きさを100%に戻す") { fontScale = 1 }
                .keyboardShortcut("0", modifiers: .command)
            Button("文字を大きく") { stepFontScale(1) }
                .keyboardShortcut("+", modifiers: .command)
        }
        .opacity(0)
        .frame(width: 0, height: 0)
        .accessibilityHidden(true)
    }

    private var fontPercent: Int { Int((fontScale * 100).rounded()) }

    private func stepFontScale(_ direction: Int) {
        fontScale = AppSettings.fontScale(fontScale, step: direction)
    }

    /// Banners and the console float over the editor as Liquid Glass; the
    /// container lets them blend and morph into each other.
    private func floatingPanels(maxConsoleHeight: Double) -> some View {
        GlassEffectContainer(spacing: 12) {
            VStack(spacing: 10) {
                ModuleBanner(missing: missingImports, modules: modules, onDownload: downloadModules)
                issueRow
                if consoleShown {
                    VStack(spacing: 0) {
                        resizeHandle(maxHeight: maxConsoleHeight)
                        ConsolePanel(runner: runner, isCurrentFile: runner.sourceURL == document.url,
                                     hideConsole: hideConsoleSetting)
                    }
                    .frame(height: min(max(consoleHeight, 110), max(maxConsoleHeight, 110)))
                    .glassEffect(.regular, in: .rect(cornerRadius: 26))
                    .glassEffectID("console", in: glassNamespace)
                    .offset(x: consoleSwipe)
                    .opacity(1 - Double(min(consoleSwipe / 300, 0.6)))
                    .simultaneousGesture(swipeToHide)
                }
            }
        }
    }

    /// Margin of the floating panels from the window edges (the inset of
    /// the system's floating sidebar).
    static let panelMargin: CGFloat = 10

    /// Space under the floating panels: above the keyboard when it is up.
    /// Otherwise the panel margin, as the floating sidebar's (iPad); on
    /// iPhone above the home indicator, clear of the rounded screen corners
    /// (the console button sits in the corner).
    private func bottomMargin(covered: CGFloat) -> CGFloat {
        if covered > 0 { return Self.panelMargin + covered }
        guard UIDevice.current.userInterfaceIdiom == .phone else { return Self.panelMargin }
        let safeBottom = (UIApplication.shared.connectedScenes.first as? UIWindowScene)?
            .keyWindow?.safeAreaInsets.bottom ?? 0
        return max(Self.panelMargin, safeBottom)
    }

    /// The console keeps the height the user gave it (drag its top edge)
    /// and just moves up with the keyboard; it only shrinks when it would
    /// not fit under the toolbar.
    private func consoleMaxHeight(_ free: CGFloat) -> CGFloat {
        // iPhone: the keyboard leaves little room; never cover most of the code.
        if compact && keyboardHeight > 160 { return max(free * 0.35, 110) }
        return keyboardHeight > 160 ? min(max(consoleHeight, free * 0.7), free - 70) : free * 0.7
    }

    /// The diagnostics on show: compile errors of the line being typed wait
    /// until the caret leaves it (or a run / format).
    private var shownDiagnostics: [Diagnostic] {
        guard let line = controller.editingLine else { return document.diagnostics }
        return document.diagnostics.filter { $0.file != nil || $0.line != line || $0.severity == .runtime }
    }

    /// The console is on screen unless hidden: by a swipe (until the next
    /// run), or by the "入力中はコンソールを隠す" setting (whenever the editor
    /// gets focus, until a run). Input requested by the program always shows it.
    private var consoleShown: Bool {
        consoleVisible || runner.isWaitingForInput
    }

    private func hideConsoleForTyping() {
        guard hideConsole, consoleVisible, !runner.isWaitingForInput else { return }
        withAnimation(.snappy) { consoleVisible = false }
    }

    /// The "入力中はコンソールを隠す" check: turning it on hides the console
    /// if the editor has focus, turning it off shows it.
    private var hideConsoleSetting: Binding<Bool> {
        Binding(get: { hideConsole }, set: { on in
            hideConsole = on
            withAnimation(.snappy) { consoleVisible = !(on && controller.isEditing) }
        })
    }

    /// Swiping the console to the right hides it (the round button brings it back).
    private var swipeToHide: some Gesture {
        DragGesture(minimumDistance: 20)
            .onChanged { v in
                guard abs(v.translation.width) > abs(v.translation.height) else { return }
                consoleSwipe = max(0, v.translation.width)
            }
            .onEnded { v in
                if consoleSwipe > 100 || v.predictedEndTranslation.width > 250 {
                    withAnimation(.snappy) {
                        consoleSwipe = 500
                        consoleVisible = false
                    } completion: {
                        consoleSwipe = 0
                    }
                } else {
                    withAnimation(.snappy) { consoleSwipe = 0 }
                }
            }
    }

    /// Issue bar and, when the console is collapsed, its round button on the
    /// same row (so the panels stay one line high above the keyboard).
    @ViewBuilder
    private var issueRow: some View {
        let issue = !shownDiagnostics.isEmpty && missingImports.isEmpty
        if issue || !consoleShown {
            HStack(spacing: 10) {
                if issue {
                    IssueBar(diagnostics: shownDiagnostics) { d in
                        if let file = d.file, let root = document.projectRoot, file != document.projectRef?.file {
                            onOpenFile(root.appendingPathComponent(file), d.line)
                        } else {
                            controller.goTo(line: d.line, column: d.col)
                        }
                    }
                } else {
                    Spacer(minLength: 0)
                }
                if !consoleShown {
                    consoleButton
                }
            }
        }
    }

    /// Same size and right edge as the Hide Keyboard key of the bar below.
    private var consoleButton: some View {
        Button {
            withAnimation(.snappy) { consoleVisible = true }
        } label: {
            Image(systemName: "terminal")
                .font(.system(size: 17))
                .overlay(alignment: .topTrailing) {
                    if let color = statusDot {
                        Circle().fill(color)
                            .frame(width: 8, height: 8)
                            .offset(x: 6, y: -4)
                    }
                }
                .frame(width: KeyboardAccessoryView.iconKeyWidth, height: KeyboardAccessoryView.keyHeight)
                .contentShape(.capsule)
        }
        .buttonStyle(.plain)
        .foregroundStyle(.primary)
        .glassEffect(.regular.interactive(), in: .capsule)
        .glassEffectID("console", in: glassNamespace)
        .padding(.trailing, KeyboardAccessoryView.sideMargin - Self.panelMargin)
        .accessibilityLabel("コンソールを表示")
    }

    /// A dot on the collapsed console button: running, or how the last run ended.
    private var statusDot: Color? {
        guard runner.sourceURL == document.url else { return nil }
        switch runner.state {
        case .idle: return nil
        case .running: return .accentColor
        case .finished(let status):
            switch status {
            case .ok: return nil
            case .error: return .red
            default: return .orange
            }
        }
    }

    private func resizeHandle(maxHeight: Double) -> some View {
        Capsule()
            .fill(.secondary.opacity(0.5))
            .frame(width: 40, height: 5)
            .frame(maxWidth: .infinity)
            .frame(height: 16)
            .padding(.top, 2)
            .contentShape(Rectangle())
        .gesture(DragGesture(minimumDistance: 1, coordinateSpace: .global)
            .onChanged { v in
                if dragStart == nil { dragStart = consoleHeight }
                consoleHeight = min(max((dragStart ?? 240) - v.translation.height, 90), maxHeight)
            }
            .onEnded { _ in dragStart = nil })
        .accessibilityLabel("コンソールの高さを調整")
    }

    private func updateMissingImports() {
        missingImports = document.isGo ? Core.missingImports(document.text, project: document.projectRoot) : []
    }

    /// The only network access: downloads what the imports need.
    private func downloadModules() {
        document.save() // a project downloads what all its saved files import
        let code = document.text
        Task {
            _ = await modules.fetchImports(of: code)
            updateMissingImports()
            _ = document.checkNow()
        }
    }

    /// Arguments are saved per single-file program, or per project.
    private var argsKey: URL { document.projectRoot ?? document.url }

    private func run() {
        document.save()
        consoleVisible = true
        controller.revealAllDiagnostics()
        let diagnostics = document.checkNow()
        if !diagnostics.isEmpty {
            runner.showBuildErrors(diagnostics, from: document.url, fileLabel: document.projectRef?.file)
            return
        }
        runner.run(document.text, from: document.url,
                   project: document.projectRoot,
                   args: settings.args(for: argsKey),
                   timeLimitSeconds: settings.timeLimitSeconds,
                   workDir: document.projectRoot ?? workDir,
                   onFinish: onRunFinished)
    }

    private func format() {
        let formatted = Core.format(document.text)
        defer { controller.revealAllDiagnostics() }
        if formatted == document.text {
            _ = document.checkNow() // unchanged: show syntax errors, if any
        } else {
            controller.replaceAll(with: formatted)
        }
    }
}

/// Compact bar listing the first problem; tap to jump, menu for the rest.
private struct IssueBar: View {
    let diagnostics: [Diagnostic]
    let onSelect: (Diagnostic) -> Void

    var body: some View {
        let first = diagnostics[0]
        let color: Color = first.severity == .runtime ? .orange : .red
        Menu {
            ForEach(diagnostics, id: \.self) { d in
                Button("\(d.file.map { "\($0) " } ?? "")\(d.line)行目: \(d.msg)") { onSelect(d) }
            }
        } label: {
            HStack(spacing: 8) {
                Image(systemName: first.severity == .runtime ? "exclamationmark.triangle.fill" : "xmark.octagon.fill")
                    .foregroundStyle(color)
                Text("\(first.file.map { "\($0) " } ?? "")\(first.line)行目")
                    .font(.subheadline.weight(.semibold).monospacedDigit())
                Text(first.msg)
                    .font(.subheadline.monospaced())
                    .lineLimit(1)
                    .truncationMode(.tail)
                Spacer(minLength: 8)
                if diagnostics.count > 1 {
                    Text("他 \(diagnostics.count - 1) 件")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                Image(systemName: "chevron.up.chevron.down")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            .foregroundStyle(.primary)
            .padding(.horizontal, 18)
            .padding(.vertical, 11)
            .frame(maxWidth: .infinity)
            .glassEffect(.regular.tint(color.opacity(0.22)).interactive(), in: .capsule)
        } primaryAction: {
            onSelect(first)
        }
        .tint(.primary)
        .accessibilityHint("タップするとエラーの行へ移動します")
    }
}

/// Command-line arguments (per file) and the time limit.
struct RunSettingsView: View {
    @ObservedObject var settings: RunSettings
    let fileURL: URL
    var isProject = false
    @State private var confirmUnlimited = false
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    TextField("例: -n 3 \"hello world\" input.txt", text: Binding(
                        get: { settings.args(for: fileURL) },
                        set: { settings.setArgs($0, for: fileURL) }))
                        .font(.body.monospaced())
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                } header: {
                    Text(isProject ? LocalizedStringKey("コマンドライン引数（プロジェクト \(fileURL.lastPathComponent)）") : LocalizedStringKey("コマンドライン引数（\(fileURL.lastPathComponent)）"))
                } footer: {
                    Text("os.Args や flag パッケージで受け取れます。スペースで区切り、\"…\" や '…' でまとめられます。")
                }
                Section {
                    Picker("時間制限", selection: $settings.timeLimitSeconds) {
                        ForEach(settings.timeLimitChoices, id: \.self) { s in
                            Text(RunSettings.label(forLimit: s)).tag(s)
                        }
                    }
                    .pickerStyle(.segmented)
                    Toggle("時間制限なしを許可（上級者向け）", isOn: Binding(
                        get: { settings.allowUnlimited },
                        set: { on in
                            if on { confirmUnlimited = true } else { settings.allowUnlimited = false }
                        }))
                } header: {
                    Text("時間制限")
                } footer: {
                    Text("入力待ちやサーバーの接続待ちの時間は含みません。ショートカットからの実行にも適用されます。")
                }
                .alert("時間制限なしを許可しますか？", isPresented: $confirmUnlimited) {
                    Button("許可") { settings.allowUnlimited = true }
                    Button("キャンセル", role: .cancel) {}
                } message: {
                    Text("「制限なし」で実行したプログラムは、終了するか停止ボタンを押すまで動作し続けます。ロック（sync.Mutex、WaitGroup など）で待機中に停止したプログラムは、使用中のメモリやポートが解放されず、アプリの再起動が必要になる場合があります。")
                }
                Section {
                    Label(isProject ? "\(AppInfo.onThisDevice) › \(AppInfo.name) › \(fileURL.lastPathComponent)" : "\(AppInfo.onThisDevice) › \(AppInfo.name)", systemImage: "folder")
                } header: {
                    Text("作業ディレクトリ")
                } footer: {
                    Text("os.Create(\"out.txt\") などの相対パスはここに作られ、「ファイル」アプリから見られます。")
                }
            }
            .navigationTitle("実行設定")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                // Settings apply as they change: closing is all there is
                // (a popover also closes by tapping outside).
                ToolbarItem(placement: .cancellationAction) {
                    Button(role: .close) { dismiss() }
                }
            }
        }
    }
}

/// The toolbar's status icon (like Files and Safari downloads):
/// - files moving into or out of iCloud Drive, or a git operation: a ring,
///   and the files can be neither edited nor run meanwhile;
/// - iCloud Drive downloading or uploading: a ring, nothing is locked;
/// - everything in iCloud Drive: a cloud with a checkmark.
/// No icon when the files are on the device and nothing is going on.
struct FileTransfer: Equatable {
    enum Kind: Equatable { case moving, git, downloading, uploading, synced }
    var kind: Kind
    /// The arrow in the ring (or the whole icon when synced).
    var symbol: String
    /// 0...1, or nil while the amount is not known (a spinning ring).
    var fraction: Double?
    var title: LocalizedStringKey
    var detail: LocalizedStringKey

    /// The files must not be touched (editing, running, the sidebar).
    var locksFiles: Bool { kind == .moving || kind == .git }

    @MainActor
    init?(_ workspace: Workspace, _ sourceControl: SourceControl) {
        if let p = workspace.moveProgress {
            kind = .moving
            symbol = p.toCloud ? "arrow.up" : "arrow.down"
            fraction = p.total > 0 ? Double(p.done) / Double(p.total) : nil
            title = p.toCloud ? "iCloud Drive に移動中" : "iCloud Drive から移動中"
            detail = p.total > 0 ? "\(p.total) 項目中 \(p.done) 項目" : "準備中…"
        } else if let activity = sourceControl.activity {
            kind = .git
            fraction = nil
            detail = "Git の操作中です"
            switch activity.kind {
            case .waitingForICloud:
                symbol = "arrow.down"
                title = "iCloud Drive からダウンロード中"
                detail = "ダウンロードが終わると Git の操作を始めます"
            case .creating: symbol = "plus"; title = "リポジトリを作成しています…"
            case .committing: symbol = "checkmark"; title = "コミットしています…"
            case .discarding: symbol = "arrow.uturn.backward"; title = "変更を取り消しています…"
            case .pulling: symbol = "arrow.down"; title = "プルしています…"
            case .pushing: symbol = "arrow.up"; title = "プッシュしています…"
            case .cloning: symbol = "arrow.down"; title = "複製しています…"
            }
        } else if !workspace.pendingDownloads.isEmpty {
            kind = .downloading
            symbol = "arrow.down"
            let total = max(workspace.downloadTotal, workspace.pendingDownloads.count)
            fraction = Double(total - workspace.pendingDownloads.count) / Double(total)
            title = "iCloud Drive からダウンロード中"
            detail = "残り \(workspace.pendingDownloads.count) 項目"
        } else if workspace.pendingUploads > 0 {
            kind = .uploading
            symbol = "arrow.up"
            let total = max(workspace.uploadTotal, workspace.pendingUploads)
            fraction = Double(total - workspace.pendingUploads) / Double(total)
            title = "iCloud Drive にアップロード中"
            detail = "残り \(workspace.pendingUploads) 項目"
        } else if workspace.isICloud {
            kind = .synced
            symbol = "checkmark.icloud"
            fraction = 1
            title = "iCloud Drive と同期済み"
            detail = "すべてのファイルが iCloud Drive にあります"
        } else {
            return nil
        }
    }

    static func == (a: Self, b: Self) -> Bool {
        a.kind == b.kind && a.symbol == b.symbol && a.fraction == b.fraction
    }
}

/// A ring that fills as the transfer goes, around an arrow (Safari's
/// downloads button); a cloud with a checkmark when everything is synced.
private struct TransferRing: View {
    let transfer: FileTransfer

    var body: some View {
        if transfer.kind == .synced {
            Image(systemName: transfer.symbol)
                .symbolRenderingMode(.hierarchical)
                .contentTransition(.symbolEffect(.replace))
        } else {
            ring
        }
    }

    private var ring: some View {
        ZStack {
            Circle()
                .stroke(.tint.opacity(0.25), lineWidth: 2.5)
            if let f = transfer.fraction {
                Circle()
                    .trim(from: 0, to: max(f, 0.02))
                    .stroke(.tint, style: StrokeStyle(lineWidth: 2.5, lineCap: .round))
                    .rotationEffect(.degrees(-90))
                    .animation(.easeOut(duration: 0.3), value: f)
            } else {
                Circle()
                    .trim(from: 0, to: 0.25)
                    .stroke(.tint, style: StrokeStyle(lineWidth: 2.5, lineCap: .round))
                    .rotationEffect(.degrees(-90))
                    .phaseAnimator([0.0, 360.0]) { ring, angle in
                        ring.rotationEffect(.degrees(angle))
                    } animation: { _ in .linear(duration: 1) }
            }
            Image(systemName: transfer.symbol)
                .font(.system(size: 10, weight: .bold))
                .foregroundStyle(.tint)
        }
        .frame(width: 22, height: 22)
    }
}

/// The details under the icon.
private struct TransferPopover: View {
    let transfer: FileTransfer

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(transfer.title)
                .font(.headline)
            if transfer.kind != .synced {
                ProgressView(value: transfer.fraction ?? 0)
            }
            Text(transfer.detail)
                .font(.footnote)
                .foregroundStyle(.secondary)
                .monospacedDigit()
            if transfer.locksFiles {
                Text("終わるまで、ファイルの編集と実行はできません。")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding()
        .frame(width: 300)
    }
}

/// Reports how much of its own frame the keyboard and the editor's bar
/// cover. The bar's top is measured where it really is on screen (the
/// keyboard frame the system reports does not follow the bar when its
/// completion row comes and goes); without a bar on screen, the window's
/// keyboard layout guide is used. Both hold in Stage Manager and Split View,
/// where the window is not the whole screen. Place it filling the screen
/// down to its bottom edge.
private struct KeyboardOverlapReader: UIViewRepresentable {
    var onChange: (CGFloat) -> Void

    func makeUIView(context: Context) -> OverlapView {
        let view = OverlapView()
        view.onChange = onChange
        return view
    }

    func updateUIView(_ view: OverlapView, context: Context) {
        view.onChange = onChange
        view.measure()
    }

    final class OverlapView: UIView {
        var onChange: ((CGFloat) -> Void)?
        private let probe = UIView()
        private var reported: CGFloat = -1
        private weak var accessory: KeyboardAccessoryView?
        private var observer: NSObjectProtocol?

        override init(frame: CGRect) {
            super.init(frame: frame)
            isUserInteractionEnabled = false
            probe.isUserInteractionEnabled = false
            probe.translatesAutoresizingMaskIntoConstraints = false
            addSubview(probe)
            // Hidden keyboard: the guide sits at the bottom edge (not the safe area).
            keyboardLayoutGuide.usesBottomSafeArea = false
            NSLayoutConstraint.activate([
                probe.leadingAnchor.constraint(equalTo: leadingAnchor),
                probe.widthAnchor.constraint(equalToConstant: 1),
                probe.topAnchor.constraint(equalTo: keyboardLayoutGuide.topAnchor),
                probe.heightAnchor.constraint(equalToConstant: 1),
            ])
            observer = NotificationCenter.default.addObserver(
                forName: KeyboardAccessoryView.didLayoutNotification, object: nil, queue: .main
            ) { [weak self] note in
                MainActor.assumeIsolated {
                    guard let self, let bar = note.object as? KeyboardAccessoryView else { return }
                    if bar.window != nil || self.accessory === bar { self.accessory = bar }
                    self.measure()
                }
            }
        }

        required init?(coder: NSCoder) { fatalError() }

        deinit {
            if let observer { NotificationCenter.default.removeObserver(observer) }
        }

        override func layoutSubviews() {
            super.layoutSubviews()
            measure()
        }

        func measure() {
            guard window != nil else { return }
            layoutIfNeeded()
            var overlap = bounds.maxY - probe.frame.minY
            if let bar = accessory, let barWindow = bar.window, bar.bounds.height > 0,
               let screen = window?.windowScene?.screen, barWindow.windowScene?.screen === screen {
                let topOnScreen = bar.convert(CGPoint.zero, to: screen.coordinateSpace)
                let top = convert(topOnScreen, from: screen.coordinateSpace).y
                if top < bounds.maxY { overlap = bounds.maxY - top }
            }
            overlap = max(0, overlap.rounded())
            guard overlap != reported else { return }
            reported = overlap
            let onChange = onChange
            DispatchQueue.main.async { onChange?(overlap) }
        }
    }
}
