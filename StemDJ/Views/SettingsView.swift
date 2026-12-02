import SwiftUI

struct SettingsView: View {
    @EnvironmentObject var dj: DJModel

    var body: some View {
        NavigationStack {
            List {
                Section("分軌") {
                    Toggle("匯入後自動分軌", isOn: $dj.autoSeparate)
                    Toggle("iPhone 分完自動對歌詞時間（SenseVoice）", isOn: $dj.autoLyrics)
                    Text("第一次會下載約 230 MB 的 SenseVoice 模型（中英日韓粵）。Mac 分的歌由 Mac 對好傳回來。").font(.caption).foregroundStyle(Theme.dim)
                    Text("不管開不開，匯入後原曲都可以馬上放；分好會出現「切換到分軌」。").font(.caption).foregroundStyle(Theme.dim)
                    Picker("匯入時用", selection: $dj.useMac) {
                        Text("iPhone · htdemucs 4 軌").tag(false)
                        Text("Mac · BS-RoFormer 6 軌").tag(true)
                    }
                    Toggle("iPhone 分軌用神經網路引擎（Core ML）", isOn: $dj.useCoreML)
                    Text("關掉就只用 CPU（比較慢）。改了之後重開 app 生效。").font(.caption).foregroundStyle(Theme.dim)
                    if !dj.local.report.isEmpty {
                        Text(dj.local.report).font(.caption.monospaced()).foregroundStyle(Theme.dim)
                    }
                    Text("分好的分軌存在這支 iPhone 上，之後不用 Mac 也能放。").font(.caption).foregroundStyle(Theme.dim)
                }
                Section("播放") {
                    LabeledContent("輸出取樣率", value: String(format: "%.0f Hz", dj.audio.sampleRate))
                    Text("播放引擎和 Android 版同一套（C++）：keylock、刮盤、SYNC。").font(.caption).foregroundStyle(Theme.dim)
                }
                Section("關於") {
                    LabeledContent("版本", value: version)
                    Text("分軌模型：htdemucs（Meta，MIT）、BS-RoFormer SW（jarredou）CC-BY-NC-SA-4.0，僅限非商業用途。ONNX Runtime（MIT），Eigen（MPL-2.0），demucs.onnx（MIT），時間伸縮 Signalsmith Stretch（MIT）。語音辨識 SenseVoice-Small（FunAudioLLM，模型授權見 github.com/FunAudioLLM/SenseVoice），sherpa-onnx 轉檔（Apache-2.0）。")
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
