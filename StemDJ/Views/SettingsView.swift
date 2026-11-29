import SwiftUI

struct SettingsView: View {
    @EnvironmentObject var dj: DJModel

    var body: some View {
        NavigationStack {
            List {
                Section("分軌") {
                    LabeledContent("引擎", value: "Mac · BS-RoFormer SW（6 軌）")
                    Text("歌會送到配對的 Mac 分軌，分好的 6 軌存在這支 iPhone 上，之後不用 Mac 也能放。")
                        .font(.caption).foregroundStyle(Theme.dim)
                }
                Section("播放") {
                    LabeledContent("輸出取樣率", value: String(format: "%.0f Hz", dj.audio.sampleRate))
                    Text("播放引擎和 Android 版同一套（C++）：keylock、刮盤、SYNC。").font(.caption).foregroundStyle(Theme.dim)
                }
                Section("關於") {
                    LabeledContent("版本", value: version)
                    Text("分軌模型 BS-RoFormer SW（jarredou）CC-BY-NC-SA-4.0，僅限非商業用途。時間伸縮：Signalsmith Stretch（MIT）。歌詞：lrclib.net。")
                        .font(.caption).foregroundStyle(Theme.dim)
                }
            }
            .navigationTitle("設定")
            .scrollContentBackground(.hidden)
            .background(Theme.bg)
        }
    }

    private var version: String {
        let i = Bundle.main.infoDictionary ?? [:]
        return "\(i["CFBundleShortVersionString"] as? String ?? "?") (\(i["StemDJCommit"] as? String ?? "local"))"
    }
}
