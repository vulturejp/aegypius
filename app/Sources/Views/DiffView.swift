import GitKit
import SwiftUI

/// The differences of a changed file against the last commit, line by line
/// (removed lines red, added lines green, as in Xcode).
struct DiffView: View {
    let project: URL
    let change: FileChange
    @ObservedObject var sourceControl: SourceControl
    var onDiscard: () -> Void = {}
    @State private var diff: FileDiff?
    @State private var failure: String?
    @State private var confirmDiscard = false
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        content
            .navigationTitle((change.path as NSString).lastPathComponent)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .primaryAction) {
                    Button("変更を取り消す", systemImage: "arrow.uturn.backward") { confirmDiscard = true }
                }
            }
            .confirmationDialog("変更を取り消しますか？", isPresented: $confirmDiscard, titleVisibility: .visible) {
                Button("変更を取り消す", role: .destructive) {
                    onDiscard()
                    dismiss()
                }
            } message: {
                Text("この操作は取り消せません。")
            }
            .task(id: sourceControl.states[project]?.changes) {
                do {
                    diff = try await sourceControl.diff(project, change: change)
                } catch {
                    failure = error.localizedDescription
                }
            }
    }

    @ViewBuilder
    private var content: some View {
        if let failure {
            ContentUnavailableView("差分を表示できません", systemImage: "exclamationmark.triangle",
                                   description: Text(failure))
        } else if let diff {
            if diff.isBinary {
                ContentUnavailableView("バイナリファイル", systemImage: "doc",
                                       description: Text("このファイルの差分は表示できません。"))
            } else if diff.hunks.isEmpty {
                ContentUnavailableView("差分はありません", systemImage: "equal")
            } else {
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 0) {
                        ForEach(Array(diff.hunks.enumerated()), id: \.offset) { _, hunk in
                            Text(hunk.header)
                                .font(.caption.monospaced())
                                .foregroundStyle(.secondary)
                                .padding(.horizontal, 12)
                                .padding(.vertical, 6)
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .background(.fill.tertiary)
                            ForEach(Array(hunk.lines.enumerated()), id: \.offset) { _, line in
                                DiffLineRow(line: line)
                            }
                        }
                    }
                    .textSelection(.enabled)
                }
            }
        } else {
            ProgressView()
        }
    }
}

private struct DiffLineRow: View {
    let line: FileDiff.Line

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 0) {
            number(line.oldNumber)
            number(line.newNumber)
            Text(sign)
                .foregroundStyle(signColor)
                .frame(width: 18)
            Text(line.text.isEmpty ? " " : line.text)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
        .font(.system(.footnote, design: .monospaced))
        .padding(.vertical, 1)
        .padding(.trailing, 12)
        .background(background)
        .accessibilityElement(children: .combine)
        .accessibilityLabel(accessibility)
    }

    private func number(_ n: Int?) -> some View {
        Text(n.map(String.init) ?? "")
            .foregroundStyle(.tertiary)
            .frame(width: 40, alignment: .trailing)
            .padding(.trailing, 4)
    }

    private var sign: String {
        switch line.kind {
        case .added: "+"
        case .removed: "−"
        case .context: ""
        }
    }

    private var signColor: Color {
        line.kind == .added ? .green : .red
    }

    private var background: Color {
        switch line.kind {
        case .added: .green.opacity(0.14)
        case .removed: .red.opacity(0.14)
        case .context: .clear
        }
    }

    private var accessibility: Text {
        switch line.kind {
        case .added: Text("追加: \(line.text)")
        case .removed: Text("削除: \(line.text)")
        case .context: Text(line.text)
        }
    }
}
