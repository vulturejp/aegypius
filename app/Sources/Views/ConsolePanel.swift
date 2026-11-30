import SafariServices
import SwiftUI
import UIKit

struct ConsolePanel: View {
    @ObservedObject var runner: Runner
    var isCurrentFile: Bool
    /// The "入力中はコンソールを隠す" setting (see EditorScreen.hideConsoleSetting).
    @Binding var hideConsole: Bool
    @State private var input = ""
    @FocusState private var inputFocused: Bool
    /// The page of the program's server, shown in an in-app browser: in
    /// another app (Safari), this app is suspended and its server cannot
    /// answer.
    @State private var browsing: BrowserPage?

    var body: some View {
        VStack(spacing: 0) {
            header
            ConsoleTextView(text: runner.output)
            if runner.isRunning {
                inputBar
            }
        }
        .onChange(of: runner.isWaitingForInput) { _, waiting in
            if waiting { inputFocused = true }
        }
        .onAppear {
            // Shown because the program asks for input: type right away.
            if runner.isWaitingForInput { inputFocused = true }
        }
        .onChange(of: runner.isRunning) { _, running in
            if !running { input = "" }
        }
        .onChange(of: runner.listeningURL) { _, url in
            if url == nil { browsing = nil }
            #if DEBUG
            // UI-check hook: `-openbrowser` opens the server's page when it listens.
            if let url, ProcessInfo.processInfo.arguments.contains("-openbrowser") { browsing = BrowserPage(url: url) }
            #endif
        }
        .sheet(item: $browsing) { page in
            SafariView(url: page.url)
                .ignoresSafeArea()
        }
    }

    /// Opens the address the program listens on in the in-app browser.
    private func listeningButton(_ url: URL) -> some View {
        Button {
            browsing = BrowserPage(url: url)
        } label: {
            Label { Text(verbatim: "localhost:\(url.port ?? 80)") } icon: { Image(systemName: "safari") }
                .chip(.accentColor)
        }
        .buttonStyle(.plain)
        .accessibilityHint("アプリ内のブラウザで開きます")
    }

    /// Standard input: Return sends a line, EOF ends input (Ctrl-D).
    private var inputBar: some View {
        HStack(spacing: 10) {
            Image(systemName: "chevron.right")
                .font(.caption.weight(.bold))
                .foregroundStyle(runner.isWaitingForInput ? Color.accentColor : Color.secondary)
            TextField(runner.isWaitingForInput ? "入力して Return で送信" : "標準入力（先に入力しておくこともできます）", text: $input)
                .font(.body.monospaced())
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
                .focused($inputFocused)
                .submitLabel(.send)
                .onSubmit {
                    runner.sendInput(input)
                    input = ""
                    inputFocused = true
                }
            Button("EOF") { runner.closeInput() }
                .font(.caption.monospaced().weight(.semibold))
                .buttonStyle(.bordered)
                .buttonBorderShape(.capsule)
                .controlSize(.small)
                .accessibilityLabel("入力を終了（EOF）")
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 8)
        .background(.fill.tertiary, in: .capsule)
        .padding(.horizontal, 10)
        .padding(.bottom, 10)
    }

    private var header: some View {
        HStack(spacing: 10) {
            statusChip
            if runner.isRunning && runner.isUnlimited {
                Label("制限なし", systemImage: "infinity").chip(.orange)
            }
            if let url = runner.listeningURL {
                listeningButton(url)
            }
            if !isCurrentFile, let url = runner.sourceURL, runner.state != .idle {
                Text(url.lastPathComponent)
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            Spacer()
            if case .finished = runner.state, runner.duration > 0 {
                Text("\(runner.duration, format: .number.precision(.fractionLength(2)))秒")
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(.secondary)
            }
            Button("コピー", systemImage: "doc.on.doc") {
                UIPasteboard.general.string = runner.output
            }
            .labelStyle(.iconOnly)
            .disabled(runner.output.isEmpty)
            Button("消去", systemImage: "trash") { runner.clear() }
                .labelStyle(.iconOnly)
                .disabled(runner.isRunning || runner.output.isEmpty)
            Menu {
                Toggle(isOn: $hideConsole) {
                    Label("入力中はコンソールを隠す", systemImage: "terminal")
                }
            } label: {
                Label("コンソールの設定", systemImage: "ellipsis")
                    .labelStyle(.iconOnly)
                    .frame(width: 28, height: 28)
                    .contentShape(Rectangle())
            }
        }
        .padding(.horizontal, 18)
        .padding(.top, 2)
        .padding(.bottom, 6)
    }

    @ViewBuilder
    private var statusChip: some View {
        switch runner.state {
        case .idle:
            EmptyView()
        case .running where runner.isWaitingForInput:
            Label("入力待ち", systemImage: "keyboard").chip(.orange)
        case .running:
            HStack(spacing: 6) {
                ProgressView().controlSize(.mini)
                Text(runner.isTestRun ? "テスト中…" : "実行中…")
            }
            .chip(.accentColor)
        case .finished(.ok) where runner.isTestRun:
            Label("テスト成功", systemImage: "checkmark.diamond.fill").chip(.green)
        case .finished(let status):
            let (title, icon, color) = Self.describe(status)
            Label(title, systemImage: icon).chip(color)
        }
    }

    private static func describe(_ s: Runner.Status) -> (LocalizedStringKey, String, Color) {
        switch s {
        case .ok: return ("完了", "checkmark.circle.fill", .secondary)
        case .error: return ("ビルドエラー", "xmark.octagon.fill", .red)
        case .panic: return ("パニック", "exclamationmark.triangle.fill", .orange)
        case .timeout: return ("時間制限に達しました", "clock.badge.exclamationmark", .orange)
        case .stopped: return ("停止しました", "stop.circle.fill", .secondary)
        case .outputLimit: return ("出力が多すぎます", "exclamationmark.triangle.fill", .orange)
        case .testFailed: return ("テスト失敗", "xmark.diamond.fill", .red)
        }
    }
}

private extension View {
    func chip(_ color: Color) -> some View {
        self.font(.caption.weight(.semibold))
            .foregroundStyle(color)
            .padding(.horizontal, 8)
            .padding(.vertical, 3)
            .background(color.opacity(0.14), in: Capsule())
    }
}

/// Read-only, selectable, monospaced output that follows the end while
/// output streams in. UITextView handles large outputs far better than Text.
struct ConsoleTextView: UIViewRepresentable {
    var text: String

    func makeUIView(context: Context) -> UITextView {
        let v = UITextView()
        v.isEditable = false
        v.isSelectable = true
        v.backgroundColor = .clear
        v.font = .monospacedSystemFont(ofSize: 14, weight: .regular)
        v.textColor = .label
        v.textContainerInset = UIEdgeInsets(top: 4, left: 12, bottom: 16, right: 12)
        v.alwaysBounceVertical = true
        v.dataDetectorTypes = []
        return v
    }

    func updateUIView(_ v: UITextView, context: Context) {
        guard v.text != text else { return }
        let wasAtBottom = v.contentOffset.y + v.bounds.height >= v.contentSize.height - 24
        let appended = !v.text.isEmpty && text.hasPrefix(v.text)
        v.text = text
        if text.isEmpty || !appended || wasAtBottom {
            let end = NSRange(location: (text as NSString).length, length: 0)
            v.scrollRangeToVisible(end)
        }
    }
}

struct BrowserPage: Identifiable {
    let url: URL
    var id: URL { url }
}

/// Safari in a sheet, for the page of a server the program runs.
struct SafariView: UIViewControllerRepresentable {
    let url: URL

    func makeUIViewController(context: Context) -> SFSafariViewController {
        let config = SFSafariViewController.Configuration()
        config.entersReaderIfAvailable = false
        return SFSafariViewController(url: url, configuration: config)
    }

    func updateUIViewController(_ vc: SFSafariViewController, context: Context) {}
}
