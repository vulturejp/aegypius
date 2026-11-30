import SwiftUI

/// Chooses and orders the keys of the bar above the keyboard.
struct KeyBarSettingsView: View {
    @Environment(\.dismiss) private var dismiss
    @AppStorage(AppSettings.keyBarKeysKey) private var stored = ""
    @AppStorage(AppSettings.hideKeyBarKey) private var hideKeyBar = false

    private var shown: [KeyBarKey] { KeyBarKey.keys(from: stored) }
    private var available: [KeyBarKey] {
        let ids = Set(shown.map(\.id))
        return KeyBarKey.all.filter { !ids.contains($0.id) }
    }

    var body: some View {
        NavigationStack {
            List {
                Section {
                    preview
                        .listRowInsets(EdgeInsets(top: 10, leading: 12, bottom: 10, trailing: 12))
                    Toggle("キーボードの上のキーを隠す", isOn: $hideKeyBar)
                }
                Section {
                    ForEach(shown) { k in
                        row(k)
                    }
                    .onMove { from, to in
                        var ids = shown.map(\.id)
                        ids.move(fromOffsets: from, toOffset: to)
                        save(ids)
                    }
                    .onDelete { offsets in
                        var ids = shown.map(\.id)
                        ids.remove(atOffsets: offsets)
                        save(ids)
                    }
                } header: {
                    Text("表示するキー")
                } footer: {
                    Text("ドラッグで並べ替えられます。入りきらないときは横にスクロールします。取り消し・やり直し・キーボードを閉じるは右端に表示されます。すべて外すとキーの列は表示されません。")
                }
                Section("追加できるキー") {
                    ForEach(available) { k in
                        Button {
                            withAnimation { save(shown.map(\.id) + [k.id]) }
                        } label: {
                            HStack(spacing: 12) {
                                Image(systemName: "plus.circle.fill")
                                    .font(.title3)
                                    .foregroundStyle(.white, .green)
                                row(k)
                            }
                        }
                        .tint(.primary)
                    }
                }
            }
            .environment(\.editMode, .constant(.active))
            .navigationTitle("キーボードの上のキー")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("デフォルトに戻す") { withAnimation { stored = "" } }
                        .disabled(stored.isEmpty)
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("完了") { dismiss() }
                }
            }
        }
    }

    /// The bar as it will look.
    private var preview: some View {
        HStack(spacing: 6) {
            if shown.isEmpty {
                Text("キーを表示しません")
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, minHeight: 34)
            } else {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 6) {
                        ForEach(shown.filter { !$0.pinsRight }) { cap($0) }
                    }
                }
                ForEach(shown.filter(\.pinsRight)) { cap($0) }
            }
        }
        .opacity(hideKeyBar ? 0.35 : 1)
        .accessibilityHidden(true)
    }

    private func row(_ k: KeyBarKey) -> some View {
        HStack(spacing: 12) {
            cap(k)
            Text(k.name)
        }
    }

    private func cap(_ k: KeyBarKey) -> some View {
        Group {
            if let image = k.image {
                Image(systemName: image)
            } else {
                Text(verbatim: k.label)
                    .font(.system(size: 17, weight: .medium, design: .monospaced))
            }
        }
        .frame(minWidth: 44, minHeight: 34)
        .padding(.horizontal, 4)
        .background(.fill.tertiary, in: .capsule)
    }

    private func save(_ ids: [String]) {
        stored = KeyBarKey.stored(ids)
    }
}
