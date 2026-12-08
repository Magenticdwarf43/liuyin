import BiliCore
import Combine
import Foundation

@MainActor
final class AppModel: ObservableObject {
    let client = BiliClient()
    let sources = SourceLibrary()
    let netEase = NetEaseAccountModel()
    let player: AudioPlayer
    @Published private(set) var account: Account?
    @Published private(set) var folders: [FavoriteFolder] = []
    @Published private(set) var folderCovers: [Int: URL] = [:]
    @Published private(set) var hiddenFolderIDs: Set<Int> = []
    var visibleFolders: [FavoriteFolder] { folders.filter { !hiddenFolderIDs.contains($0.id) } }
    @Published private(set) var searchResults: [Video] = []
    @Published private(set) var isSearching = false
    @Published private(set) var hasMoreSearch = false
    @Published private(set) var favoriteRevision = UUID()
    @Published var showLogin = false
    @Published var error: String?
    private var searchTask: Task<Void, Never>?
    private var searchGeneration = UUID()
    private var searchKeyword = ""
    private var searchPage = 0
    private var restored = false
    private var authGeneration = UUID()
    private var activeSessionID: UUID?

    init() {
        let player = AudioPlayer(client: client, sources: sources, netEaseClient: netEase.client)
        self.player = player
        netEase.onSessionChange = { [weak player] in player?.netEaseSessionChanged() }
    }

    func restoreSession() async {
        guard !restored else { return }
        restored = true
        await installExpiryHandler()
        let generation = authGeneration
        do {
            let cookies = try await Task.detached(priority: .userInitiated) { try SessionStore.load() }.value
            guard authGeneration == generation else { return }
            guard !cookies.isEmpty else { return }
            let session = await client.updateCookies(cookies)
            guard authGeneration == generation else { return }
            activeSessionID = session
            let verified = try await client.account()
            guard authGeneration == generation else { return }
            account = verified
            restoreFolderVisibility()
            await loadFolders()
        } catch { if authGeneration == generation && !(error is CancellationError) { self.error = error.localizedDescription } }
    }

    @discardableResult
    func login(_ cookies: [String: String]) async -> Bool {
        let generation = UUID(); authGeneration = generation
        await installExpiryHandler()
        do {
            let candidate = BiliClient(cookies: cookies)
            let verified = try await candidate.account()
            guard authGeneration == generation else { return false }
            try SessionStore.save(cookies)
            let session = await client.updateCookies(cookies)
            guard authGeneration == generation else { return false }
            activeSessionID = session
            if account?.id != verified.id { player.clearBilibili(); folders = []; folderCovers = [:]; favoriteRevision = UUID() }
            account = verified
            restoreFolderVisibility()
            showLogin = false
            await loadFolders()
            return account?.id == verified.id
        } catch { if authGeneration == generation && !(error is CancellationError) { self.error = error.localizedDescription } }
        return false
    }

    func logout() async {
        do {
            try SessionStore.clear()
            authGeneration = UUID(); activeSessionID = nil
            account = nil; folders = []; folderCovers = [:]; hiddenFolderIDs = []; favoriteRevision = UUID()
            player.clearBilibili()
            await client.updateCookies([:])
        } catch { self.error = error.localizedDescription }
    }

    func loadFolders() async {
        guard account != nil else { return }
        let generation = authGeneration
        do {
            let latest = try await client.folders()
            guard authGeneration == generation, account != nil else { return }
            folders = latest
            let client = client
            await withTaskGroup(of: (Int, URL?).self) { group in
                for folder in latest.prefix(12) where folder.count > 0 && folderCovers[folder.id] == nil {
                    group.addTask { (folder.id, try? await client.folderVideos(id: folder.id, page: 1).videos.first?.cover) }
                }
                for await (id, cover) in group {
                    guard authGeneration == generation, account != nil else { continue }
                    folderCovers[id] = cover
                }
            }
        } catch { if authGeneration == generation && !(error is CancellationError) { self.error = error.localizedDescription } }
    }

    private func installExpiryHandler() async {
        await client.setExpiryHandler { [weak self] session in
            Task { @MainActor in await self?.expireSession(session) }
        }
    }

    private func expireSession(_ session: UUID) async {
        guard activeSessionID == session else { return }
        authGeneration = UUID(); activeSessionID = nil
        let generation = authGeneration
        account = nil; folders = []; folderCovers = [:]; hiddenFolderIDs = []; favoriteRevision = UUID()
        player.clearBilibili()
        await client.updateCookies([:])
        guard authGeneration == generation else { return }
        do { try SessionStore.clear(); error = BiliError.sessionExpired.localizedDescription }
        catch { self.error = "登录已过期，但本机登录记录清理失败，请重新登录。" }
    }

    func favoritesChanged() async {
        favoriteRevision = UUID()
        await loadFolders()
    }

    func setFolderVisible(_ visible: Bool, id: Int) {
        guard let account, folders.contains(where: { $0.id == id }) else { return }
        if visible { hiddenFolderIDs.remove(id) } else { hiddenFolderIDs.insert(id) }
        UserDefaults.standard.set(Array(hiddenFolderIDs), forKey: "hiddenFolders.\(account.id)")
    }

    private func restoreFolderVisibility() {
        guard let account else { hiddenFolderIDs = []; return }
        hiddenFolderIDs = Set((UserDefaults.standard.array(forKey: "hiddenFolders.\(account.id)") ?? []).compactMap { $0 as? Int })
    }

    func search(_ query: String, more: Bool = false) {
        let keyword = (more ? searchKeyword : query).trimmingCharacters(in: .whitespacesAndNewlines)
        searchTask?.cancel()
        let token = UUID(); searchGeneration = token
        if !more { searchResults = []; searchPage = 0; hasMoreSearch = false }
        guard !keyword.isEmpty else { isSearching = false; return }
        searchKeyword = keyword
        let pageNumber = more ? searchPage + 1 : 1
        isSearching = true
        searchTask = Task { [weak self] in
            guard let self else { return }
            do {
                let page = try await client.search(keyword, page: pageNumber)
                try Task.checkCancellation()
                guard searchGeneration == token else { return }
                if more {
                    let existing = Set(searchResults.map(\.id))
                    searchResults += page.videos.filter { !existing.contains($0.id) }
                } else { searchResults = page.videos }
                hasMoreSearch = page.hasMore; searchPage = pageNumber; isSearching = false
            } catch {
                guard searchGeneration == token else { return }
                isSearching = false
                if !(error is CancellationError) { self.error = error.localizedDescription }
            }
        }
    }
}
