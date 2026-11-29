import SwiftUI

/// Pairing with the Mac app (code shown in its 手機連線 panel) and the jobs sent there.
struct MacView: View {
    @EnvironmentObject var dj: DJModel
    @EnvironmentObject var mac: MacClient
    @State private var pairing: MacService?
    @State private var code = ""
    @State private var error: String?
    @State private var busy = false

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
                if !dj.jobs.isEmpty {
                    Section("送去分軌的歌") {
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
