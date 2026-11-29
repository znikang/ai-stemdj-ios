import SwiftUI
import UniformTypeIdentifiers

/// Separated songs: put one on Deck A / B, delete; add new ones (sent to the Mac).
struct LibraryView: View {
    @EnvironmentObject var dj: DJModel
    let onLoaded: () -> Void
    @State private var toDelete: Song?

    var body: some View {
        NavigationStack {
            List {
                Section {
                    Picker("匯入時用", selection: $dj.useMac) {
                        Text("iPhone（4 軌）").tag(false)
                        Text("Mac（6 軌）").tag(true)
                    }
                    .pickerStyle(.segmented)
                } header: {
                    Text("匯入時用")
                } footer: {
                    Text(dj.useMac ? "送到配對的 Mac 用 BS-RoFormer 分 6 軌（品質最好，要同一個 Wi‑Fi）。"
                                   : "在這支 iPhone 上用 htdemucs 分 4 軌（不用 Mac；第一次會下載模型）。")
                }
                let running = dj.jobs.filter { !$0.done && $0.error == nil }
                if !running.isEmpty {
                    Section {
                        ForEach(running) { j in
                            HStack {
                                VStack(alignment: .leading, spacing: 4) {
                                    Text(j.title).lineLimit(1)
                                    ProgressView(value: j.progress) { Text("\(j.stage) \(Int(j.progress * 100))%").font(.caption) }
                                }
                                Button("停止") { dj.stopSeparation(key: j.id) }.buttonStyle(.bordered)
                            }
                        }
                    } header: {
                        HStack {
                            Text("分軌中")
                            Spacer()
                            if running.count > 1 { Button("全部停止") { dj.stopAllSeparations() }.font(.caption) }
                        }
                    }
                }
                Section {
                    if dj.songs.isEmpty {
                        Text("還沒有歌。按右上角 ＋ 選一首歌來分軌。")
                            .font(.callout).foregroundStyle(Theme.dim)
                    }
                    ForEach(dj.songs) { s in
                        HStack {
                            VStack(alignment: .leading, spacing: 2) {
                                Text(s.title).lineLimit(1)
                                Text((s.bpm.map { String(format: "%.0f BPM · ", $0) } ?? "") + s.engineLabel)
                                    .font(.caption).foregroundStyle(Theme.dim)
                            }
                            Spacer()
                            Button("A") { dj.load(s, to: 0); onLoaded() }
                                .buttonStyle(.borderedProminent).tint(Theme.deck[0]).foregroundStyle(Theme.ink)
                            Button("B") { dj.load(s, to: 1); onLoaded() }
                                .buttonStyle(.borderedProminent).tint(Theme.deck[1]).foregroundStyle(Theme.ink)
                        }
                        .swipeActions { Button("刪除", role: .destructive) { toDelete = s } }
                    }
                } header: {
                    Text("曲庫")
                }
                let failed = dj.jobs.filter { $0.error != nil }
                if !failed.isEmpty {
                    Section("失敗") {
                        ForEach(failed) { j in
                            VStack(alignment: .leading) {
                                Text(j.title).lineLimit(1)
                                Text(j.error ?? "").font(.caption).foregroundStyle(.red)
                            }
                        }
                    }
                }
            }
            .navigationTitle("曲庫")
            .toolbar {
                Button { dj.pick(.library) } label: { Image(systemName: "plus") }
            }
            .confirmationDialog("刪除「\(toDelete?.title ?? "")」的分軌？", isPresented: Binding(get: { toDelete != nil }, set: { if !$0 { toDelete = nil } }),
                                titleVisibility: .visible) {
                Button("刪除", role: .destructive) { if let s = toDelete { dj.delete(s) } }
            }
            .scrollContentBackground(.hidden)
            .background(Theme.bg)
        }
    }
}
