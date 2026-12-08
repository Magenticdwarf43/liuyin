import SwiftUI

@main
struct BiliAudioApp: App {
    @StateObject private var model = AppModel()
    @StateObject private var appearance = AppAppearance()
    @StateObject private var playlists = LocalPlaylistLibrary()

    var body: some Scene {
        WindowGroup {
            ContentView()
                .environmentObject(model)
                .environmentObject(model.player)
                .environmentObject(model.netEase)
                .environmentObject(model.sources)
                .environmentObject(appearance)
                .environmentObject(playlists)
                .tint(PlayerStyle.accent)
                #if os(macOS)
                .frame(minWidth: 760, minHeight: 560)
                #endif
        }
        #if os(macOS)
        .defaultSize(width: 1000, height: 720)
        #endif
    }
}
