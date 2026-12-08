import BiliCore
import SwiftUI

struct NetEaseAlbumLabel: View {
    let album: NetEaseAlbum
    var coverSize: CGFloat = 64

    var body: some View {
        HStack(spacing: 16) {
            CoverView(url: album.cover).frame(width: coverSize, height: coverSize)
                .clipped().clipShape(RoundedRectangle(cornerRadius: 10))
            VStack(alignment: .leading, spacing: 6) {
                Text(album.title).foregroundStyle(.primary).lineLimit(2)
                if !album.artist.isEmpty { Text(album.artist).font(.subheadline).foregroundStyle(.secondary).lineLimit(2) }
                HStack(spacing: 6) {
                    Text("\(album.trackCount) 首")
                    if let release = album.releaseDate { Text("·"); Text(release, format: .dateTime.year()) }
                }.font(.caption).foregroundStyle(.secondary)
            }.frame(maxWidth: .infinity, alignment: .leading)
        }.padding(.vertical, 8)
    }
}

struct NetEaseAlbumView: View {
    let album: NetEaseAlbum
    @StateObject private var model = NetEaseAlbumModel()
    @EnvironmentObject private var player: AudioPlayer

    var body: some View {
        List {
            Section {
                NetEaseAlbumLabel(album: model.detail?.album ?? album, coverSize: 112)
                Button("播放全部", systemImage: "play.fill") {
                    if let detail = model.detail { player.playPlaylist(detail.songs.map(LocalPlaylistTrack.netEase)) }
                }.buttonStyle(.glassProminent).frame(minHeight: 44)
                    .disabled(model.detail?.songs.isEmpty != false)
            }.listRowBackground(Color.clear)
            if let detail = model.detail {
                ForEach(detail.songs) { NetEaseSongRow(song: $0, collection: detail.songs) }
                if detail.songs.isEmpty {
                    Text("这张专辑暂时没有歌曲。").foregroundStyle(.secondary)
                }
            }
            if model.isLoading { ProgressView("正在读取专辑") }
            if let error = model.error {
                Text(error).foregroundStyle(.secondary)
                Button("重试") { Task { await model.load(id: album.id) } }.frame(minHeight: 44).disabled(model.isLoading)
            }
            Link("在网易云音乐中打开专辑", destination: album.webURL).frame(minHeight: 44)
        }.listStyle(.plain).scrollContentBackground(.hidden)
            .navigationTitle(album.title).background { AppBackdrop() }
            .task(id: album.id) { await model.load(id: album.id) }
            .refreshable { await model.load(id: album.id) }
    }
}

@MainActor
final class NetEaseAlbumModel: ObservableObject {
    @Published private(set) var detail: NetEaseAlbumDetail?
    @Published private(set) var isLoading = false
    @Published private(set) var error: String?
    private let client: NetEaseClient
    private var generation = UUID()

    init(client: NetEaseClient = NetEaseClient()) { self.client = client }

    func load(id: Int) async {
        guard !Task.isCancelled else { return }
        let token = UUID(); generation = token
        if detail?.album.id != id { detail = nil }
        isLoading = true; error = nil
        defer { if generation == token { isLoading = false } }
        do {
            let detail = try await client.album(id: id)
            guard generation == token, !Task.isCancelled else { return }
            self.detail = detail
        } catch {
            guard generation == token, !Task.isCancelled, !(error is CancellationError) else { return }
            self.error = error.localizedDescription
        }
    }
}
