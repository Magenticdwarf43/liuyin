import BiliCore
import Combine
import Foundation

@MainActor
final class NetEaseRecommendationsModel: ObservableObject {
    @Published private(set) var songs: [NetEaseSong] = []
    @Published private(set) var isLoading = false
    @Published private(set) var didLoad = false
    @Published private(set) var error: String?
    @Published private(set) var accountID: Int?
    @Published private(set) var sessionID = UUID()
    private let client: NetEaseClient
    private let now: () -> Date
    private var loadedAt: Date?
    private var automaticLoad: Task<Void, Never>?

    init(client: NetEaseClient, now: @escaping () -> Date = Date.init) {
        self.client = client
        self.now = now
    }

    func setAccount(_ account: NetEaseAccount?) {
        automaticLoad?.cancel(); automaticLoad = nil
        sessionID = UUID()
        accountID = account?.id
        songs = []; isLoading = false; didLoad = false; error = nil; loadedAt = nil
    }

    func loadIfNeeded() async {
        guard accountID != nil, !Task.isCancelled else { return }
        if let loadedAt, Calendar.current.isDate(loadedAt, inSameDayAs: now()) { return }
        if let automaticLoad { await automaticLoad.value; return }
        let token = sessionID
        let request = Task { [weak self] in
            guard let self, !Task.isCancelled, self.sessionID == token else { return }
            await self.refresh()
            if self.sessionID == token { self.automaticLoad = nil }
        }
        automaticLoad = request
        await request.value
    }

    func refresh() async {
        guard accountID != nil, !Task.isCancelled, !isLoading else { return }
        let token = sessionID
        isLoading = true; error = nil
        defer { if sessionID == token { isLoading = false } }
        do {
            let songs = try await client.recommendedSongs()
            guard !Task.isCancelled, sessionID == token else { return }
            self.songs = songs; didLoad = true; loadedAt = now()
        } catch {
            guard !Task.isCancelled, sessionID == token, !(error is CancellationError) else { return }
            self.error = error.localizedDescription
        }
    }
}
