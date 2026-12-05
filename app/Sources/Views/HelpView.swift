import SwiftUI

/// A short guide to the app.
struct HelpView: View {
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            List {
                Section("はじめに") {
                    item("doc.badge.plus", "サイドバーの \(Image(systemName: "doc.badge.plus")) で、ファイルまたはプロジェクトを作成します。プロジェクトは go.mod を含むフォルダで、複数のファイルやパッケージを扱えます。")
                    item("play.fill", "\(Image(systemName: "play.fill")) でコードを実行します。実行中は \(Image(systemName: "stop.fill")) で停止できます。")
                    item("exclamationmark.circle", "エラーは入力中に表示されます。タップすると該当する行へ移動します。")
                    item("folder", "ファイルは「ファイル」アプリの「\(AppInfo.onThisDevice) › \(AppInfo.name)」に保存されます。「設定」の「iCloud Drive に保存」をオンにすると、「iCloud Drive › \(AppInfo.name)」に移動し、ほかのデバイスと同期します。")
                }
                .font(.callout)
                Section("編集") {
                    item("text.badge.plus", "入力候補はキーボードの上に表示されます。タップすると入力されます。")
                    item("curlybraces", "キーボードの上に表示するキーは、「設定」の「キーボードの上のキー」で変更できます。")
                    item("textformat.size", "文字の大きさ、折り返し、行番号は「設定」（\(Image(systemName: "ellipsis")) メニュー、⌘,）にあります。整形は \(Image(systemName: "ellipsis")) メニューにあります。")
                    item("text.badge.minus", "選択した行をコメントにする / 戻すには、⌘/ か \(Image(systemName: "ellipsis")) メニューを使います。キーボードの上に「//」キーを追加することもできます。")
                    item("arrow.uturn.backward", "取り消しとやり直しは、画面上部の \(Image(systemName: "arrow.uturn.backward")) \(Image(systemName: "arrow.uturn.forward")) で行えます。")
                }
                .font(.callout)
                Section("実行とコンソール") {
                    item("slider.horizontal.3", "コマンドライン引数と時間制限は、\(Image(systemName: "slider.horizontal.3"))「実行設定」で設定します。")
                    item("checkmark.diamond", "Test 関数（func TestXxx(t *testing.T)）があるファイルやパッケージでは、\(Image(systemName: "checkmark.diamond")) でテストを実行します（go test -v と同じ表示）。")
                    item("keyboard", "標準入力は、コンソール下部の入力欄に入力します。")
                    item("safari", "HTTP サーバーを動かすと、コンソールに「localhost:ポート」が表示されます。タップすると、アプリ内のブラウザで開きます（Safari に切り替えるとこのアプリが一時停止し、サーバーが応答しなくなります）。サーバーの接続待ちの時間は、時間制限に含みません。")
                    item("timer", "時間制限は「実行設定」で 5秒〜3分から選択できます。「時間制限なしを許可（上級者向け）」をオンにすると、「制限なし」も選択できます。")
                    item("square.2.layers.3d", "ショートカット App の「Go のプログラムを実行」「Go のコードを実行」で、プログラムを実行し、その出力を受け取ることができます。")
                    item("arrow.up.and.down", "コンソールの高さは、上端をドラッグして変更できます。右へスワイプすると隠れ、\(Image(systemName: "terminal")) で再表示します。")
                    item("shippingbox", "外部パッケージは、import を書いてから「ダウンロード」を押すと取得できます。ダウンロード済みのパッケージは \(Image(systemName: "shippingbox")) で管理します。")
                }
                .font(.callout)
                Section("外部キーボード") {
                    key("⌘R", "実行")
                    key("⌘.", "停止")
                    key("⌘U", "テスト")
                    key("⌘/", "コメントにする / 戻す")
                    key("⌘,", "設定")
                    key("⌘N", "新規ファイル")
                    key("⇧⌘F", "整形")
                    key("⌘+ / ⌘− / ⌘0", "文字を大きく / 小さく / 100%")
                    key("⇧⌘C", "入力中はコンソールを隠す")
                    key("Tab", "候補を入力")
                    key("↓ / ↑", "候補を選ぶ")
                    key("Esc", "候補を閉じる")
                }
                .font(.callout)
            }
            .navigationTitle("ヘルプ")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button(role: .close) { dismiss() }
                }
            }
        }
    }

    private func item(_ icon: String, _ text: LocalizedStringKey) -> some View {
        Label(text, systemImage: icon)
    }

    private func key(_ keys: String, _ action: LocalizedStringKey) -> some View {
        HStack {
            Text(verbatim: keys)
                .font(.callout.monospaced().weight(.medium))
                .frame(minWidth: 130, alignment: .leading)
            Text(action)
        }
    }
}
