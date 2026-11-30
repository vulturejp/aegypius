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
    @State private var confirmICloud: Bool?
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
    @State private var showKeyBarSettings = false
    @State private var showAbout = false
    @State private var showHelp = false
    @State private var showModules = false
    /// Height of the software keyboard over this screen (0 when hidden or
    /// when only the bar of a hardware keyboard is shown).
    @State private var keyboardHeight: CGFloat = 0
    /// Top of the keyboard (with its bar) in window coordinates.
    @State private var keyboardTop: CGFloat?
    /// Height of the keyboard bar when the keyboard frame was last reported.
    @State private var reportedAccessoryHeight: CGFloat = KeyboardAccessoryView.baseHeight
    @State private var dragStart: Double?

    /// Height of the floating glass panels over the editor.
    @State private var overlayHeight: CGFloat = 0
    @Namespace private var glassNamespace

    var body: some View {
        GeometryReader { geo in
            // SwiftUI's keyboard avoidance misses the completion row, so the
            // layout places everything from the measured keyboard frame.
            let covered = keyboardCover(geo) + accessoryGrowth
            ZStack(alignment: .bottom) {
                CodeEditor(documentID: document.url,
                           text: $document.text,
                           diagnostics: document.diagnostics,
                           controller: controller,
                           isGo: document.isGo,
                           project: document.projectRef,
                           bottomInset: overlayHeight + 24 + covered,
                           fontScale: fontScale,
                           wrapsLines: wrapLines,
                           showsLineNumbers: !hideLineNumbers,
                           keyBarKeys: KeyBarKey.keys(from: keyBarKeys),
                           hidesKeyBar: hideKeyBar)
                    .ignoresSafeArea(.container, edges: .bottom)
                floatingPanels(maxConsoleHeight: consoleMaxHeight(geo.size.height - covered))
                    .padding(.horizontal, Self.panelMargin)
                    .padding(.bottom, Self.panelMargin + covered)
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
        .onReceive(NotificationCenter.default.publisher(for: UIResponder.keyboardWillChangeFrameNotification)) { note in
            guard let frame = note.userInfo?[UIResponder.keyboardFrameEndUserInfoKey] as? CGRect,
                  let scene = UIApplication.shared.connectedScenes.first as? UIWindowScene,
                  let window = scene.keyWindow else { return }
            let inWindow = window.convert(frame, from: scene.screen.coordinateSpace)
            keyboardTop = inWindow.minY < window.bounds.maxY ? inWindow.minY : nil
            keyboardHeight = max(0, window.bounds.maxY - inWindow.minY)
            reportedAccessoryHeight = controller.liveAccessoryHeight
        }
        .onReceive(NotificationCenter.default.publisher(for: UIResponder.keyboardWillHideNotification)) { _ in
            keyboardHeight = 0
            keyboardTop = nil
        }
        .onChange(of: controller.isEditing) { _, editing in
            // Focus in the editor (software or hardware keyboard) hides it.
            if editing { hideConsoleForTyping() }
        }
        .onChange(of: controller.editCount) {
            // Typing while the editor already had focus (e.g. after a run).
            hideConsoleForTyping()
        }
        .alert(confirmICloud == true ? "ファイルを iCloud Drive に移動しますか？" : "ファイルをこの iPad に戻しますか？",
               isPresented: Binding(get: { confirmICloud != nil }, set: { if !$0 { confirmICloud = nil } })) {
            Button(confirmICloud == true ? "iCloud Drive に移動" : "この iPad に移動") {
                if let on = confirmICloud {
                    document.save()
                    onSetICloud(on)
                }
                confirmICloud = nil
            }
            Button("キャンセル", role: .cancel) { confirmICloud = nil }
        } message: {
            Text(confirmICloud == true
                 ? "すべてのファイルとプロジェクトを「iCloud Drive › \(AppInfo.name)」に移動し、同じ Apple アカウントのほかのデバイスと同期します。ダウンロードしたパッケージ（Modules）はこの iPad に保存されたままです。"
                 : "iCloud Drive のファイルとプロジェクトを「このiPad内 › \(AppInfo.name)」に移動します。ほかのデバイスからは参照できなくなります。")
        }
        .sheet(isPresented: $showAbout) { AboutView() }
        .sheet(isPresented: $showHelp) { HelpView() }
        .sheet(isPresented: $showModules) { ModulesView(modules: modules) }
        .sheet(isPresented: $showKeyBarSettings) { KeyBarSettingsView() }
        #if DEBUG
        .onAppear {
            let args = ProcessInfo.processInfo.arguments
            if args.contains("-about") { showAbout = true }
            if args.contains("-help") { showHelp = true }
            if args.contains("-modules") { showModules = true }
            if args.contains("-keybar") { showKeyBarSettings = true }
            if args.contains("-icloudconfirm") { confirmICloud = true }
        }
        #endif
        .onChange(of: runner.state) { _, state in
            guard case .finished = state, runner.sourceURL == document.url else { return }
            if var d = runner.errorDiagnostic {
                if d.file == document.projectRef?.file { d.file = nil } // this file
                document.diagnostics = [d]
            }
        }
        .onChange(of: fontScale) {
            TextSizeMenu.refreshVisibleMenu(percent: fontPercent,
                                            canShrink: fontScale > AppSettings.fontScales.first!,
                                            canGrow: fontScale < AppSettings.fontScales.last!)
        }
        .onDisappear { document.save() }
        .onAppear {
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

    private var screenTitle: String {
        document.projectRef.map { "\($0.root.lastPathComponent) › \($0.file)" } ?? document.name
    }

    @ToolbarContentBuilder
    private var toolbar: some ToolbarContent {
        ToolbarItemGroup(placement: .secondaryAction) {
            textSizeControl
            Toggle(isOn: $wrapLines) {
                Label("右端で折り返す", systemImage: "text.word.spacing")
            }
            Toggle(isOn: $hideLineNumbers) {
                Label("行番号を隠す", systemImage: "list.number")
            }
            Divider()
            Button("整形", systemImage: "text.alignleft", action: format)
                .disabled(!document.isGo)
                .keyboardShortcut("f", modifiers: [.command, .shift])
            Button("コメントにする / 戻す", systemImage: "text.badge.minus") { controller.toggleComment() }
            Toggle(isOn: hideConsoleSetting) {
                Label("入力中はコンソールを隠す", systemImage: "terminal")
            }
            .keyboardShortcut("c", modifiers: [.command, .shift])
            Toggle(isOn: $showCompletions) {
                Label("入力候補を表示", systemImage: "text.badge.plus")
            }
            Toggle(isOn: Binding(get: { isICloud }, set: { confirmICloud = $0 })) {
                Label("iCloud Drive に保存", systemImage: "icloud")
            }
            Button("キーボードの上のキー…", systemImage: "keyboard") { showKeyBarSettings = true }
            Button("ヘルプ", systemImage: "questionmark.circle") { showHelp = true }
            Button("このアプリについて", systemImage: "info.circle") { showAbout = true }
        }
        ToolbarItemGroup(placement: .primaryAction) {
            Button("取り消す", systemImage: "arrow.uturn.backward", action: controller.undo)
                .disabled(!controller.canUndo)
            Button("やり直す", systemImage: "arrow.uturn.forward", action: controller.redo)
                .disabled(!controller.canRedo)
        }
        ToolbarSpacer(.fixed, placement: .primaryAction)
        ToolbarItem(placement: .primaryAction) {
            Button("パッケージ", systemImage: "shippingbox") { showModules = true }
        }
        ToolbarItem(placement: .primaryAction) {
            Button("実行設定", systemImage: "slider.horizontal.3") { showRunSettings = true }
                .popover(isPresented: $showRunSettings) {
                    RunSettingsView(settings: settings, fileURL: argsKey, isProject: document.projectRoot != nil)
                        .frame(minWidth: 400, idealWidth: 440, minHeight: 560, idealHeight: 580)
                }
        }
        ToolbarSpacer(.fixed, placement: .primaryAction)
        ToolbarItem(placement: .primaryAction) {
            if runner.isRunning {
                Button(action: runner.stop) {
                    Label("停止", systemImage: "stop.fill")
                        .labelStyle(.titleAndIcon)
                }
                .buttonStyle(.glassProminent)
                .tint(.red)
                .keyboardShortcut(".", modifiers: .command)
            } else {
                Button(action: run) {
                    Label("実行", systemImage: "play.fill")
                        .labelStyle(.titleAndIcon)
                }
                .buttonStyle(.glassProminent)
                .keyboardShortcut("r", modifiers: .command)
            }
        }
        if hasTests && !runner.isRunning {
            ToolbarItem(placement: .primaryAction) {
                Button("テスト", systemImage: "checkmark.diamond", action: runTests)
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

    /// "A 100% A": smaller, the current size (tap for 100%), larger. The menu
    /// stays open so the size can be changed step by step.
    private var textSizeControl: some View {
        ControlGroup {
            Button {
                stepFontScale(-1)
            } label: {
                Label("文字を小さく", systemImage: "textformat.size.smaller")
            }
            .disabled(fontScale <= AppSettings.fontScales.first!)
            .keyboardShortcut("-", modifiers: .command)
            Button { fontScale = 1 } label: {
                Label {
                    Text(verbatim: "\(fontPercent)%")
                } icon: {
                    Image(uiImage: TextSizeMenu.image(percent: fontPercent))
                        .renderingMode(.original)
                }
            }
            .keyboardShortcut("0", modifiers: .command)
            .accessibilityLabel("文字の大きさを100%に戻す")
            Button {
                stepFontScale(1)
            } label: {
                Label("文字を大きく", systemImage: "textformat.size.larger")
            }
            .disabled(fontScale >= AppSettings.fontScales.last!)
            .keyboardShortcut("+", modifiers: .command)
        }
        .controlGroupStyle(.compactMenu)
        .menuActionDismissBehavior(.disabled)
    }

    private var fontPercent: Int { Int((fontScale * 100).rounded()) }

    private func stepFontScale(_ direction: Int) {
        let steps = AppSettings.fontScales
        let i = steps.firstIndex { $0 >= fontScale - 0.001 } ?? steps.count - 1
        let current = abs(steps[min(i, steps.count - 1)] - fontScale) < 0.001 ? i : (direction > 0 ? i - 1 : i)
        fontScale = steps[max(0, min(steps.count - 1, current + direction))]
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

    /// The console keeps the height the user gave it (drag its top edge)
    /// and just moves up with the keyboard; it only shrinks when it would
    /// not fit under the toolbar.
    private func consoleMaxHeight(_ free: CGFloat) -> CGFloat {
        keyboardHeight > 160 ? min(max(consoleHeight, free * 0.7), free - 70) : free * 0.7
    }

    /// Height of this screen hidden by the keyboard (and its bar).
    private func keyboardCover(_ geo: GeometryProxy) -> CGFloat {
        guard let top = keyboardTop else { return 0 }
        return max(0, geo.frame(in: .global).maxY - top)
    }

    /// How much the keyboard bar grew or shrank (completion row) since the
    /// system last reported the keyboard frame, which may not include it.
    private var accessoryGrowth: CGFloat {
        guard keyboardHeight > 0, controller.isEditing else { return 0 }
        return controller.accessoryHeight - reportedAccessoryHeight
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
        let issue = !document.diagnostics.isEmpty && missingImports.isEmpty
        if issue || !consoleShown {
            HStack(spacing: 10) {
                if issue {
                    IssueBar(diagnostics: document.diagnostics) { d in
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
                    Label(isProject ? LocalizedStringKey("このiPad内 › \(AppInfo.name) › \(fileURL.lastPathComponent)") : LocalizedStringKey("このiPad内 › \(AppInfo.name)"), systemImage: "folder")
                } header: {
                    Text("作業ディレクトリ")
                } footer: {
                    Text("os.Create(\"out.txt\") などの相対パスはここに作られ、「ファイル」アプリから見られます。")
                }
            }
            .navigationTitle("実行設定")
            .navigationBarTitleDisplayMode(.inline)
        }
    }
}
