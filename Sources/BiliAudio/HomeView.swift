import BiliCore
import SwiftUI

struct HomeView: View {
    @EnvironmentObject private var player: AudioPlayer
    @EnvironmentObject private var netEase: NetEaseAccountModel
    let search: (String) -> Void
    let openPlayer: () -> Void

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 32) {
                #if os(macOS)
                Text("主页").font(.largeTitle.bold()).accessibilityAddTraits(.isHeader)
                    .padding(.top, 8)
                #endif

                NetEaseHomeRecommendations()

                if let current = player.current {
                    VStack(alignment: .leading, spacing: 16) {
                        Text("继续聆听").font(.title2.bold()).accessibilityAddTraits(.isHeader)
                        Button(action: openPlayer) {
                            HStack(spacing: 16) {
                                CoverView(url: current.cover).frame(width: 88, height: 88).clipped()
                                    .clipShape(RoundedRectangle(cornerRadius: 8))
                                VStack(alignment: .leading, spacing: 6) {
                                    Text(current.title).font(.headline).foregroundStyle(.primary).lineLimit(2)
                                    Text(current.artist).font(.subheadline).foregroundStyle(.secondary).lineLimit(1)
                                    Text(current.sourceTitle).font(.caption).foregroundStyle(.secondary)
                                }.frame(maxWidth: .infinity, alignment: .leading)
                                Image(systemName: "chevron.right").foregroundStyle(.secondary)
                            }.contentShape(Rectangle())
                        }.buttonStyle(.plain).accessibilityLabel("继续聆听，\(current.title)")
                    }
                }

                VStack(alignment: .leading, spacing: 16) {
                    Text("浏览音乐").font(.title2.bold()).accessibilityAddTraits(.isHeader)
                    LazyVGrid(columns: [GridItem(.adaptive(minimum: 150), spacing: 16)], spacing: 16) {
                        searchCard("华语流行", icon: "music.mic", color: .pink)
                        searchCard("音乐现场", icon: "light.beacon.max.fill", color: .orange)
                        searchCard("纯音乐", icon: "pianokeys", color: .indigo)
                        searchCard("爵士", icon: "waveform", color: .teal)
                    }
                }
            }
            .padding(28).frame(maxWidth: 1180, alignment: .leading).frame(maxWidth: .infinity, alignment: .leading)
        }
        .background { AppBackdrop() }
        .navigationTitle("主页")
        .refreshable { await netEase.recommendations.refresh() }
    }

    private func searchCard(_ title: String, icon: String, color: Color) -> some View {
        Button { search(title) } label: {
            HStack(alignment: .bottom) {
                Text(title).font(.title3.bold()).foregroundStyle(.white)
                Spacer(minLength: 4)
                Image(systemName: icon).font(.system(size: 30)).foregroundStyle(.white.opacity(0.75))
            }.padding(18).frame(maxWidth: .infinity, minHeight: 100, alignment: .bottomLeading)
                .background(LinearGradient(colors: [color.opacity(0.8), color], startPoint: .topLeading, endPoint: .bottomTrailing), in: RoundedRectangle(cornerRadius: 10))
        }.buttonStyle(.plain).accessibilityLabel("搜索\(title)")
    }
}
