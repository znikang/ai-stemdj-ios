import SwiftUI

/// Pairing with the Mac app (code shown in its 手機連線 panel) and the jobs sent there.
struct MacView: View {
    @EnvironmentObject var dj: DJModel
    @EnvironmentObject var mac: MacClient
    @State private var pairing: MacService?
    @State private var code = ""
    @State private var error: String?
    @State private var busy = false
    @State private var query = ""

    var body: some View {
        NavigationStack {
            List {
                Section("已配對") {
                    if let name = mac.pairedName {
                        HStack {
                            Image(systemName: "laptopcomputer")
                            Text(name)
                            Spacer()
                            Text(mac.pairedOnline ? "在線上" : "沒找到").foregroundStyle(mac.pairedOnline ? .green : Theme.dim)
                        }
                        Button("取消配對", role: .destructive) { mac.forget() }
                    } else {
                        Text("還沒配對。Mac 打開 StemDJ → 右上角「手機連線」看配對碼。").font(.callout).foregroundStyle(Theme.dim)
                    }
                }
                Section("同一個 Wi‑Fi 上的 Mac") {
                    if mac.found.isEmpty {
                        HStack { ProgressView(); Text("尋找中…（Mac 要打開 StemDJ）").foregroundStyle(Theme.dim) }
                    }
                    ForEach(mac.found) { m in
                        Button { pairing = m; code = ""; error = nil } label: {
                            HStack {
                                Text(m.name)
                                Spacer()
                                Text(m.name == mac.pairedName ? "已配對" : "配對").foregroundStyle(Theme.dim)
                            }
                        }
                    }
                }
                if mac.pairedName != nil {
                    MacLibrarySection(query: $query)
                }
                if !dj.jobs.isEmpty {
                    Section("傳輸紀錄") {
                        ForEach(dj.jobs) { j in
                            VStack(alignment: .leading, spacing: 4) {
                                Text(j.title).lineLimit(1)
                                if let e = j.error {
                                    Text(e).font(.caption).foregroundStyle(.red)
                                } else {
                                    ProgressView(value: j.progress) { Text(j.stage).font(.caption) }
                                }
                            }
                        }
                    }
                }
            }
            .navigationTitle("Mac")
            .scrollContentBackground(.hidden)
            .background(Theme.bg)
            .onAppear { mac.startDiscovery() }
            .alert("配對 \(pairing?.name ?? "")", isPresented: Binding(get: { pairing != nil }, set: { if !$0 { pairing = nil } })) {
                TextField("4 位數配對碼", text: $code).keyboardType(.numberPad)
                Button("配對") {
                    guard let m = pairing else { return }
                    Task {
                        busy = true
                        do { try await mac.pair(m, code: code) } catch { dj.flash("配對失敗：\(error.localizedDescription)") }
                        busy = false
                    }
                }
                Button("取消", role: .cancel) {}
            } message: {
                Text("輸入 Mac 上「手機連線」顯示的配對碼")
            }
        }
    }
}

/// The Mac's own library: separated songs download straight to the iPhone
/// (6 stems + lyrics), nothing is uploaded.
private struct MacLibrarySection: View {
    @EnvironmentObject var dj: DJModel
    @EnvironmentObject var mac: MacClient
    @Binding var query: String

    var body: some View {
        Section {
            if !mac.pairedOnline {
                Text("Mac 不在線上（要開著 StemDJ、在同一個 Wi‑Fi）").foregroundStyle(Theme.dim)
            }
            if !dj.macSongsStatus.isEmpty {
                Text(dj.macSongsStatus).font(.caption).foregroundStyle(Theme.dim)
            }
            if dj.macSongs.count > 8 {
                TextField("搜尋", text: $query)
            }
            let onPhone = dj.onPhone
            ForEach(dj.macSongs.filter { query.isEmpty || $0.title.localizedCaseInsensitiveContains(query) }) { s in
                HStack {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(s.title).lineLimit(1)
                        Text(info(s)).font(.caption).foregroundStyle(Theme.dim).lineLimit(1)
                    }
                    Spacer()
                    if let j = dj.jobs.first(where: { $0.id == s.id && !$0.done && $0.error == nil }) {
                        Text("\(Int(j.progress * 100))%").monospacedDigit()
                    } else if onPhone.contains(s.id) {
                        Label("已在 iPhone", systemImage: "checkmark").labelStyle(.titleAndIcon).font(.caption).foregroundStyle(.green)
                    } else if s.done {
                        Button("下載") { dj.downloadFromMac(s) }.buttonStyle(.borderedProminent).disabled(!mac.pairedOnline)
                    } else if s.status == "failed" {
                        Button("重分") { dj.requestMacSeparate(s) }.buttonStyle(.bordered).disabled(!mac.pairedOnline)
                    } else if s.status == "queued" || s.status == "separating" {
                        Button("停止") { dj.stopMacSong(s) }.buttonStyle(.bordered).disabled(!mac.pairedOnline)
                    }
                }
                .frame(minHeight: 44)
            }
        } header: {
            HStack {
                Text("Mac 曲庫")
                Spacer()
                Button("重新整理") { dj.refreshMacSongs() }.font(.caption).disabled(!mac.pairedOnline)
            }
        } footer: {
            Text("Mac 上分好的歌，點「下載」只拿 6 軌和歌詞，不用上傳。")
        }
        .onAppear { if mac.pairedOnline { dj.refreshMacSongs() } }
        .onChange(of: mac.pairedOnline) { _, online in if online { dj.refreshMacSongs() } }
    }

    private func info(_ s: MacSong) -> String {
        var parts: [String] = []
        if let b = s.bpm { parts.append(String(format: "%.0f BPM", b)) }
        if s.duration > 0 { parts.append(fmt(s.duration)) }
        switch s.status {
        case "done": parts.append(s.lyrics == "ready" ? "6 軌 · 有歌詞" : "6 軌")
        case "separating": parts.append("Mac 分軌中 \(Int(s.progress * 100))%")
        case "queued": parts.append("Mac 排隊中")
        case "failed": parts.append("分軌失敗")
        default: break
        }
        return parts.joined(separator: " · ")
    }
}
