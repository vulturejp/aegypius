import SwiftUI

/// A key the bar above the keyboard can show.
struct KeyBarKey: Identifiable, Hashable {
    /// Stored in the settings; also the label (except Tab).
    let id: String
    enum Action: Hashable { case insert(String), toggleComment, undo, redo, dismiss }

    let action: Action
    let name: LocalizedStringResource
    /// SF Symbol shown instead of the label.
    var image: String? = nil

    init(id: String, text: String, name: LocalizedStringResource, image: String? = nil) {
        self.init(id: id, action: .insert(text), name: name, image: image)
    }

    init(id: String, action: Action, name: LocalizedStringResource, image: String? = nil) {
        self.id = id
        self.action = action
        self.name = name
        self.image = image
    }

    var label: String { id }

    /// Undo, Redo and Hide Keyboard stay at the right end of the bar.
    var pinsRight: Bool {
        switch action {
        case .insert, .toggleComment: return false
        case .undo, .redo, .dismiss: return true
        }
    }

    static func == (a: Self, b: Self) -> Bool { a.id == b.id }
    func hash(into h: inout Hasher) { h.combine(id) }

    static let tab = KeyBarKey(id: "tab", text: "\t", name: "タブ", image: "arrow.right.to.line")

    /// Every key on offer, in the order of the list of keys to add.
    static let all: [KeyBarKey] = [
        KeyBarKey(id: "{", text: "{", name: "波かっこ（開き）"),
        KeyBarKey(id: "}", text: "}", name: "波かっこ（閉じ）"),
        KeyBarKey(id: "[", text: "[", name: "角かっこ（開き）"),
        KeyBarKey(id: "]", text: "]", name: "角かっこ（閉じ）"),
        KeyBarKey(id: "(", text: "(", name: "丸かっこ（開き）"),
        KeyBarKey(id: ")", text: ")", name: "丸かっこ（閉じ）"),
        KeyBarKey(id: "<", text: "<", name: "小なり"),
        KeyBarKey(id: ">", text: ">", name: "大なり"),
        KeyBarKey(id: ":=", text: " := ", name: "宣言して代入"),
        KeyBarKey(id: "<-", text: "<-", name: "チャネルの送受信"),
        KeyBarKey(id: "_", text: "_", name: "アンダースコア"),
        KeyBarKey(id: "`", text: "`", name: "バッククォート"),
        KeyBarKey(id: "|", text: "|", name: "縦棒"),
        KeyBarKey(id: "\\", text: "\\", name: "バックスラッシュ"),
        tab,
        KeyBarKey(id: "\"", text: "\"", name: "ダブルクォート"),
        KeyBarKey(id: "'", text: "'", name: "シングルクォート"),
        KeyBarKey(id: "&", text: "&", name: "アンパサンド"),
        KeyBarKey(id: "*", text: "*", name: "アスタリスク"),
        KeyBarKey(id: "!", text: "!", name: "エクスクラメーション"),
        KeyBarKey(id: "%", text: "%", name: "パーセント"),
        KeyBarKey(id: "~", text: "~", name: "チルダ"),
        KeyBarKey(id: "^", text: "^", name: "キャレット"),
        KeyBarKey(id: "$", text: "$", name: "ドル記号"),
        KeyBarKey(id: "//", action: .toggleComment, name: "コメントにする / 戻す"),
        KeyBarKey(id: "!=", text: " != ", name: "等しくない"),
        KeyBarKey(id: "&&", text: " && ", name: "かつ"),
        KeyBarKey(id: "||", text: " || ", name: "または"),
        KeyBarKey(id: "undo", action: .undo, name: "取り消す", image: "arrow.uturn.backward"),
        KeyBarKey(id: "redo", action: .redo, name: "やり直す", image: "arrow.uturn.forward"),
        KeyBarKey(id: "dismiss", action: .dismiss, name: "キーボードを閉じる", image: "keyboard.chevron.compact.down"),
    ]

    /// Symbols the iPad keyboard has no key or flick for, Go's two-character
    /// operators, Tab, and Hide Keyboard (Undo/Redo are in the toolbar).
    static let defaultIDs = ["{", "}", "[", "]", "<", ">", ":=", "<-", "_", "`", "|", "\\", "tab", "dismiss"]

    private static let byID = Dictionary(uniqueKeysWithValues: all.map { ($0.id, $0) })

    /// The keys of a stored setting (unknown ids are skipped).
    static func keys(from stored: String) -> [KeyBarKey] {
        ids(from: stored).compactMap { byID[$0] }
    }

    static func ids(from stored: String) -> [String] {
        guard !stored.isEmpty,
              let data = stored.data(using: .utf8),
              let ids = try? JSONDecoder().decode([String].self, from: data) else { return defaultIDs }
        return ids
    }

    static func stored(_ ids: [String]) -> String {
        ids == defaultIDs ? "" : String(decoding: (try? JSONEncoder().encode(ids)) ?? Data(), as: UTF8.self)
    }
}
