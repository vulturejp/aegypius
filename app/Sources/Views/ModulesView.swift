import SwiftUI

/// Banner under the editor when the file imports packages that are not
/// downloaded yet, with download progress and the result.
struct ModuleBanner: View {
    let missing: [String]
    @ObservedObject var modules: ModuleManager
    let onDownload: () -> Void

    var body: some View {
        if modules.isFetching {
            bar(color: .accentColor) {
                ProgressView().controlSize(.small)
                Text(modules.progress)
                    .font(.subheadline.monospaced())
                    .lineLimit(1)
                    .truncationMode(.middle)
                Spacer()
            }
        } else if !missing.isEmpty {
            bar(color: .accentColor) {
                Image(systemName: "shippingbox")
                    .foregroundStyle(Color.accentColor)
                VStack(alignment: .leading, spacing: 1) {
                    Text("外部パッケージのダウンロードが必要です")
                        .font(.subheadline.weight(.semibold))
                    Text(missing.joined(separator: ", "))
                        .font(.caption.monospaced())
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                }
                Spacer(minLength: 8)
                Button("ダウンロード", systemImage: "arrow.down.circle", action: onDownload)
                    .buttonStyle(.glassProminent)
            }
        } else if let r = modules.lastResult, r.error != nil || !r.warnings.isEmpty {
            let failed = r.error != nil
            bar(color: failed ? .red : .orange) {
                Image(systemName: failed ? "xmark.octagon.fill" : "exclamationmark.triangle.fill")
                    .foregroundStyle(failed ? .red : .orange)
                VStack(alignment: .leading, spacing: 1) {
                    Text(failed ? "ダウンロードに失敗しました" : "使えない可能性のあるパッケージがあります")
                        .font(.subheadline.weight(.semibold))
                    Text(r.error ?? r.warnings.joined(separator: "\n"))
                        .font(.caption.monospaced())
                        .foregroundStyle(.secondary)
                        .lineLimit(3)
                }
                Spacer(minLength: 8)
                Button("閉じる", systemImage: "xmark") { modules.lastResult = nil }
                    .labelStyle(.iconOnly)
                    .foregroundStyle(.secondary)
            }
        }
    }

    private func bar<Content: View>(color: Color, @ViewBuilder content: () -> Content) -> some View {
        HStack(spacing: 10, content: content)
            .padding(.horizontal, 18)
            .padding(.vertical, 9)
            .frame(maxWidth: .infinity)
            .glassEffect(.regular.tint(color.opacity(0.18)).interactive(), in: .capsule)
    }
}

/// Lists downloaded modules; add by path or remove them.
struct ModulesView: View {
    @ObservedObject var modules: ModuleManager
    @Environment(\.dismiss) private var dismiss
    @State private var query = ""
    @State private var removing: ModuleInfo?

    var body: some View {
        NavigationStack {
            List {
                Section {
                    HStack {
                        TextField("github.com/google/uuid@v1.6.0", text: $query)
                            .font(.body.monospaced())
                            .textInputAutocapitalization(.never)
                            .autocorrectionDisabled()
                            .keyboardType(.URL)
                            .submitLabel(.go)
                            .onSubmit(add)
                        Button("追加", action: add)
                            .disabled(query.trimmingCharacters(in: .whitespaces).isEmpty || modules.isFetching)
                    }
                    if modules.isFetching {
                        HStack(spacing: 8) {
                            ProgressView().controlSize(.small)
                            Text(modules.progress).font(.caption.monospaced()).lineLimit(1)
                        }
                    }
                    if let r = modules.lastResult {
                        if let e = r.error {
                            Label(e, systemImage: "xmark.octagon.fill").foregroundStyle(.red).font(.caption)
                        }
                        ForEach(r.warnings, id: \.self) { w in
                            Label(w, systemImage: "exclamationmark.triangle.fill").foregroundStyle(.orange).font(.caption)
                        }
                    }
                } header: {
                    Text("パッケージを追加")
                } footer: {
                    Text("コードの import に書いたパッケージは、エディタに表示される「ダウンロード」ボタンからも取得できます。ダウンロードは proxy.golang.org から行い、sum.golang.org のチェックサムで検証します。実行時はダウンロード済みのソースを使います。")
                }

                Section {
                    if modules.installed.isEmpty {
                        Text("ダウンロード済みのパッケージはありません")
                            .foregroundStyle(.secondary)
                    }
                    ForEach(modules.installed) { m in
                        HStack {
                            Text(m.path).font(.body.monospaced()).lineLimit(1).truncationMode(.middle)
                            Spacer()
                            Text(m.version).font(.caption.monospaced()).foregroundStyle(.secondary)
                        }
                        .swipeActions {
                            Button("削除", systemImage: "trash", role: .destructive) { removing = m }
                        }
                        .contextMenu {
                            Button("削除", systemImage: "trash", role: .destructive) { removing = m }
                        }
                    }
                } header: {
                    Text("ダウンロード済み")
                } footer: {
                    Text(storageNote + " cgo・アセンブリ・syscall・unsafe を使うパッケージは動作しません。")
                }
            }
            .navigationTitle(modules.project.map { String(localized: "パッケージ（\($0.lastPathComponent)）") } ?? String(localized: "パッケージ"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button(role: .close) { dismiss() }
                }
            }
            .confirmationDialog("このパッケージを削除しますか？",
                                isPresented: Binding(get: { removing != nil }, set: { if !$0 { removing = nil } }),
                                titleVisibility: .visible) {
                Button("削除", role: .destructive) {
                    if let m = removing { modules.remove(m) }
                    removing = nil
                }
            } message: {
                Text(removing?.path ?? "")
            }
            .onAppear { modules.refresh() }
        }
    }

    private var storageNote: String {
        if let p = modules.project {
            return String(localized: "プロジェクトの vendor フォルダ（「ファイル」アプリの「\(AppInfo.name) › \(p.lastPathComponent) › vendor」）に保存し、go.mod も更新します。")
        }
        return String(localized: "1ファイルのプログラム用に「ファイル」アプリの「\(AppInfo.name) › Modules」に保存します。")
    }

    private func add() {
        let q = query.trimmingCharacters(in: .whitespaces)
        guard !q.isEmpty else { return }
        Task {
            let r = await modules.fetchModule(q)
            if r.error == nil { query = "" }
        }
    }
}
