import BiliCore
import Combine
import Foundation

@MainActor
final class NetEaseLibraryModel: ObservableObject {
    @Published private(set) var playlists: [NetEasePlaylist] = []
    @Published private(set) var hasMorePlaylists = true
    @Published private(set) var isLoadingPlaylists = false
    @Published private(set) var didLoadPlaylists = false
    @Published private(set) var playlistError: String?
    @Published private(set) var selectedPlaylist: NetEasePlaylist?
    @Published private(set) var songs: [NetEaseSong] = []
    @Published private(set) var processedTrackCount = 0
    @Published private(set) var unavailableTrackCount = 0
    @Published private(set) var isLoadingSongs = false
    @Published private(set) var songError: String?
    @Published private(set) var accountID: Int?
    @Published private(set) var sessionID = UUID()
    @Published var localPlaylistCandidate: NetEaseSong?
    private let client: NetEaseClient
    private var playlistOffset = 0
    private var trackIDs: [Int] = []
    private var playlistGeneration = UUID()
    private var detailGeneration = UUID()
    var hasMoreSongs: Bool { processedTrackCount < trackIDs.count }

    init(client: NetEaseClient) { self.client = client }

    func setAccount(_ account: NetEaseAccount?) {
        localPlaylistCandidate = nil
        accountID = account?.id; sessionID = UUID()
        clearPlaylists(); clearSongs()
    }

    func refreshPlaylists() async {
        clearPlaylists()
        await loadMorePlaylists()
    }

    func loadMorePlaylists() async {
        guard let accountID, hasMorePlaylists, !isLoadingPlaylists else { return }
        let token = playlistGeneration
        isLoadingPlaylists = true; playlistError = nil
        defer { if token == playlistGeneration { isLoadingPlaylists = false } }
        do {
            let page = try await client.playlists(userID: accountID, offset: playlistOffset)
            guard !Task.isCancelled, token == playlistGeneration else { return }
            var seen = Set(playlists.map(\.id))
            playlists += page.playlists.filter { seen.insert($0.id).inserted }
            playlistOffset = page.nextOffset; hasMorePlaylists = page.hasMore; didLoadPlaylists = true
        } catch {
            guard !Task.isCancelled, token == playlistGeneration, !(error is CancellationError) else { return }
            playlistError = error.localizedDescription
        }
    }

    func select(_ playlist: NetEasePlaylist) async {
        guard accountID != nil else { return }
        clearSongs()
        selectedPlaylist = playlist; isLoadingSongs = true
        let token = detailGeneration
        defer { if token == detailGeneration { isLoadingSongs = false } }
        do {
            let detail = try await client.playlist(id: playlist.id)
            guard !Task.isCancelled, token == detailGeneration else { return }
            selectedPlaylist = detail.playlist; trackIDs = detail.trackIDs; isLoadingSongs = false
            await loadMoreSongs()
        } catch {
            guard token == detailGeneration else { return }
            isLoadingSongs = false
            if !Task.isCancelled, !(error is CancellationError) { songError = error.localizedDescription }
        }
    }

    func loadMoreSongs() async {
        guard accountID != nil, hasMoreSongs, !isLoadingSongs else { return }
        let token = detailGeneration
        let ids = Array(trackIDs.dropFirst(processedTrackCount).prefix(100))
        isLoadingSongs = true; songError = nil
        defer { if token == detailGeneration { isLoadingSongs = false } }
        do {
            let batch = try await client.songs(ids: ids)
            guard !Task.isCancelled, token == detailGeneration else { return }
            songs += batch; processedTrackCount += ids.count; unavailableTrackCount += ids.count - batch.count
        } catch {
            guard !Task.isCancelled, token == detailGeneration, !(error is CancellationError) else { return }
            songError = error.localizedDescription
        }
    }

    private func clearPlaylists() {
        playlistGeneration = UUID(); playlists = []; playlistOffset = 0; hasMorePlaylists = true
        didLoadPlaylists = false; isLoadingPlaylists = false; playlistError = nil
    }

    private func clearSongs() {
        detailGeneration = UUID(); selectedPlaylist = nil; songs = []; trackIDs = []
        processedTrackCount = 0; unavailableTrackCount = 0; isLoadingSongs = false; songError = nil
    }
}
