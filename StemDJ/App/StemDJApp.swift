import SwiftUI
import UniformTypeIdentifiers

@main
struct StemDJApp: App {
    @StateObject private var dj = DJModel()

    init() {
        // WhisperKit was replaced by SenseVoice: free its model (~630 MB).
        DispatchQueue.global(qos: .utility).async { SenseVoice.removeWhisper() }
    }

    var body: some Scene {
        WindowGroup {
            RootView()
                .environmentObject(dj)
                .environmentObject(dj.mac)
                .preferredColorScheme(.dark)
                .tint(Theme.text)
        }
    }
}

/// Four tabs like the Android app: DJ / 曲庫 / Mac / 設定.
struct RootView: View {
    @EnvironmentObject var dj: DJModel
    @State private var tab = 0

    var body: some View {
        TabView(selection: $tab) {
            DJView().tag(0).tabItem { Label("DJ", systemImage: "dial.medium") }
            LibraryView(onLoaded: { tab = 0 }).miniPlayer { tab = 0 }.tag(1).tabItem { Label("曲庫", systemImage: "music.note.list") }
            MacView().miniPlayer { tab = 0 }.tag(2).tabItem { Label("Mac", systemImage: "laptopcomputer") }
            SettingsView().miniPlayer { tab = 0 }.tag(3).tabItem { Label("設定", systemImage: "gearshape") }
        }
        .background(Theme.bg)
        .fileImporter(isPresented: $dj.showPicker, allowedContentTypes: [.audio],
                      allowsMultipleSelection: dj.importing == .library) { result in
            if case .success(let urls) = result { dj.handlePicked(urls) }
        }
        .alert(dj.message ?? "", isPresented: Binding(get: { dj.message != nil }, set: { if !$0 { dj.message = nil } })) {
            Button("好") {}
        }
    }
}
