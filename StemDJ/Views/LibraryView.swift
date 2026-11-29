import SwiftUI
import UniformTypeIdentifiers

/// Separated songs: put one on Deck A / B, delete; add new ones (sent to the Mac).
struct LibraryView: View {
    @EnvironmentObject var dj: DJModel
    let onLoaded: () -> Void
    @State private var importing = false
    @State private var toDelete: Song?

    var body: some View {
        NavigationStack {
            List {
                let running = dj.jobs.filter { !$0.done && $0.error == nil }
                if !running.isEmpty {
                    Section("Mac 分軌中") {
                        ForEach(running) { j in
                            VStack(alignment: .leading, spacing: 4) {
                                Text(j.title).lineLimit(1)
                                ProgressView(value: j.progress) { Text("\(j.stage) \(Int(j.progress * 100))%").font(.caption) }
                            }
                        }
                    }
                }
                Section {
                    if dj.songs.isEmpty {
                        Text("還沒有歌。按右上角 ＋ 選一首，會送到 Mac 用 BS-RoFormer 分成 6 軌。")
                            .font(.callout).foregroundStyle(Theme.dim)
                    }
                    ForEach(dj.songs) { s in
                        HStack {
                            VStack(alignment: .leading, spacing: 2) {
                                Text(s.title).lineLimit(1)
                                Text((s.bpm.map { String(format: "%.0f BPM · ", $0) } ?? "") + "6 軌")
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
                Button { importing = true } label: { Image(systemName: "plus") }
            }
            .fileImporter(isPresented: $importing, allowedContentTypes: [.audio], allowsMultipleSelection: true) { r in
                if case .success(let urls) = r { for u in urls { dj.importFile(u, toDeck: nil) } }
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
